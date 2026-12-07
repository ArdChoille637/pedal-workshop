# SPDX-License-Identifier: MIT
# Which stock a parts-list row uses, and what is missing. Same rules as the Mac app
# (WorkshopCore: PartValue.swift, BuildAnalyzer.swift). Pure Python that also runs on
# MicroPython, which has no Decimal and no re.fullmatch.

# Records are plain lists, to save memory. Positions:
P_ID, P_CAT, P_VAL, P_QTY, P_MIN, P_LOC, P_DESC, P_MPN = range(8)            # part
J_ID, J_NAME, J_TYPE, J_STATUS, J_NOTES, J_DESC = range(6)                   # project
R_ID, R_PID, R_CID, R_REF, R_CAT, R_VAL, R_QTY, R_OPT, R_NOTES = range(9)    # parts-list row

CATS = ("resistor", "capacitor", "inductor", "ic", "transistor", "diode", "potentiometer",
        "switch", "jack", "connector", "enclosure", "hardware", "consumable", "other")
TYPES = ("", "overdrive", "distortion", "fuzz", "delay", "reverb", "chorus", "flanger", "phaser",
         "compressor", "tremolo", "vibrato", "wah", "filter", "boost", "eq", "other")
STATUSES = ("design", "prototype", "parts_sourcing", "production", "complete", "archived")
FINISHED = ("complete", "archived")  # built or dropped: not waiting for parts
MAX_QTY = 99999


# ---- part values: "4k7" = "4.7k", "100n" = "0.1uF" ------------------------------
def _scaled(head, tail, exp):
    """head.tail times 10**exp, as plain decimal text without needless zeros."""
    if exp >= len(tail):
        whole, frac = head + tail + "0" * (exp - len(tail)), ""
    else:
        whole, frac = head + tail[:exp], tail[exp:]
    whole, frac = whole.lstrip("0") or "0", frac.rstrip("0")
    return whole + "." + frac if frac else whole


def _number(prefix, s, scales):
    """Reads "4.7k" or "4k7": digits, a multiplier, then optional decimals."""
    n = len(s)
    i = 0
    while i < n and s[i] in "0123456789.":
        i += 1
    j = n
    while j > i and s[j - 1] in "0123456789":
        j -= 1
    head, unit, tail = s[:i], s[i:j], s[j:]
    if (unit not in scales or not head.strip(".") or len(head) + len(tail) > 15
            or head.count(".") > (0 if tail else 1)):
        return None
    if not tail and "." in head:
        head, tail = head.split(".")
    return prefix + _scaled(head, tail, scales[unit])


def _ohms(s):
    for unit in ("ohms", "ohm", "ω", "Ω", "Ω"):  # lower() leaves Greek alone here
        if s.endswith(unit):
            s = s[:-len(unit)]
            break
    if s.endswith("kr") or s.endswith("mr"):
        s = s[:-1]
    if len(s) > 1 and s[0] == "r" and s[1] in "0123456789":  # "r47" is 0.47 ohm
        s = "0" + s
    # "m" means mega here: milliohm parts don't occur in pedals
    return _number("ohm", s, {"": 0, "r": 0, "k": 3, "m": 6, "meg": 6, "g": 9})


def _micro(s):
    return s.replace("µ", "u").replace("μ", "u")  # micro sign, Greek mu


def _farads(s):
    """In picofarads. A bare number is not accepted: its unit is unknown."""
    s = _micro(s)
    if s.endswith("f"):
        s = s[:-1]
    return _number("pf", s, {"p": 0, "n": 3, "u": 6})


def _henries(s):
    s = _micro(s)
    scales = {"n": 0, "u": 3, "m": 6}  # in nanohenries; "m" means milli here
    if s.endswith("h"):
        s = s[:-1]
        scales[""] = 9
    return _number("nh", s, scales)


# Longest first, so "antilog" is not read as "log".
_TAPERS = (("reverseaudio", "c"), ("logarithmic", "a"), ("reverselog", "c"), ("antilog", "c"),
           ("reverse", "c"), ("linear", "b"), ("audio", "a"), ("log", "a"), ("lin", "b"),
           ("rev", "c"), ("a", "a"), ("b", "b"), ("c", "c"), ("w", "w"))


def _pot(s):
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


def part_key(cat, val):
    """(category, value, is_numeric). Equal keys are the same part."""
    cat = (cat or "").strip().lower()
    text = (val or "").strip().lower()
    s = "".join(text.split())
    got = None
    if cat == "resistor":
        got = _ohms(s) or _farads(s)
    elif cat == "potentiometer":
        got = _pot(s)
    elif cat == "capacitor":
        got = _farads(s)
    elif cat == "inductor":
        got = _henries(s)
    return (cat, text if got is None else got, got is not None)


def size_of(key):
    """A number to sort values by: 470 before 1k before 10k."""
    if not key[2]:
        return 0.0
    s = key[1]
    i = 0
    while i < len(s) and s[i] not in "0123456789":
        i += 1
    return float(s[i:])


def satisfies(have, want):
    """True if a part with key `have` is what `want` asks for. A pot asked for without
    a taper is satisfied by any taper."""
    if have == want:
        return True
    return (have[0] == want[0] == "potentiometer" and have[2] and want[2]
            and have[1][:1] in "abcw" and have[1][1:] == want[1])


# ---- stock ------------------------------------------------------------------------
def countable(q):
    return min(max(q, 0), 1000000000)


def is_low(p):
    return p[P_MIN] > 0 and p[P_QTY] < p[P_MIN]


def is_required(r):
    """Optional rows and the enclosure never hold up a build."""
    return not r[R_OPT] and r[R_CAT].strip().lower() != "enclosure"


class Need:
    """The combined demand of all rows that share one source."""
    def __init__(self, source, rows, linked, available, short):
        self.source = source
        self.rows = rows
        self.linked = linked  # the part, when a row is linked: that is what gets bought
        self.available = available
        self.short = short
        self.cat = linked[P_CAT] if linked else rows[0][R_CAT]
        self.val = linked[P_VAL] if linked else rows[0][R_VAL]


class Stock:
    """The inventory, with each part's key worked out once. Quantities are read live.
    A source is a part id (linked, or the only match) or a key (every match)."""
    def __init__(self, parts):
        self.by_id = {}
        self.key = {}
        self.ids = {}
        for p in parts:
            k = part_key(p[P_CAT], p[P_VAL])
            self.by_id[p[P_ID]] = p
            self.key[p[P_ID]] = k
            self.ids.setdefault(k, []).append(p[P_ID])

    def source(self, r):
        if r[R_CID] in self.by_id:
            return r[R_CID]
        k = part_key(r[R_CAT], r[R_VAL])
        ids = self.ids.get(k, ())
        return ids[0] if len(ids) == 1 else k

    def part_ids(self, source):
        return [source] if isinstance(source, int) else self.ids.get(source, [])

    def needs(self, rows):
        """Rows for one exact part take from that part first. Rows that accept any
        matching part share what is left."""
        groups = {}
        for r in rows:
            groups.setdefault(self.source(r), []).append(r)
        demand = {}
        for s in groups:
            demand[s] = sum(countable(r[R_QTY]) for r in groups[s])
        out = []
        for s in sorted(groups, key=lambda s: (self.key[s], s) if isinstance(s, int) else (s, -1)):
            linked = None
            if isinstance(s, int):
                have = countable(self.by_id[s][P_QTY])
                if any(r[R_CID] == s for r in groups[s]):
                    linked = self.by_id[s]
            else:
                have = sum(max(0, countable(self.by_id[i][P_QTY]) - demand.get(i, 0))
                           for i in self.ids.get(s, ()))
            out.append(Need(s, groups[s], linked, have, max(0, demand[s] - have)))
        return out

    def missing(self, project, rows):
        """How many different parts a build still lacks. None = not waiting for parts
        (finished, or no required rows)."""
        rows = [r for r in rows if is_required(r)]
        if project[J_STATUS] in FINISHED or not rows:
            return None
        return sum(1 for n in self.needs(rows) if n.short)

    def shopping(self, rows):
        """What to buy for one project. Optional rows are left out; the enclosure is
        included, because it has to be bought too."""
        return [n for n in self.needs([r for r in rows if not r[R_OPT]]) if n.short]

    def availability(self, rows):
        """{row id: (pieces the row can draw on, enough?)}. Rows no part matches are absent."""
        wanted = [r for r in rows if not r[R_OPT]]
        optional = [(r, self.source(r)) for r in rows if r[R_OPT]]
        base = self.needs(wanted)
        out = {}
        for n in base:
            if self.part_ids(n.source):
                for r in n.rows:
                    out[r[R_ID]] = (n.available, not n.short)
        done = []
        for _, s in optional:
            ids = self.part_ids(s)
            if not ids or s in done:
                continue
            done.append(s)
            # Optional rows share what the required rows leave; rows for one exact
            # part go first here too.
            first = wanted + [r for r, o in optional if o != s and o in ids]
            mine = [r for r, o in optional if o == s]
            before = sum(n.short for n in self.needs(first))
            after = self.needs(first + mine)
            total = sum(n.short for n in after)
            for n in after:
                if n.source == s:
                    for r in mine:
                        out[r[R_ID]] = (n.available, not n.short and total == before)
        return out
