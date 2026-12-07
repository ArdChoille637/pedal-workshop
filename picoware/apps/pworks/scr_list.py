# SPDX-License-Identifier: MIT
# A list of parts. Left/Right takes a piece out or puts one in, without opening the part.
from picoware.system.buttons import (
    BUTTON_UP, BUTTON_DOWN, BUTTON_LEFT, BUTTON_RIGHT, BUTTON_BACK,
    BUTTON_PLUS, BUTTON_EQUAL, BUTTON_MINUS, BUTTON_SPACE, BUTTON_O,
)
from pworks import blades as bl
from pworks import stock as sk
from pworks.app import title
from pworks.ui import V, F_HINT, SELECT


def rows(a):
    got = a.icache.get("list screen")
    if got is None:
        parts = a.lst[1]
        mixed = any(p[sk.P_CAT] != parts[0][sk.P_CAT] for p in parts)
        got = []
        for p in parts:
            name = p[sk.P_VAL] + ("  " + title(p[sk.P_CAT]) if mixed else "")
            got.append("%s\t%s%d" % (name, "!low  " if sk.is_low(p) else "", p[sk.P_QTY]))
        a.icache["list screen"] = got
    return got


def draw(a):
    parts = a.lst[1]
    a.sel = min(a.sel, max(0, len(parts) - 1))
    a.begin(a.lst[0], "L/R take or add 1   Enter details   Back", "%d" % len(parts))
    top = a.body_top + 14
    if parts:
        p = parts[a.sel]
        about = "  ".join(x for x in (p[sk.P_LOC], p[sk.P_DESC], p[sk.P_MPN]) if x)
        a.t(V(12, a.body_top), (about or "No details")[:a.hcols - 3], bl.MUTED, F_HINT)
        a.list_view(rows(a), top=top, big=False)
    else:
        a.t(V(12, top), "No parts left in this list", bl.MUTED)
    a.end()


def key(a, b):
    n = len(a.lst[1])
    a.msg = ""
    if b == BUTTON_BACK:
        a.back()
    elif not n:
        return
    elif b == BUTTON_UP:
        a.sel = (a.sel - 1) % n
    elif b == BUTTON_DOWN:
        a.sel = (a.sel + 1) % n
    elif b in (BUTTON_LEFT, BUTTON_MINUS):
        a.store.adjust(a.lst[1][a.sel], -1)
        a.changed()
    elif b in (BUTTON_RIGHT, BUTTON_PLUS, BUTTON_EQUAL):
        a.store.adjust(a.lst[1][a.sel], 1)
        a.changed()
    elif b in SELECT or b in (BUTTON_SPACE, BUTTON_O):
        a.open_form("part", a.lst[1][a.sel])
