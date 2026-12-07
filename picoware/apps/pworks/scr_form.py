# SPDX-License-Identifier: MIT
# Details of one part, or of one row in a project's parts list. Every change counts at
# once: there is no Save button.
from picoware.system.buttons import BUTTON_UP, BUTTON_DOWN, BUTTON_LEFT, BUTTON_RIGHT, BUTTON_BACK
from pworks import stock as sk
from pworks.app import title
from pworks.ui import SELECT

# (label, position in the record, kind)
PART = (("Category", sk.P_CAT, "cat"), ("Value", sk.P_VAL, "must"), ("In stock", sk.P_QTY, "num"),
        ("Low below", sk.P_MIN, "num"), ("Location", sk.P_LOC, "text"),
        ("Description", sk.P_DESC, "text"), ("Part number", sk.P_MPN, "text"),
        ("Delete part", 0, "del"))
ROW = (("Category", sk.R_CAT, "cat"), ("Value", sk.R_VAL, "must"), ("Quantity", sk.R_QTY, "num"),
       ("Reference", sk.R_REF, "text"), ("Optional", sk.R_OPT, "flag"), ("Uses", sk.R_CID, "link"),
       ("Notes", sk.R_NOTES, "text"), ("Delete row", 0, "del"))


def fields(a):
    return PART if a.form[0] == "part" else ROW


def put(a, i, v):
    s = a.store
    (s.set_part if a.form[0] == "part" else s.set_row)(a.form[1], i, v)
    a.changed()


def bump(a, i, d):
    rec = a.form[1]
    if a.form[0] == "part" and i == sk.P_QTY:
        a.store.adjust(rec, d)
        a.changed()
    else:
        put(a, i, max(0, min(max(sk.MAX_QTY, rec[i]), rec[i] + d)))


def draw(a):
    kind, rec = a.form
    out = []
    for label, i, how in fields(a):
        v = rec[i]
        if how == "del":
            out.append(label)
            continue
        if how == "cat":
            v = title(v)
        elif how == "flag":
            v = "Yes" if v else "No"
        elif how == "link":
            p = a.store.find(a.store.parts, v)
            v = p[sk.P_VAL] + " " + p[sk.P_DESC] if p else "any part with this value"
        elif how == "num":
            v = "< %d >" % v
        out.append("%s: %s" % (label, v if v != "" else "-"))
    hint = "Up/Dn  L/R change number  Enter edit  Back done"
    a.begin(rec[sk.P_VAL if kind == "part" else sk.R_VAL], hint)
    a.list_view(out, big=False)
    a.end()


def key(a, b):
    fs = fields(a)
    label, i, how = fs[a.sel]
    rec = a.form[1]
    a.msg = ""
    if b == BUTTON_BACK:
        a.back()
    elif b == BUTTON_UP:
        a.sel = (a.sel - 1) % len(fs)
    elif b == BUTTON_DOWN:
        a.sel = (a.sel + 1) % len(fs)
    elif b in (BUTTON_LEFT, BUTTON_RIGHT):
        if how == "num":
            bump(a, i, 1 if b == BUTTON_RIGHT else -1)
    elif b in SELECT:
        if how == "cat":
            a.pick("Category", sk.CATS, rec[i], lambda v: put(a, i, v))
        elif how == "flag":
            put(a, i, 0 if rec[i] else 1)
        elif how == "num":
            a.ask(label, "", lambda t: typed(a, i, t), 5)
        elif how == "link":
            choose(a, rec)
        elif how == "del":
            a.ask_confirm(label + "?", lambda: delete(a))
        else:
            a.ask_text(label, rec[i], lambda t: text(a, i, how, t), 60)


def text(a, i, how, t):
    t = t.strip()
    if t or how != "must":
        put(a, i, t)


def typed(a, i, t):
    t = t.strip()
    if not t:
        return
    if not t.isdigit():
        a.flash("Type a whole number")
        return
    put(a, i, min(sk.MAX_QTY, int(t)))


def choose(a, rec):
    """Link the row to one exact part, or let it use any part with its value."""
    cat = rec[sk.R_CAT].strip().lower()
    parts = a.sorted_parts(lambda p: p[sk.P_CAT].strip().lower() == cat)
    items = [("Any part with this value", lambda: put(a, sk.R_CID, None))]
    at = 0
    for p in parts:
        if p[sk.P_ID] == rec[sk.R_CID]:
            at = len(items)
        items.append(("%s %s (%d)" % (p[sk.P_VAL], p[sk.P_DESC][:14], p[sk.P_QTY]),
                      lambda p=p: put(a, sk.R_CID, p[sk.P_ID])))
    a.popup("Which part does it use?", items, at)


def delete(a):
    kind, rec = a.form
    if kind == "part":
        a.store.delete_part(rec)
        if a.lst and rec in a.lst[1]:
            a.lst[1].remove(rec)
    else:
        a.store.delete_row(rec)
    a.changed()
    a.back()
