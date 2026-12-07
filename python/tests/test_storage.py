# SPDX-License-Identifier: MIT
"""Storage tests. They use temporary folders and a fake keyring, never the real one."""

import json
import os
import sys

import pytest

sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), "..")))

from pedalworkshop import storage
from pedalworkshop.models import BOMItem, Component, Project
from pedalworkshop.storage import StorageError, Store


class FakeKeyring:
    """Stands in for the keyring module."""

    def __init__(self, value=None, refuses=False):
        self.value = value
        self.refuses = refuses

    def get_keyring(self):
        return self

    def get_password(self, service, name):
        return self.value

    def set_password(self, service, name, value):
        if self.refuses:
            raise RuntimeError("locked")
        self.value = value

    def delete_password(self, service, name):
        self.set_password(service, name, None)


@pytest.fixture(autouse=True)
def no_keyring(monkeypatch):
    monkeypatch.setattr(storage, "keyring", None)


@pytest.fixture
def store(tmp_path):
    return Store(tmp_path)


def _part(value="10k", category="resistor"):
    return Component(id=0, category=category, value=value, quantity=1)


def _row(store, part, **fields):
    return store.add_bom_item(BOMItem(id=0, project_id=1, category=part.category,
                                      value=part.value, component_id=part.id, **fields))


def _link(store, row):
    return next(b.component_id for b in store.list_bom_items() if b.id == row.id)


# ------------------------------------------------------------- damaged files
@pytest.mark.parametrize("content", [b"{broken", b"\xff\xfe", b'{"not": "a list"}'])
def test_damaged_file_is_left_alone_and_blocks_writes(store, tmp_path, content):
    path = tmp_path / "components.json"
    path.write_bytes(content)
    reopened = Store(tmp_path)
    with pytest.raises(StorageError, match="components.json"):
        reopened.list_components()
    with pytest.raises(StorageError):
        reopened.add_component(_part())
    assert path.read_bytes() == content


@pytest.mark.skipif(os.name == "nt" or (hasattr(os, "geteuid") and os.geteuid() == 0),
                    reason="needs enforced file modes")
def test_unreadable_file_is_left_alone(store, tmp_path):
    path = tmp_path / "projects.json"
    path.chmod(0)
    with pytest.raises(StorageError, match="projects.json"):
        store.list_projects()
    path.chmod(0o600)
    assert store.list_projects()


def test_samples_are_written_only_on_first_run(store, tmp_path):
    assert store.list_components() and store.list_projects()
    (tmp_path / "components.json").unlink()
    assert Store(tmp_path).list_components() == []


# ------------------------------------------------------------- ids and links
def test_new_ids_skip_ids_still_referenced(store, tmp_path):
    (tmp_path / "bom_items.json").write_text(json.dumps(
        [{"id": 1, "project_id": 500, "component_id": 600, "category": "ic", "value": "x"}]))
    (tmp_path / "supplier_listings.json").write_text(json.dumps(
        [{"id": 1, "supplier_id": 1, "component_id": 700}]))
    assert store.add_project(Project(id=0, name="New", slug="")).id == 501
    assert store.add_component(_part()).id == 701


def test_deleting_a_part_unlinks_rows_and_removes_prices(store, tmp_path):
    part = store.add_component(_part("knob", "hardware"))
    row = _row(store, part)
    listings = [{"id": 1, "supplier_id": 1, "component_id": part.id},
                {"id": 2, "supplier_id": 1, "component_id": 1}]
    (tmp_path / "supplier_listings.json").write_text(json.dumps(listings))

    store.delete_component(part.id)
    assert _link(store, row) is None
    assert [x.id for x in store.list_supplier_listings()] == [2]


def test_damaged_parts_list_stops_a_delete(store, tmp_path):
    (tmp_path / "bom_items.json").write_text("{broken")
    count = len(store.list_components())
    with pytest.raises(StorageError):
        store.delete_component(1)
    with pytest.raises(StorageError):
        store.delete_project(1)
    assert len(store.list_components()) == count
    assert store.get_project(1)


def test_changing_a_parts_value_unlinks_rows_that_want_the_old_value(store):
    part = store.add_component(_part("10k"))
    row = _row(store, part)
    part.value = "10K ohm"
    store.update_component(part)
    assert _link(store, row) == part.id
    part.value = "47k"
    store.update_component(part)
    assert _link(store, row) is None


# ---------------------------------------------------------------- Mouser key
@pytest.fixture
def use_keyring(monkeypatch):
    pytest.importorskip("keyring")

    def use(fake):
        import keyring.backends.fail
        import keyring.backends.null  # noqa: F401
        fake.backends = keyring.backends
        monkeypatch.setattr(storage, "keyring", fake)
        return fake
    return use


def test_refused_keyring_change_is_reported(store, use_keyring):
    use_keyring(FakeKeyring("OLD", refuses=True))
    for key in ("NEW", ""):
        with pytest.raises(RuntimeError):
            store.set_mouser_key(key)
    assert store.get_mouser_key() == "OLD"
    assert not store.get_setting("mouser_api_key")


def test_keyring_replaces_the_plaintext_copy(store, use_keyring):
    store.set_mouser_key("PLAIN")
    fake = use_keyring(FakeKeyring())
    assert store.get_mouser_key() == "PLAIN"
    store.set_mouser_key(" NEW ")
    assert fake.value == "NEW"
    assert not store.get_setting("mouser_api_key")
    store.set_mouser_key("")
    store.set_mouser_key("")  # nothing stored is not an error
    assert store.get_mouser_key() is None


@pytest.mark.parametrize("name", ["fail", "null"])
def test_keyring_without_a_backend_uses_settings(store, use_keyring, name):
    fake = use_keyring(FakeKeyring())
    backend = getattr(fake.backends, name).Keyring()
    fake.get_keyring = lambda: backend
    store.set_mouser_key("KEY")
    assert fake.value is None
    assert store.get_mouser_key() == "KEY"
    assert "plaintext" in store.key_storage_backend()


@pytest.mark.skipif(os.name == "nt", reason="needs file modes")
def test_settings_file_is_private(store, tmp_path):
    path = tmp_path / "settings.json"
    store.set_mouser_key("KEY")
    assert path.stat().st_mode & 0o777 == 0o600
    path.chmod(0o644)
    Store(tmp_path)
    assert path.stat().st_mode & 0o777 == 0o600
