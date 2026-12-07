# SPDX-License-Identifier: MIT
"""Saving on a stand-in card that has the PicoCalc driver's habits."""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path[:0] = [HERE, os.path.join(HERE, "..", "apps"), os.path.join(HERE, "..", "tools")]
import devicecard  # noqa: E402
import make_sample  # noqa: E402
from pworks import stock as sk  # noqa: E402
from pworks.store import FIRST_ID, Store  # noqa: E402


class Card(devicecard.DeviceCard):
    fail_after = None  # writes left before the power goes

    def __init__(self):
        super().__init__()
        self.premake("/picoware")

    def size(self, path):
        return len(self.files[self._norm(path)].encode())

    def read_chunked(self, path, start=0, chunk_size=1024):
        return self.files[self._norm(path)].encode()[start:start + chunk_size]

    def write(self, path, data, mode="w"):
        if self.fail_after is not None:
            if self.fail_after == 0:
                return False
            self.fail_after -= 1
        return super().write(path, data, mode)


def filled(card, n=60):
    s = Store(card)
    for i in range(n):
        s.add_part("resistor", "%dk" % i, 5)
    j = s.add_project("Fuzz µ Ω \"x\"\n")
    s.add_row(j[0], "resistor", "1k")
    return s


def test_round_trip_and_many_saves():
    card = Card()
    s = filled(card)
    for _ in range(50):
        assert s.save()
    t = Store(card)
    assert (t.parts, t.projects, t.rows, t.nid) == (s.parts, s.projects, s.rows, s.nid)
    t.save_settings({"anim": "off", "theme": 1})
    assert t.settings() == {"anim": "off", "theme": 1}


def test_power_cut_at_any_point_keeps_the_last_save():
    for cut in range(6):
        card = Card()
        s = filled(card)
        assert s.save() and s.save()
        s.adjust(s.parts[0], 4)
        card.fail_after = cut
        ok = s.save()
        card.fail_after = None
        t = Store(card)
        assert not t.error
        assert t.parts[0][sk.P_QTY] == (9 if ok else 5)
        assert t.save()
        assert s.save() and Store(card).parts[0][sk.P_QTY] == 9


def test_unreadable_files_are_never_replaced():
    card = Card()
    filled(card).save()
    path = "/picoware/pworks/a.txt"
    card.files[path] = card.files[path].replace("59k", "58k")
    before = card.tree()
    s = Store(card)
    s.add_part("ic", "TL072")
    assert s.error and not s.save() and card.tree() == before


def test_ids_are_not_reused():
    card = Card()
    s = Store(card)
    p = s.add_part("ic", "TL072")
    s.delete_part(p)
    s.save()
    assert p[0] == FIRST_ID and Store(card).add_part("ic", "x")[0] == FIRST_ID + 1


def test_links_follow_the_mac_rules():
    s = Store(Card())
    j = s.add_project("x")
    p = s.add_part("potentiometer", "100k")
    r = s.add_row(j[0], "potentiometer", "100k")
    s.set_row(r, sk.R_CID, p[0])
    s.set_part(p, sk.P_VAL, "A100k")  # only gains a taper
    assert r[sk.R_CID] == p[0]
    s.set_part(p, sk.P_VAL, "B50k")
    assert r[sk.R_CID] is None
    s.set_row(r, sk.R_CID, p[0])
    s.set_row(r, sk.R_VAL, "0.1M")  # the same value, written another way
    assert r[sk.R_CID] == p[0]
    s.set_row(r, sk.R_VAL, "1M")
    assert r[sk.R_CID] is None


def test_stock_limits():
    s = Store(Card())
    p = s.add_part("ic", "x")
    s.adjust(p, -1)
    assert p[sk.P_QTY] == 0
    s.adjust(p, 10 ** 6)
    assert p[sk.P_QTY] == sk.MAX_QTY


def test_sample_is_current_and_loads_once():
    data = make_sample.build()
    with open(os.path.join(HERE, "..", "apps", "pworks", "sample.txt"), "rb") as f:
        assert f.read() == data
    s = Store(Card())
    assert s.load_sample(iter(data.split(b"\n")))
    assert len({r[0] for g in (s.parts, s.projects, s.rows) for r in g}) == len(s.parts + s.projects + s.rows)
    assert all(r[sk.R_PID] == s.projects[0][0] for r in s.rows)
    assert not s.load_sample(iter(data.split(b"\n")))
