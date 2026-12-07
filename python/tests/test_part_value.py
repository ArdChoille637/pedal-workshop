# SPDX-License-Identifier: MIT
"""Part matching tests. Mirrors PartValueTests in PartTests.swift."""

import os
import sys

import pytest

sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), "..")))

from pedalworkshop.models import Component
from pedalworkshop.part_value import component_key, part_key


def same(a, b, category):
    return part_key(category, a) == part_key(category, b)


@pytest.mark.parametrize("a, b", [
    ("4k7", "4.7k"), ("4k7", "4700"), ("4.7 kΩ", "4k7"), ("10 kΩ", "10k"), ("1R5", "1.5"),
    ("0R1", "0.1"), ("R47", "0.47"), ("2R2", "2.2R"), ("470 R", "470"), ("1k", "1k0"), ("1k", "1.0k"),
    ("1M", "1Meg"), ("1M", "1000k"), ("10k\n", "10k"), ("10 k", "10K ohms"), ("4.7kr", "4k7"),
    ("470 ohms", "470r"), ("470Ω", "470"), ("1m5", "1.5m"), ("2n2", "2.2n"),
])
def test_same_resistor(a, b):
    assert same(a, b, "resistor")


@pytest.mark.parametrize("a, b", [
    ("100n", "100nF"), ("100n", "0.1uF"), ("100nF", ".1µF"), ("1uF", "1μF"), ("2n2", "2.2nF"),
    ("4n7F", "4.7nF"), ("4u7", "4.7 uF"), ("1000pF", "1nF"),
])
def test_same_capacitor(a, b):
    assert same(a, b, "capacitor")


@pytest.mark.parametrize("a, b", [
    ("B100K", "100k linear"), ("A100k", "100k audio"), ("100kA", "100k log"), ("C500K", "500k reverse log"),
    ("B1M", "1000k lin"), ("100k linear taper", "b100k"), ("100k", "100 kΩ"),
])
def test_same_pot(a, b):
    assert same(a, b, "potentiometer")


@pytest.mark.parametrize("a, b", [("100mH", "0.1H"), ("10uH", "10000nH"), ("4u7", "4.7µH")])
def test_same_inductor(a, b):
    assert same(a, b, "inductor")


@pytest.mark.parametrize("a, b, category", [
    ("1k", "10k", "resistor"), ("10k", "10k 1%", "resistor"), ("r", "0", "resistor"),
    ("10nF", "10uF", "capacitor"), ("100", "100pF", "capacitor"),
    ("A100k", "B100k", "potentiometer"), ("100k", "B100k", "potentiometer"),
    ("B100K dual", "B100K", "potentiometer"), ("1mH", "1H", "inductor"),
    ("1N4148", "1.4148n", "diode"), ("2N2", "2.2n", "transistor"), ("470R", "470", "ic"),
])
def test_different(a, b, category):
    assert not same(a, b, category)


def test_other_parts_compare_as_trimmed_text():
    assert same(" tl072\n", "TL072", "ic")
    assert part_key(" Resistor ", "1k") == part_key("resistor", "1K")


def test_unit_field_counts_only_for_bare_numbers():
    def capacitor(value, unit):
        return component_key(Component(id=1, category="capacitor", value=value, value_unit=unit))

    assert capacitor("10", "uF") == part_key("capacitor", "10uF")
    assert capacitor("10", "uF") != capacitor("10", "pF")
    assert capacitor("100nF", "farad") == part_key("capacitor", "100n")
