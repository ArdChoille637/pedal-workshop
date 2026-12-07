# SPDX-License-Identifier: MIT
"""Build Analyzer tests. The last part mirrors StockMatchingTests.swift."""

import os
import sys

import pytest

sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), "..")))

from pedalworkshop.build_analyzer import analyze, summary
from pedalworkshop.models import Component, Project, BOMItem


# ------------------------------------------------------------ helper builders
def _comp(cid, category, value, qty):
    return Component(id=cid, category=category, value=value, quantity=qty, min_quantity=0)


def _bom(bid, pid, category, value, qty=1, is_optional=0, reference=None, link=None):
    return BOMItem(id=bid, project_id=pid, category=category, value=value, component_id=link,
                   quantity=qty, is_optional=is_optional, reference=reference)


# -------------------------------------------------- demand aggregation
def test_demand_aggregation_across_duplicate_rows():
    """Two BOM rows of 10k resistor (qty 1 each) vs 1 on hand -> shortfall 1."""
    project = Project(id=1, name="P", slug="p")
    boms = [
        _bom(1, 1, "resistor", "10k", 1, reference="R1"),
        _bom(2, 1, "resistor", "10k", 1, reference="R2"),
    ]
    comps = [_comp(1, "resistor", "10k", 1)]
    tiers = analyze([project], boms, comps)
    # Aggregated demand=2, onhand=1 -> exactly one missing part.
    assert len(tiers.arna13) == 1
    st = tiers.arna13[0]
    assert st.missing_count == 1
    assert st.missing_parts[0].shortfall == 1


def test_normalization_matches_stock():
    """BOM '4k7' should match on-hand '4.7k'."""
    project = Project(id=1, name="P", slug="p")
    boms = [_bom(1, 1, "resistor", "4k7", 1)]
    comps = [_comp(1, "Resistor", "4.7k", 5)]
    tiers = analyze([project], boms, comps)
    assert len(tiers.ready) == 1


# -------------------------------------------------- enclosure + optional
def test_enclosure_and_optional_excluded():
    """Enclosure and optional rows never count toward missing total."""
    project = Project(id=1, name="P", slug="p")
    boms = [
        _bom(1, 1, "resistor", "10k", 1),                 # in stock
        _bom(2, 1, "enclosure", "1590BB", 1),             # excluded (enclosure)
        _bom(3, 1, "hardware", "knob", 1, is_optional=1), # excluded (optional)
    ]
    comps = [_comp(1, "resistor", "10k", 5)]  # no enclosure/knob in stock
    tiers = analyze([project], boms, comps)
    # Only the resistor counts, and it's in stock -> Ready.
    assert len(tiers.ready) == 1
    assert tiers.ready[0].missing_count == 0


def test_enclosure_case_insensitive_exclusion():
    project = Project(id=1, name="P", slug="p")
    boms = [
        _bom(1, 1, " Enclosure ", "1590B", 1),  # trimmed+lowered -> excluded
        _bom(2, 1, "resistor", "10k", 1),
    ]
    tiers = analyze([project], boms, [_comp(1, "resistor", "10k", 1)])
    assert len(tiers.ready) == 1


# -------------------------------------------------- tier boundaries 0/3/4
def test_tier_boundary_zero_is_ready():
    project = Project(id=1, name="P", slug="p")
    boms = [_bom(1, 1, "resistor", "10k", 1)]
    comps = [_comp(1, "resistor", "10k", 5)]
    tiers = analyze([project], boms, comps)
    assert len(tiers.ready) == 1
    assert len(tiers.arna13) == 0
    assert len(tiers.arna4plus) == 0


def test_tier_boundary_three_is_arna13():
    """Exactly 3 distinct missing parts -> ARNA 1-3 (upper bound)."""
    project = Project(id=1, name="P", slug="p")
    boms = [
        _bom(1, 1, "resistor", "10k", 1),
        _bom(2, 1, "resistor", "22k", 1),
        _bom(3, 1, "resistor", "47k", 1),
    ]
    comps = []  # all missing
    tiers = analyze([project], boms, comps)
    assert len(tiers.arna13) == 1
    assert tiers.arna13[0].missing_count == 3
    assert len(tiers.arna4plus) == 0


def test_tier_boundary_four_is_arna4plus():
    """Exactly 4 distinct missing parts -> ARNA 4+."""
    project = Project(id=1, name="P", slug="p")
    boms = [
        _bom(1, 1, "resistor", "10k", 1),
        _bom(2, 1, "resistor", "22k", 1),
        _bom(3, 1, "resistor", "47k", 1),
        _bom(4, 1, "resistor", "100k", 1),
    ]
    comps = []
    tiers = analyze([project], boms, comps)
    assert len(tiers.arna4plus) == 1
    assert tiers.arna4plus[0].missing_count == 4
    assert len(tiers.arna13) == 0


# -------------------------------------------------- misc
def test_project_with_no_bom_is_skipped():
    project = Project(id=1, name="Empty", slug="empty")
    tiers = analyze([project], [], [])
    assert len(tiers.ready) == 0
    assert len(tiers.arna13) == 0
    assert len(tiers.arna4plus) == 0


def test_summary_counts():
    project = Project(id=1, name="P", slug="p", status="prototype")
    boms = [_bom(1, 1, "resistor", "10k", 1)]
    comps = [
        _comp(1, "resistor", "10k", 5),
        Component(id=2, category="resistor", value="22k", quantity=1, min_quantity=5),  # low stock
    ]
    tiers = analyze([project], boms, comps)
    s = summary(comps, [project], tiers)
    assert s.total_components == 6      # 5 + 1
    assert s.total_unique_parts == 2
    assert s.total_projects == 1
    assert s.active_builds == 1         # prototype
    assert s.low_stock_count == 1
    assert s.ready_count == 1


# -------------------------------------------------- linked and shared stock
PROJECT = Project(id=1, name="P", slug="p")


def _missing(boms, comps, project=PROJECT):
    """(value, shortfall) of each missing part, or None when in no tier."""
    tiers = analyze([project], boms, comps)
    for status in tiers.ready + tiers.arna13 + tiers.arna4plus:
        return [(m.value, m.shortfall) for m in status.missing_parts]
    return None


def test_linked_substitute_counts():
    assert _missing([_bom(1, 1, "ic", "JRC4558", link=7)], [_comp(7, "ic", "TL072", 2)]) == []


def test_missing_substitute_is_named_after_the_linked_part():
    assert _missing([_bom(1, 1, "ic", "JRC4558", link=7)],
                    [_comp(7, "ic", "TL072", 0)]) == [("TL072", 1)]


def test_dangling_link_matches_by_text():
    assert _missing([_bom(1, 1, "ic", "TL072", link=99)], [_comp(7, "ic", "tl072", 1)]) == []


def test_linked_row_uses_only_the_linked_part():
    stock = [_comp(1, "capacitor", "100nF", 0), _comp(2, "capacitor", "100nF", 50)]
    assert _missing([_bom(1, 1, "capacitor", "100nF", link=1)], stock) == [("100nF", 1)]


def test_unlinked_rows_get_what_linked_rows_leave():
    stock = [_comp(1, "capacitor", "100nF", 2), _comp(2, "capacitor", "100nF", 1)]
    linked = _bom(1, 1, "capacitor", "100nF", 2, link=1)
    assert _missing([linked, _bom(2, 1, "capacitor", "0.1uF", 1)], stock) == []
    assert _missing([linked, _bom(2, 1, "capacitor", "0.1uF", 2)], stock) == [("0.1uF", 1)]


def test_linked_and_unlinked_rows_of_one_part_are_one_line():
    boms = [_bom(1, 1, "ic", "TL072", link=1), _bom(2, 1, "ic", "tl072")]
    assert _missing(boms, [_comp(1, "ic", "TL072", 1)]) == [("TL072", 1)]


@pytest.mark.parametrize("status", ["complete", "archived"])
def test_finished_projects_are_in_no_tier(status):
    done = Project(id=1, name="P", slug="p", status=status)
    assert _missing([_bom(1, 1, "ic", "TL072")], [_comp(1, "ic", "TL072", 1)], done) is None


def test_project_without_required_parts_is_not_ready():
    assert _missing([_bom(1, 1, "enclosure", "125B"), _bom(2, 1, "diode", "LED", is_optional=1)], []) is None


def test_negative_quantities_do_not_cancel_real_ones():
    stock = [_comp(1, "ic", "TL072", 1), _comp(2, "ic", "PT2399", -3)]
    boms = [_bom(1, 1, "ic", "TL072"), _bom(2, 1, "ic", "PT2399", 2), _bom(3, 1, "ic", "PT2399", -2)]
    assert _missing(boms, stock) == [("PT2399", 2)]
    assert summary(stock, [], analyze([], [], [])).total_components == 1
