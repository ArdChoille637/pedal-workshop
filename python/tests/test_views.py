# SPDX-License-Identifier: MIT
"""View tests with a stand-in page; no window opens."""

import os
import sys

import pytest

sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), "..")))

pytest.importorskip("flet")

from types import SimpleNamespace  # noqa: E402

from pedalworkshop import storage  # noqa: E402
from pedalworkshop.app import WorkshopApp  # noqa: E402
from pedalworkshop.models import BOMItem  # noqa: E402
from pedalworkshop.views import _ui, inventory, price_lookup, projects, settings, suppliers  # noqa: E402


class FakePage:
    def __init__(self):
        self.dialogs = []
        self.tasks = []

    def update(self):
        pass

    def show_dialog(self, dialog):
        self.dialogs.append(dialog)

    def pop_dialog(self):
        self.dialogs.pop()

    def run_thread(self, work):
        work()

    def run_task(self, task):
        self.tasks.append(task)


@pytest.fixture
def app(tmp_path, monkeypatch):
    monkeypatch.setattr(storage, "keyring", None)
    return WorkshopApp(FakePage(), storage.Store(tmp_path))


def _find(control, **attrs):
    """The first control below `control` with these attributes."""
    if all(getattr(control, k, None) == v for k, v in attrs.items()):
        return control
    children = list(getattr(control, "controls", None) or []) + list(getattr(control, "actions", None) or [])
    content = getattr(control, "content", None)
    if content is not None and not isinstance(content, str):
        children.append(content)
    for child in children:
        found = _find(child, **attrs)
        if found is not None:
            return found
    return None


def test_every_screen_builds(app):
    for index in range(len(app.rail.destinations)):
        app.navigate_to(index, project_id=1)
        assert not str(getattr(app.content.content, "value", "")).startswith("View error")
    assert app.rail.destinations[price_lookup._RAIL_INDEX].label == "Price Lookup"


@pytest.mark.parametrize("text, expected", [("7", 7), (" 7 ", 7), ("", 1), ("0", None), ("-1", None),
                                            ("1,000", None), ("12.5", None), ("2x", None)])
def test_parse_count(text, expected):
    assert _ui.parse_count(text, default=1, minimum=1) == expected


def test_bad_quantity_is_not_saved(app):
    part = app.store.get_component(1)
    dialog = inventory._component_dialog(app, part)
    _find(dialog, label="Quantity").value = "1,000"
    _find(dialog, content="Save").on_click(None)
    assert app.store.get_component(1).quantity == part.quantity


def test_filtering_keeps_the_search_field(app):
    app.navigate_to(1)
    view = app.content.content
    search = _find(view, label="Search")
    search.value = "no such part"
    search.on_change(SimpleNamespace(control=search))
    assert app.content.content is view
    assert _find(view, value="No components match your filters.")


def test_editing_the_value_drops_the_link(app):
    item = app.store.add_bom_item(BOMItem(id=0, project_id=1, category="resistor", value="10k", component_id=3))

    def save(value):
        current = next(b for b in app.store.list_bom_items() if b.id == item.id)
        dialog = projects._bom_dialog(app, app.store.get_project(1), current)
        app.page.show_dialog(dialog)
        _find(dialog, label="Value *").value = value
        _find(dialog, content="Save").on_click(None)
        return next(b.component_id for b in app.store.list_bom_items() if b.id == item.id)

    assert save("10K ohm") == 3
    assert save("47k") is None


def test_finished_search_leaves_other_screens_alone(app, monkeypatch):
    import asyncio
    monkeypatch.setattr(price_lookup, "search_all", lambda query, key: ([], ["note"]))
    app.navigate_to(4)
    price_lookup._state(app)["query"] = "TL072"
    price_lookup._run_search(app)
    app.navigate_to(6)
    settings_screen = app.content.content
    asyncio.run(app.page.tasks.pop()())
    assert app.content.content is settings_screen
    assert price_lookup._state(app)["failures"] == ["note"]
    assert not price_lookup._state(app)["searching"]


def test_refused_key_change_is_not_called_saved(app, monkeypatch):
    def refuse(key):
        raise RuntimeError("locked")

    monkeypatch.setattr(app.store, "set_mouser_key", refuse)
    view = settings.build(app)
    for button in ("Save key", "Clear"):
        _find(view, content=button).on_click(None)
        assert "Could not" in app.page.dialogs.pop().content.value


def test_price_labels():
    assert price_lookup._price_label(0.004, "USD") == "$0.004"
    assert price_lookup._price_label(1234.5, "EUR") == "1,234.50 EUR"
    assert price_lookup._price_label(None, "USD") == "No price"


def test_only_mouser_is_marked_live(app):
    labels = {s.slug: suppliers._api_badge(s).content.value for s in app.store.list_suppliers()}
    assert [slug for slug, label in labels.items() if label == "live search"] == ["mouser"]
