# SPDX-License-Identifier: MIT
"""Two-way sync between a temporary Mac data folder and a temporary card."""
import json
import os
import random
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path[:0] = [HERE, os.path.join(HERE, "..", "tools")]
import picocalc as pc  # noqa: E402
from pworks import stock as sk  # noqa: E402
from pworks.store import Store  # noqa: E402


class Storage:
    """Picoware's Storage on a folder."""
    def __init__(self, root):
        self.root = str(root)

    def _p(self, path):
        return self.root + path

    def exists(self, path):
        return os.path.exists(self._p(path))

    def mkdir(self, path):
        os.makedirs(self._p(path))

    def size(self, path):
        return os.path.getsize(self._p(path))

    def read_chunked(self, path, at, n):
        with open(self._p(path), "rb") as f:
            f.seek(at)
            return f.read(n)

    def write(self, path, text, mode="w"):
        with open(self._p(path), mode + "b") as f:
            f.write(text.encode())
        return True


class Bench:
    def __init__(self, tmp):
        self.mac = tmp / "mac"
        self.mac.mkdir()
        self.st = Storage(tmp)
        self.card = pc.Card(str(tmp / "picoware"))
        self.put("components", [
            {"id": 1, "category": "resistor", "value": "10", "value_unit": "k", "quantity": 5,
             "min_quantity": 5, "subcategory": "film", "manufacturer": "Acme"},
            {"id": 2, "category": "ic", "value": "TL072", "quantity": 1, "min_quantity": 0}])
        self.put("projects", [{"id": 1, "name": "Fuzz", "slug": "fuzz", "status": "design",
                               "notes": "two\nlines", "schematic_id": 7}])
        self.put("bom_items", [{"id": 1, "project_id": 1, "component_id": 2, "category": "ic",
                                "value": "TL072", "quantity": 1, "is_optional": 0}])
        self.put("jobs", [{"id": 1, "project_id": 1, "title": "for Pat"}])
        self.put("supplier_listings", [{"id": 1, "component_id": 2, "price": 1.0}])

    def put(self, name, data):
        (self.mac / (name + ".json")).write_text(json.dumps(data))

    def get(self, name):
        return json.loads((self.mac / (name + ".json")).read_text())

    def edit(self, file, i, **kw):
        d = self.get(file)
        d[i].update(kw)
        self.put(file, d)

    def sync(self, first=None, running=False):
        return pc.sync(self.card, str(self.mac), first, lambda: running)

    def pico(self):
        return Store(self.st)


@pytest.fixture
def b(tmp_path):
    bench = Bench(tmp_path)
    bench.sync()
    return bench


def test_first_sync_fills_the_card_and_leaves_the_mac_alone(b):
    s = b.pico()
    assert s.parts[0][:4] == [1, "resistor", "10k", 5]
    assert s.projects[0][sk.J_NOTES] == "two lines [...]"
    assert not (b.mac / "picocalc-backups").exists()
    before = b.get("components")
    b.sync(running=True)  # nothing to bring over, so the Mac app may stay open
    assert b.get("components") == before


def test_stock_changes_add_up(b):
    s = b.pico()
    s.adjust(s.parts[0], -2)
    s.save()
    b.edit("components", 0, quantity=15)
    b.sync()
    c = b.get("components")[0]
    assert (c["quantity"], c["value"], c["value_unit"], c["manufacturer"]) == (13, "10", "k", "Acme")
    assert b.pico().parts[0][sk.P_QTY] == 13
    b.sync()
    assert b.get("components")[0]["quantity"] == 13
    assert (b.mac / "picocalc-backups").exists()


def test_an_open_mac_app_stops_a_sync_that_would_change_its_files(b):
    s = b.pico()
    s.adjust(s.parts[0], -2)
    s.save()
    with pytest.raises(pc.Stop):
        b.sync(running=True)
    assert b.get("components")[0]["quantity"] == 5
    b.sync()
    assert b.get("components")[0]["quantity"] == 3


def test_new_records_on_both_sides(b):
    s = b.pico()
    p = s.add_part("capacitor", "68n", 4)
    j = s.add_project("Boost")
    r = s.add_row(j[0], "capacitor", "68n")
    s.set_row(r, sk.R_CID, p[0])
    s.save()
    b.put("components", b.get("components") + [{"id": 3, "category": "ic", "value": "4558", "quantity": 9}])
    b.sync()
    assert [c["value"] for c in b.get("components")] == ["10", "TL072", "4558", "68n"]
    row = b.get("bom_items")[-1]
    assert (row["project_id"], row["component_id"]) == (2, 4)
    assert b.get("projects")[1]["slug"] == "boost"
    n = len(b.get("components"))
    b.sync()
    assert len(b.get("components")) == n == len(b.pico().parts)


def test_result_that_never_reached_the_card_is_not_applied_twice(b, monkeypatch):
    s = b.pico()
    s.adjust(s.parts[0], -2)
    new = s.add_part("capacitor", "68n", 4)
    s.save()

    def broken(*_):
        raise OSError("WiFi lost")
    with monkeypatch.context() as m:
        m.setattr(pc, "put", broken)
        with pytest.raises(OSError):
            b.sync()
    assert b.get("components")[0]["quantity"] == 3
    s = b.pico()  # more work on the card before the next try
    s.adjust(s.parts[0], -1)
    s.adjust(s.find(s.parts, new[0]), 1)
    s.save()
    with monkeypatch.context() as m:  # and it fails a second time
        m.setattr(pc, "put", broken)
        with pytest.raises(OSError):
            b.sync()
    b.sync()
    assert [c["quantity"] for c in b.get("components")] == [2, 1, 5]
    assert [p[sk.P_QTY] for p in b.pico().parts] == [2, 1, 5]


def test_deletes_clean_up_like_the_mac_app(b):
    s = b.pico()
    s.delete_part(s.parts[1])
    s.save()
    b.sync()
    assert b.get("bom_items")[0]["component_id"] is None
    assert b.get("supplier_listings") == []
    s = b.pico()
    s.delete_project(s.projects[0])
    s.save()
    b.sync()
    assert b.get("projects") == [] == b.get("bom_items")
    assert b.get("jobs")[0]["project_id"] is None


def test_delete_against_an_edit(b):
    s = b.pico()
    s.delete_part(s.parts[0])
    s.adjust(s.parts[0], 5)  # now the TL072
    s.save()
    b.edit("components", 0, location="Drawer 2")
    b.put("components", b.get("components")[:1])  # the Mac deleted the TL072
    b.sync()
    assert [c["id"] for c in b.get("components")] == [1]


def test_edits_only_touch_their_own_fields(b):
    s = b.pico()
    s.set_part(s.parts[0], sk.P_VAL, "47k")
    s.projects[0][sk.J_STATUS] = "prototype"
    s.save()
    b.sync()
    c, j = b.get("components")[0], b.get("projects")[0]
    assert (c["value"], c["value_unit"], c["subcategory"]) == ("47k", None, "film")
    assert (j["status"], j["notes"], j["schematic_id"]) == ("prototype", "two\nlines", 7)


def test_a_workshop_made_on_the_picocalc(tmp_path):
    b = Bench(tmp_path)
    (tmp_path / "picoware").mkdir()
    s = b.pico()
    s.add_part("ic", "LM308", 2)
    s.save()
    with pytest.raises(pc.Stop):
        b.sync()
    b.sync("add")
    assert [c["value"] for c in b.get("components")] == ["10", "TL072", "LM308"]
    b.sync()
    assert len(b.pico().parts) == 3


def test_damaged_files_stop_the_sync(b):
    (b.mac / "projects.json").write_text("{")
    with pytest.raises(pc.Stop):
        b.sync()
    b.put("projects", [])
    for f in ("a.txt", "b.txt"):
        b.card.write("pworks/" + f, b"junk\n")
    with pytest.raises(pc.Stop):
        b.sync()


def test_a_failed_first_add_is_not_added_twice(tmp_path, monkeypatch):
    b = Bench(tmp_path)
    (tmp_path / "picoware").mkdir()
    s = b.pico()
    s.add_part("ic", "LM308", 2)
    s.save()

    def broken(*_):
        raise OSError("WiFi lost")
    with monkeypatch.context() as m:
        m.setattr(pc, "put", broken)
        with pytest.raises(OSError):
            b.sync("add")
    b.sync("add")
    assert [c["value"] for c in b.get("components")] == ["10", "TL072", "LM308"]


def test_replace_drops_the_picocalcs_own_workshop(tmp_path):
    b = Bench(tmp_path)
    (tmp_path / "picoware").mkdir()
    s = b.pico()
    s.add_part("ic", "LM308", 2)
    s.save()
    b.sync("replace")
    assert len(b.get("components")) == 2 == len(b.pico().parts)


def test_a_project_the_mac_changed_keeps_its_parts_list(b):
    s = b.pico()
    s.delete_project(s.projects[0])
    s.save()
    b.edit("projects", 0, name="Fuzz II")
    b.sync()
    assert len(b.get("projects")) == 1 == len(b.get("bom_items"))
    assert len(b.pico().rows) == 1


def test_random_work_on_both_sides(tmp_path, monkeypatch):
    """Whatever happens on either side, and however often the card write fails, stock
    adds up, nothing is added twice and no link points nowhere."""
    real = pc.put

    def broken(*_):
        raise OSError("WiFi lost")
    for seed in range(60):
        rnd = random.Random(seed)
        folder = tmp_path / str(seed)
        folder.mkdir()
        b = Bench(folder)
        monkeypatch.setattr(pc, "put", real)
        b.sync()
        moved, made = 5, 0
        for _ in range(12):
            s = b.pico()
            for _ in range(rnd.randint(0, 4)):
                k = rnd.randint(0, 6)
                if k == 0:
                    s.adjust(s.find(s.parts, 1), 3)
                    moved += 3
                elif k == 1:
                    made += 1
                    s.add_part("ic", "new %d" % made, 1)
                elif k == 2 and len(s.parts) > 1:
                    s.delete_part(rnd.choice([p for p in s.parts if p[0] != 1]))
                elif k == 3:
                    j = s.add_project("P%d" % rnd.randint(0, 99))
                    r = s.add_row(j[0], "ic", "TL072")
                    s.set_row(r, sk.R_CID, rnd.choice(s.parts)[0])
                elif k == 4 and s.projects:
                    s.delete_project(rnd.choice(s.projects))
                elif k == 5 and s.rows:
                    s.set_row(rnd.choice(s.rows), sk.R_QTY, rnd.randint(1, 9))
            if s.dirty:
                s.save()
            if rnd.random() < .5:
                comps = b.get("components")
                comps[0]["quantity"] += 10
                moved += 10
                if len(comps) > 1 and rnd.random() < .4:
                    comps.pop()
                made += 1
                comps.append({"id": max(c["id"] for c in comps) + 1, "category": "ic",
                              "value": "new %d" % made, "quantity": 1})
                b.put("components", comps)
            if rnd.random() < .3 and b.get("projects"):
                b.put("projects", b.get("projects")[1:])
            fail = rnd.random() < .4
            monkeypatch.setattr(pc, "put", broken if fail else real)
            try:
                b.sync()
            except OSError:
                assert fail
            comps, rows = b.get("components"), b.get("bom_items")
            assert comps[0]["quantity"] == moved
            values = [c["value"] for c in comps]
            assert len(set(values)) == len(values)
            for group in (comps, rows, b.get("projects")):
                assert len({d["id"] for d in group}) == len(group)
                assert all(d["id"] < 1000 for d in group)
            assert all(r["project_id"] < 1000 and (r["component_id"] or 0) < 1000 for r in rows)
            if not fail:
                s = b.pico()
                assert [s.parts, s.projects, s.rows] == pc.view({n: b.get(n) for n in pc.NAMES})
