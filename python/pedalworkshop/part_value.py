# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Pedal Workshop Contributors
"""Part identity for stock matching. Port of WorkshopCore/Models/PartValue.swift.

Two spellings of the same part ("4k7" and "4.7 kΩ", "100n" and "0.1µF") give
equal keys. Only resistor, potentiometer, capacitor and inductor values are
read as numbers: "1N4148" and "2N3904" are names, not nanofarads.
"""

import re
from decimal import Decimal
from typing import Dict, NamedTuple, Optional

from .models import Component


class PartKey(NamedTuple):
    category: str
    value: str
    # True when the value was read as an electrical quantity, not as text.
    is_numeric: bool


def part_key(category: str, value: str) -> PartKey:
    category = (category or "").strip().lower()
    text = (value or "").strip().lower()
    parsed = _parse("".join(text.split()), category)
    return PartKey(category, text if parsed is None else parsed, parsed is not None)


def display_value(comp: Component) -> str:
    """The value, with its unit when the value alone is a bare number ("10" + "uF").

    A value with its own unit ignores value_unit: the sample data pairs "100nF"
    with "farad".
    """
    number = (comp.value or "").strip()
    unit = (comp.value_unit or "").strip()
    if (unit and unit.lower() not in ("ohm", "ohms", "r", "ω")
            and re.fullmatch(r"[0-9.]*", number)
            and part_key(comp.category, number + unit).is_numeric):
        return number + unit
    return comp.value


def component_key(comp: Component) -> PartKey:
    return part_key(comp.category, display_value(comp))


def _parse(s: str, category: str) -> Optional[str]:
    """A key such as "ohm4700", or None when the text is not fully understood."""
    if category == "resistor":
        # A value in nanofarads filed under resistors still has one meaning.
        return _ohms(s) or _farads(s)
    if category == "potentiometer":
        return _pot(s)
    if category == "capacitor":
        return _farads(s)
    if category == "inductor":
        return _henries(s)
    return None


# Longest first, so "antilog" is not read as "log".
_TAPERS = [
    ("reverseaudio", "c"), ("logarithmic", "a"), ("reverselog", "c"), ("antilog", "c"),
    ("reverse", "c"), ("linear", "b"), ("audio", "a"), ("log", "a"), ("lin", "b"), ("rev", "c"),
    ("a", "a"), ("b", "b"), ("c", "c"), ("w", "w"),
]


def _pot(s: str) -> Optional[str]:
    """Taper plus resistance, using the modern code (A = audio, B = linear).

    Without a taper the key is the bare resistance, which matches no taper.
    """
    if s.endswith("taper"):
        s = s[:-5]
    for word, code in _TAPERS:
        if s.endswith(word):
            ohms = _ohms(s[:-len(word)])
            if ohms:
                return code + ohms
        if s.startswith(word):
            ohms = _ohms(s[len(word):])
            if ohms:
                return code + ohms
    return _ohms(s)


def _ohms(s: str) -> Optional[str]:
    for unit in ("ohms", "ohm", "ω"):
        if s.endswith(unit):
            s = s[:-len(unit)]
            break
    if s.endswith(("kr", "mr")):
        s = s[:-1]
    # "r47" is 0.47 ohm.
    if re.match(r"r[0-9]", s):
        s = "0" + s
    # "m" means mega here: milliohm parts don't occur in pedals.
    return _number("ohm", s, {"": 1, "r": 1, "k": 10**3, "m": 10**6, "meg": 10**6, "g": 10**9})


def _farads(s: str) -> Optional[str]:
    """In picofarads. A bare number is not accepted, because its unit is unknown."""
    s = _micro_as_u(s)
    if s.endswith("f"):
        s = s[:-1]
    return _number("pf", s, {"p": 1, "n": 10**3, "u": 10**6})


def _henries(s: str) -> Optional[str]:
    """In nanohenries. "m" means milli here."""
    s = _micro_as_u(s)
    scales = {"n": 1, "u": 10**3, "m": 10**6}
    if s.endswith("h"):
        s = s[:-1]
        scales[""] = 10**9
    return _number("nh", s, scales)


def _micro_as_u(s: str) -> str:
    """The micro sign and the Greek letter mu look alike but are different characters."""
    return s.replace("µ", "u").replace("μ", "u")


def _number(prefix: str, s: str, scales: Dict[str, int]) -> Optional[str]:
    """Reads "4.7k" or "4k7": digits, a multiplier, then optional decimals."""
    m = re.fullmatch(r"([0-9.]*)([^0-9]*)([0-9]*)", s)
    if not m:
        return None
    head, unit, tail = m.groups()
    if (unit not in scales or not head.strip(".")
            or head.count(".") > (0 if tail else 1)
            or len(head) + len(tail) > 15):
        return None
    n = Decimal("{}.{}".format(head, tail) if tail else "0" + head) * scales[unit]
    return "{}{:f}".format(prefix, n.normalize())
