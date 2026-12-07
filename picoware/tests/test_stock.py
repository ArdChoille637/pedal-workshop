# SPDX-License-Identifier: MIT
"""The PicoCalc's matching rules against the desktop Python port's, on random workshops."""
import os
import random
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path[:0] = [os.path.join(HERE, "..", "apps"), os.path.join(HERE, "..", "..", "python")]
from pedalworkshop import build_analyzer as ref  # noqa: E402
from pedalworkshop.models import BOMItem, Component, Project  # noqa: E402
from pedalworkshop.part_value import part_key as ref_key  # noqa: E402
from pworks import stock as sk  # noqa: E402

CATS = ["resistor", "potentiometer", "capacitor", "inductor", "ic", " Resistor ", ""]


def test_values_read_the_same():
    rnd = random.Random(1)
    fixed = ["4k7", "4.7 k", "4700", "4.7kΩ", "0.1uF", "100n", "100nF", "0.1µF", "0.1μF", "1N4148", "r47",
             "1R5", "1Meg", "1000k", "A100k", "100kA", "B 10K linear", "10k audio taper", "", ".", "..5",
             "1.2.3k", "1.5k5", "0", "000", "0.0k", "00.50n", "5.", ".5u", "1234567890123456", "10mH", "1h"]
    texts = fixed + ["".join(rnd.choice("0123456789.kKmMnupRrfFhHabcwlinog ") for _ in range(rnd.randint(1, 7)))
                     for _ in range(30000)]
    for t in texts:
        for c in CATS:
            assert sk.part_key(c, t) == tuple(ref_key(c, t)), (c, t)


def workshop(rnd):
    vals = ["10k", "10000", "4k7", "100n", "0.1uF", "TL072"]
    cats = ["resistor", "capacitor", "ic", "enclosure"]
    parts = [[i, rnd.choice(cats), rnd.choice(vals), rnd.randint(-1, 6), 0, "", "", ""]
             for i in range(1, rnd.randint(1, 9))]
    rows = [[i, 1, rnd.choice([None, None, rnd.randint(1, 9)]), "R%d" % i, rnd.choice(cats),
             rnd.choice(vals), rnd.randint(0, 4), rnd.choice([0, 0, 1]), ""]
            for i in range(1, rnd.randint(1, 10))]
    return parts, rows


def test_missing_parts_agree():
    rnd = random.Random(2)
    for _ in range(4000):
        parts, rows = workshop(rnd)
        status = rnd.choice(sk.STATUSES)
        got = sk.Stock(parts).missing([1, "x", "", status, "", ""], rows)
        t = ref.analyze([Project(1, "x", "x", status)],
                        [BOMItem(r[0], 1, r[4], r[5], r[6], r[2], r[3], None, r[7]) for r in rows],
                        [Component(p[0], p[1], p[2], p[3]) for p in parts])
        want = [s.missing_count for s in t.ready + t.arna13 + t.arna4plus]
        assert ([] if got is None else [got]) == want


def test_availability_optional_rows_get_the_rest():
    parts = [[1, "resistor", "10k", 3, 0, "", "", ""]]
    rows = [[1, 1, None, "", "resistor", "10k", 2, 0, ""], [2, 1, None, "", "resistor", "10000", 1, 1, ""]]
    s = sk.Stock(parts)
    assert s.availability(rows) == {1: (3, True), 2: (3, True)}
    parts[0][sk.P_QTY] = 2
    assert s.availability(rows) == {1: (2, True), 2: (2, False)}


def test_shopping_includes_the_enclosure_not_optional_rows():
    rows = [[1, 1, None, "", "enclosure", "125B", 1, 0, ""], [2, 1, None, "", "ic", "TL072", 1, 1, ""]]
    s = sk.Stock([])
    assert [(n.val, n.short) for n in s.shopping(rows)] == [("125B", 1)]
    assert s.missing([1, "x", "", "design", "", ""], rows) is None
