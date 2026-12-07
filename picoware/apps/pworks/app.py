# SPDX-License-Identifier: MIT
# App core: blades menu, popups, text entry, saving. The menu is the one from SongPad.
# The other screens live in pworks/scr_<mode>.py and are imported only while open.
from picoware.system.buttons import (
    BUTTON_UP, BUTTON_DOWN, BUTTON_LEFT, BUTTON_RIGHT, BUTTON_BACK, BUTTON_SPACE,
    BUTTON_F, BUTTON_N, BUTTON_O,
)
from pworks import blades as bl
from pworks import stock as sk
from pworks.store import Store, CLIPPED
from pworks.ui import V, FG, YELLOW, F_HINT, F_BODY, F_BIG, SELECT, VERSION

UPPER = ("ic", "eq", "led", "lfo")


def title(word):
    """A stored keyword as a title: "ic" is "IC", "parts_sourcing" is "Parts Sourcing"."""
    return " ".join(w.upper() if w in UPPER else w[:1].upper() + w[1:]
                    for w in word.replace("_", " ").split())


def plain(text):
    """The PicoCalc's fonts only have the basic characters."""
    for c in text:
        if not " " <= c <= "~":
            break
    else:
        return text
    out = ""
    for c in text.replace("\u2126", "ohm").replace("\u03a9", "ohm"):
        out += c if " " <= c <= "~" else "u" if c in "\u00b5\u03bc" else " " if c == "\n" else "?"
    return out


def plural(n, word):
    return "%d %s%s" % (n, word, "" if n == 1 else "s")


class App:
    def __init__(self, vm):
        self.vm = vm
        self.d = vm.draw
        self.W = self.d.size.x
        self.H = self.d.size.y
        # Font sizes are passed per call, so the system's own font stays as it is.
        self.cw, self.ch = self.metrics(F_BODY)
        self.lh = self.ch + 3
        self.bcw, bch = self.metrics(F_BIG)
        self.blh = bch + 6
        hcw, hch = self.metrics(F_HINT)
        self.hcols = self.W // hcw
        self.hint_h = hch + 4
        self.top_h = bch + 6  # title bar height
        self.body_top = self.top_h + 6
        self.store = Store(vm.storage)
        self.cfg = self.store.settings()
        self.mode = "blades"
        self.mods = []       # loaded screen modules, newest last: [(mode, module)]
        self.bset = "home"   # which row of blades: "home" or "project" (one is open)
        self.bi = 0          # index of the open blade
        self.bsel = {}       # remembered selection per blade
        self.bscroll = {}
        self.icache = {}     # rows per blade, so moving around does not work them out again
        self.recs = {}       # the records behind those rows
        self.miss = False    # the last draw had to fill icache (do not time that frame)
        self.ft = 70         # measured ms to draw one blade frame (drives the animation)
        self.pop = None      # open popup: {"t": title, "i": [(label, fn)], "s": sel, "o": scroll}
        self.anim = None     # running animation: (kind, from_blade, start_ms, duration_ms)
        self.stack = []
        self.sel = 0
        self.scroll = 0
        self.msg = ""
        self.dirty = True
        self.ask_cb = None
        self.ask_max = 0
        self.ask_new = False  # a text prompt was opened this tick and is not drawn yet
        self.prev_mode = "blades"
        self.proj = None     # the open project
        self.home = 0        # the home blade it was opened from
        self.lst = None      # list screen: (title, function giving its parts)
        self.form = None     # form screen: ("part" or "row", record)
        self.edit_at = None  # when the last change was made, until it is saved
        self.stk = None      # the inventory, keyed for matching: (store.shape, Stock)
        if self.store.error:
            self.msg = self.store.error
        self.start_anim("intro")

    # ---------------------------------------------------------- drawing
    def t(self, pos, text, color, size=F_BODY):
        self.d.text(pos, plain(text), color, size)

    def metrics(self, size):
        f = self.d.get_font(size)
        return max(f.width + f.spacing, 5), f.height

    def pal(self, i):
        """Blade color number i (0-4) in the chosen theme."""
        th = bl.THEMES[self.cfg.get("theme", 0) % len(bl.THEMES)][1]
        return th[i % len(th)]

    def accent(self):
        """Color of the blade we are in (editors inherit it from the blade they came from)."""
        return self.blade()[2]

    def header(self, x, w, title, col, right=""):
        """Glossy title band: lighter top half, bright top edge, dark bottom edge."""
        d = self.d
        d.fill_rectangle(V(x, 0), V(w, self.top_h), col)
        d.fill_rectangle(V(x, 0), V(w, self.top_h // 2), bl.shade(col, 125))
        d.fill_rectangle(V(x, 0), V(w, 1), bl.shade(col, 160))
        d.fill_rectangle(V(x, self.top_h - 2), V(w, 2), bl.shade(col, 55))
        hcw = self.W // self.hcols
        room = w - 12 - (len(right) * hcw + 8 if right else 0)
        title = title[: max(0, room // self.bcw)]
        if title:
            self.t(V(x + 7, 4), title, bl.shade(col, 40), F_BIG)  # soft drop shadow
            self.t(V(x + 6, 3), title, FG, F_BIG)
        if right:
            self.t(V(x + w - len(right) * hcw - 6, (self.top_h - 8) // 2), right, FG, F_HINT)

    def hintbar(self, text):
        d = self.d
        y = self.H - self.hint_h
        d.fill_rectangle(V(0, y), V(self.W, self.hint_h), bl.PANEL)
        d.fill_rectangle(V(0, y), V(self.W, 1), bl.shade(self.accent(), 75))
        self.t(V(4, y + 3), text[: self.hcols - 1], bl.BARTEXT, F_HINT)

    def toast(self, x, w):
        """Status message as a small card at the bottom of columns x..x+w."""
        if not self.msg or w < 60:
            return
        d, col = self.d, self.accent()
        y = self.bottom() - self.lh - 4
        d.fill_rectangle(V(x + 4, y), V(w - 8, self.lh + 4), bl.shade(col, 55))
        d.fill_rectangle(V(x + 4, y), V(3, self.lh + 4), FG)
        self.t(V(x + 12, y + 2), self.msg[: (w - 22) // self.cw], FG)

    def begin(self, title, hint="", right=""):
        self.d.erase()
        self.header(0, self.W, title, self.accent(), right)
        if hint:
            self.hintbar(hint)
        self.toast(0, self.W)

    def end(self):
        if self.pop:
            self.draw_pop()
        self.d.swap()
        self.dirty = False

    def bottom(self):
        """First y below the usable body (top of the hint bar)."""
        return self.H - self.hint_h - 2

    def body_rows(self, top=None, lh=None):
        top = self.body_top if top is None else top
        lh = self.lh if lh is None else lh
        reserve = self.lh + 6 if self.msg else 0
        return max(1, (self.bottom() - reserve - top) // lh)

    def sel_bar(self, x, y, w, h, col):
        """Selection highlight: soft corners, a bright top edge and a white tick."""
        d = self.d
        d.fill_rectangle(V(x + 1, y), V(w - 2, h), col)
        d.fill_rectangle(V(x, y + 1), V(w, h - 2), col)
        d.fill_rectangle(V(x + 1, y), V(w - 2, 1), bl.shade(col, 150))
        d.fill_rectangle(V(x, y + 3), V(3, h - 6), FG)

    def list_view(self, items, top=None, big=True, x=0, w=None, hi=None, chev=False):
        """Draw a scrolling selectable list (big font for menus) in columns x..x+w.
        An item may carry a small right-hand note after a tab: "Verse\t2 lines"."""
        top = self.body_top if top is None else top
        w = self.W - x if w is None else w
        if w < 60:
            return
        hi = self.accent() if hi is None else hi
        lh = self.blh if big else self.lh + 4
        size, cw = (F_BIG, self.bcw) if big else (F_BODY, self.cw)
        cols = max(0, (w - 22) // cw - (2 if chev else 0))
        rows = self.body_rows(top, lh)
        self.scroll = bl.scroll_for(self.sel, self.scroll, rows)
        pad = 3 if big else 2
        plus = bl.shade(hi, 170)
        hcw = self.W // self.hcols
        for i in range(self.scroll, min(len(items), self.scroll + rows)):
            y = top + (i - self.scroll) * lh
            parts = items[i].split("\t")
            text = parts[0]
            new = text[:1] == "+"
            room = cols
            if i == self.sel:
                self.sel_bar(x + 3, y, w - 9, lh, hi)
            if len(parts) > 1:
                note = parts[1]
                warn = note[:1] == "!"  # a shortage: drawn in yellow
                note = note.lstrip("!")
                nx = x + w - (cw + 18 if chev else 12) - len(note) * hcw
                if nx >= x + 12 + 4 * cw:  # only when the row still has room for a name
                    room = min(cols, (nx - x - 16) // cw)
                    self.t(V(nx, y + (lh - 8) // 2), note,
                           YELLOW if warn else FG if i == self.sel else bl.MUTED, F_HINT)
            self.t(V(x + 12, y + pad), text[:room],
                   FG if i == self.sel or not new else plus, size)
            if chev and not new:
                self.t(V(x + w - cw - 12, y + pad), ">",
                       FG if i == self.sel else bl.MUTED, size)
        if len(items) > rows:  # scroll bar: dim track, accent thumb
            span = self.bottom() - top
            h = max(8, span * rows // len(items))
            y = top + (span - h) * self.scroll // max(1, len(items) - rows)
            self.d.fill_rectangle(V(x + w - 4, top), V(2, span), bl.BAR)
            self.d.fill_rectangle(V(x + w - 4, y), V(2, h), hi)

    def flash(self, text):
        self.msg = text
        self.dirty = True

    # ---------------------------------------------------------- screens + navigation
    def scr(self):
        """The module for the current screen, imported on first use. Only the two
        most recent screens stay loaded."""
        for m in self.mods:
            if m[0] == self.mode:
                return m[1]
        import sys
        import gc
        name = "pworks.scr_" + self.mode
        gc.collect()
        __import__(name)
        mod = sys.modules[name]
        self.mods.append((self.mode, mod))
        while len(self.mods) > 2:
            old = self.mods.pop(0)[0]
            sys.modules.pop("pworks.scr_" + old, None)
            try:
                delattr(sys.modules["pworks"], "scr_" + old)
            except Exception:
                pass
        gc.collect()
        return mod

    def go(self, mode, push=True):
        prev = (self.mode, self.sel, self.scroll)
        self.mode = mode
        self.sel = self.scroll = 0
        try:
            m = self.scr()
            if hasattr(m, "enter"):
                m.enter(self)
        except Exception as e:
            print("[PedalWorkshop] cannot open", mode, type(e).__name__, e)
            self.mode, self.sel, self.scroll = prev
            self.flash("Could not open that (%s)" % type(e).__name__)
            return False
        if push:
            self.stack.append(prev)
        self.msg = ""
        self.icache = {}
        self.dirty = True
        return True

    def back(self):
        self.msg = ""
        self.icache = {}
        self.dirty = True
        if self.stack:
            self.mode, self.sel, self.scroll = self.stack.pop()
            return True
        self.mode = "blades"
        return False

    # ---------------------------------------------------------- text entry
    def ask(self, title, initial, cb, max_chars=0):
        kb = self.vm.keyboard
        kb.reset()
        kb.title = title
        kb.response = initial
        self.ask_cb = cb
        self.ask_max = max_chars
        self.prev_mode = self.mode
        self.mode = "ask"
        # The prompt is drawn on the next tick, not here. Picoware's text screen reads
        # its key from vm.button (since late 2026), and that still holds the Enter that
        # opened this prompt until the tick is over. Drawn now, the prompt would take
        # that Enter as "save" and close itself.
        self.ask_new = True
        self.vm.input_manager.reset()

    def run_ask(self, button):
        kb = self.vm.keyboard
        if button == BUTTON_BACK:
            self.finish_ask(None)
            return
        first, self.ask_new = self.ask_new, False
        running = kb.run(force=first, max_characters=self.ask_max)
        if kb.is_finished:
            self.finish_ask(kb.response)
        elif not running:
            self.finish_ask(None)

    def finish_ask(self, text):
        self.vm.keyboard.reset()
        self.mode = self.prev_mode
        cb, self.ask_cb = self.ask_cb, None
        self.vm.input_manager.reset()
        self.icache = {}
        self.dirty = True
        if text is not None and cb:
            cb(text)

    # ---------------------------------------------------------- saving + run loop
    SAVE_MS = 1500  # save this soon after the last change
    def now(self):
        from time import ticks_ms
        return ticks_ms()

    def since(self, t0):
        from time import ticks_ms, ticks_diff
        return ticks_diff(ticks_ms(), t0)

    def stock(self):
        if self.stk is None or self.stk[0] != self.store.shape:
            self.stk = (self.store.shape, sk.Stock(self.store.parts))
        return self.stk[1]

    def changed(self):
        """Call after a change: rows are worked out again and a save is due soon."""
        self.icache = {}
        self.dirty = True
        if self.store.dirty:
            self.edit_at = self.now()

    def flush(self):
        """Save now if anything changed. On failure it is tried again a little later."""
        if not self.store.dirty:
            return True
        try:
            ok = self.store.save()
        except Exception as e:
            print("[PedalWorkshop] save:", type(e).__name__, e)
            ok = False
        self.edit_at = None if ok else self.now()
        if not ok:
            self.flash("NOT SAVED: check the SD card")
        return ok

    def tick(self):
        b = self.vm.button
        if b == -1 and self.edit_at is not None and self.since(self.edit_at) >= self.SAVE_MS:
            self.flush()
        if self.mode == "ask":
            self.run_ask(b)
            return
        if self.mode == "blades" and self.anim:
            if b == -1:  # no key: draw the next animation frame
                self.draw_blades()
                return
            self.anim = None  # a key press skips the rest of the animation
        if b == -1:
            if self.dirty:
                self.draw()
            return
        self.vm.input_manager.reset()
        if self.pop:
            self.key_pop(b)
        elif self.mode == "blades":
            self.key_blades(b)
        else:
            try:
                m = self.scr()
            except Exception as e:
                self.lost(e)
                return
            m.key(self, b)
        if self.mode != "ask":
            self.draw()

    def draw(self):
        if self.mode == "blades":
            self.draw_blades()
            return
        try:
            m = self.scr()
        except Exception as e:
            self.lost(e)
            return
        m.draw(self)

    def lost(self, e):
        """A screen could not be (re)loaded, e.g. no memory: fall back to the menu."""
        print("[PedalWorkshop] screen lost", self.mode, type(e).__name__, e)
        self.mode, self.stack, self.pop = "blades", [], None
        self.flash("Screen closed (%s)" % type(e).__name__)
        self.draw_blades()

    # ================================================================ POPUPS
    # Up/Down picks, Enter runs the item, Back closes. An item's fn may be None.
    POP_ROWS = 8

    def popup(self, text, items, sel=0):
        self.pop = {"t": text, "i": items, "s": sel, "o": 0}
        self.dirty = True

    def ask_confirm(self, text, cb):
        self.popup(text, [("No", None), ("Yes", cb)])

    def key_pop(self, b):
        p = self.pop
        n = len(p["i"])
        if b == BUTTON_UP:
            p["s"] = (p["s"] - 1) % n
        elif b == BUTTON_DOWN:
            p["s"] = (p["s"] + 1) % n
        elif b in SELECT:
            fn = p["i"][p["s"]][1]
            self.pop = None
            self.msg = ""
            self.icache = {}
            if fn:
                fn()
            self.icache = {}
        elif b == BUTTON_BACK:
            self.pop = None
        self.dirty = True

    def draw_pop(self):
        p, d = self.pop, self.d
        col = self.accent()
        lh = self.lh + 7
        n = len(p["i"])
        rows = min(n, self.POP_ROWS)
        p["o"] = bl.scroll_for(p["s"], p["o"], rows)
        x, w = 22, self.W - 44
        th = self.lh + 9  # title band
        h = th + 6 + rows * lh + 6
        y = max(6, (self.bottom() - h) // 2)
        d.fill_rectangle(V(x - 2, y - 2), V(w + 4, h + 4), bl.shade(col, 55))  # frame
        d.fill_rectangle(V(x, y), V(w, h), bl.PANEL)
        d.fill_rectangle(V(x, y), V(w, th), col)
        d.fill_rectangle(V(x, y), V(w, th // 2), bl.shade(col, 125))
        d.fill_rectangle(V(x, y + th - 1), V(w, 1), bl.shade(col, 55))
        cols = (w - 24) // self.cw
        self.t(V(x + 8, y + 5), p["t"][:cols], FG)
        for k in range(p["o"], p["o"] + rows):
            yy = y + th + 6 + (k - p["o"]) * lh
            if k == p["s"]:
                self.sel_bar(x + 5, yy, w - 14, lh - 1, col)
            self.t(V(x + 14, yy + 3), p["i"][k][0][:cols - 1], FG)
        if n > rows:
            span = rows * lh
            bh = max(8, span * rows // n)
            by = y + th + 6 + (span - bh) * p["o"] // max(1, n - rows)
            d.fill_rectangle(V(x + w - 6, y + th + 6), V(2, span), bl.BAR)
            d.fill_rectangle(V(x + w - 6, by), V(2, bh), col)

    def pick(self, text, options, now, cb):
        """Choose one of `options` (stored keywords); `now` is the current one."""
        options = list(options)
        if now not in options:
            options.append(now)  # a data file may use a word of its own
        self.popup(text, [(title(o) or "None", lambda o=o: cb(o)) for o in options],
                   options.index(now))

    def ask_text(self, label, now, cb, size):
        if now.endswith(CLIPPED):
            self.flash("Long text: edit it on the Mac")
            return
        # a longer text from the Mac must fit, or the prompt could cut it
        self.ask(label, now, cb, max(size, len(now)))

    # ================================================================ BLADES
    # Left/Right flips between blades, Up/Down picks inside the open blade, Enter opens,
    # Space shows options, Back goes up one level. Opening a project swaps in its own
    # blades. Each blade: (id, title, color number in the theme).
    HOME_BLADES = (("builds", "Builds", 0), ("parts", "Parts", 1), ("projects", "Projects", 2),
                   ("low", "Low stock", 3), ("setup", "Settings", 4))
    PROJECT_BLADES = (("list", "Parts list", 0), ("buy", "Shopping", 1), ("info", "Project", 2))
    INFO = ("name", "type", "status", "notes", "desc", "delete")
    SETUP = ("anim", "theme", "sample", "about")
    ANIMS = ("smooth", "quick", "off")
    DUR = {"smooth": 360, "quick": 270}  # ms for a blade flip; a key press cuts it short
    EMPTY = {"builds": "Open projects show here once they have a parts list.",
             "parts": "No parts yet. N adds one, or Settings can add a sample workshop.",
             "projects": "Press Enter to start a project.",
             "low": "Nothing is running low.",
             "list": "Press Enter to add the first part this build needs.",
             "buy": "Nothing to buy: every part is in stock."}

    def blade_set(self):
        return self.PROJECT_BLADES if self.bset == "project" else self.HOME_BLADES

    def blade(self):
        """The open blade as (id, title, color)."""
        bs = self.blade_set()
        self.bi = max(0, min(self.bi, len(bs) - 1))
        b = bs[self.bi]
        return b[0], b[1], self.pal(b[2])

    def bkey(self):
        return self.bset + ":" + self.blade_set()[self.bi][0]

    def bsel_get(self):
        return self.bsel.get(self.bkey(), 0)

    def bsel_set(self, v):
        self.bsel[self.bkey()] = v
        self.dirty = True

    def items(self, bid):
        """Rows of the open blade, cached until something changes."""
        k = self.bkey()
        v = self.icache.get(k)
        if v is None:
            v = self.icache[k] = self.blade_items(bid)
            self.miss = True
        return v

    def blade_items(self, bid):
        """Rows of a blade. self.recs gets the record behind each row."""
        s = self.store
        out, recs = [], []
        if bid == "builds":
            st = self.stock()
            got = []
            for j in s.projects:
                n = st.missing(j, s.rows_of(j[sk.J_ID]))
                if n is not None:
                    got.append((0 if n == 0 else 1 if n < 4 else 2, len(got), n, j))
            got.sort(key=lambda g: g[:2])
            for _, _, n, j in got:
                out.append(j[sk.J_NAME] + ("\tready" if n == 0 else "\t!needs %d" % n))
                recs.append(j)
        elif bid == "parts":
            out, recs = ["+ New part", "Find a part"], [None, None]
            if s.parts:
                out.append("All parts\t%d" % len(s.parts))
                recs.append("")
            count = {}
            for p in s.parts:
                count[p[sk.P_CAT]] = count.get(p[sk.P_CAT], 0) + 1
            for c in list(sk.CATS) + sorted(c for c in count if c not in sk.CATS):
                if c in count:
                    out.append("%s\t%d" % (title(c) or "No category", count[c]))
                    recs.append(c)
        elif bid == "projects":
            out, recs = ["+ New project"], [None]
            for j in s.projects:
                out.append(j[sk.J_NAME] + "\t" + j[sk.J_STATUS].replace("parts_", ""))
                recs.append(j)
        elif bid == "low":
            for p in self.sorted_parts(sk.is_low):
                out.append("%s %s\t!%d of %d" % (p[sk.P_VAL], title(p[sk.P_CAT]),
                                                 p[sk.P_QTY], p[sk.P_MIN]))
                recs.append(p)
        elif bid == "list":
            out, recs = ["+ Add a part"], [None]
            rows = s.rows_of(self.proj[sk.J_ID])
            have = self.stock().availability(rows)
            for r in rows:
                h = have.get(r[sk.R_ID], (0, False))
                name = ("%-4s %s" % (r[sk.R_REF], r[sk.R_VAL])) if r[sk.R_REF] else r[sk.R_VAL]
                note = "x%d %s" % (r[sk.R_QTY], "ok" if h[1] else "have %d" % h[0])
                if r[sk.R_OPT]:
                    note = "opt " + note
                elif not h[1]:
                    note = "!" + note
                out.append(name + "\t" + note)
                recs.append(r)
        elif bid == "buy":
            for n in self.stock().shopping(s.rows_of(self.proj[sk.J_ID])):
                out.append("%d x %s\t%s" % (n.short, n.val, title(n.cat)))
                recs.append(n)
        elif bid == "info":
            j = self.proj
            out = ["Name: " + j[sk.J_NAME], "Type: " + (title(j[sk.J_TYPE]) or "None"),
                   "Status: " + title(j[sk.J_STATUS]), "Notes: " + (j[sk.J_NOTES] or "-"),
                   "About: " + (j[sk.J_DESC] or "-"), "Delete project"]
        elif bid == "setup":
            an = self.cfg["anim"]
            out = ["Animation: " + title(an),
                   "Theme: " + bl.THEMES[self.cfg["theme"] % len(bl.THEMES)][0],
                   "Add a sample workshop", "About Pedal Workshop"]
        self.recs[bid] = recs
        return out

    def sorted_parts(self, test):
        """Parts that pass `test`, by category, then small values first."""
        key = self.stock().key
        got = []
        for p in self.store.parts:
            if test(p):
                k = key[p[sk.P_ID]]
                at = sk.CATS.index(k[0]) if k[0] in sk.CATS else len(sk.CATS)
                got.append((at, k[0], sk.size_of(k), k[1], p[sk.P_ID], p))
        got.sort(key=lambda g: g[:5])
        return [g[5] for g in got]

    def context(self, bid):
        """The small line under a blade's title."""
        s = self.store
        if self.proj:
            return self.proj[sk.J_NAME]
        if bid == "builds":
            rows = self.items(bid)
            r = sum(1 for x in rows if x.endswith("\tready"))
            return "%d ready to build, %d waiting for parts" % (r, len(rows) - r)
        if bid == "parts":
            return "%s, %s" % (plural(len(s.parts), "kind"), plural(
                sum(sk.countable(p[sk.P_QTY]) for p in s.parts), "piece"))
        if bid == "low":
            return "have / low-stock level"
        return "Pedal Workshop"

    def blade_hint(self, bid):
        if self.bset == "project":
            return "L/R blade  Enter open  Space options  Back close"
        if bid == "setup":
            return "L/R blade  Up/Dn  Enter change  Back exit"
        if bid == "parts":
            return "L/R blade  Enter open  N new  F find  Back exit"
        return "L/R blade  Up/Dn  Enter open  Back exit"

    def start_anim(self, kind, old=0):
        """Begin a slide, unless animation is off or this device draws too slowly
        to fit even one in-between frame."""
        dur = self.DUR.get(self.cfg.get("anim"), 0)
        self.anim = (kind, old, self.now(), dur) if dur and self.ft * 2 < dur else None

    def spine(self, x, w, label, c, bot):
        """A closed blade: dimmed color, lit left edge, shadowed right edge, name down the side."""
        d = self.d
        d.fill_rectangle(V(x, 0), V(w, bot), bl.shade(c, 75))
        d.fill_rectangle(V(x, 0), V(1, bot), bl.shade(c, 125))
        d.fill_rectangle(V(x + w - 2, 0), V(2, bot), bl.shade(c, 40))
        y = 8
        for ch in label.upper():
            if y + self.ch > bot:
                break
            self.t(V(x + (w - self.cw) // 2, y), ch, FG)
            y += self.ch + 1

    def draw_blades(self):
        d = self.d
        t0 = self.now()
        self.miss = False
        bs = self.blade_set()
        bid, name, col = self.blade()
        bot = self.H - self.hint_h
        n = len(bs)
        final = bl.layout(n, self.bi, self.W)
        rects, ox = final, 0
        if self.anim:
            kind, old, start, dur = self.anim
            # aim for where the slide will be when this frame reaches the screen
            p = bl.ease(self.since(start) + self.ft, dur)
            if p >= 940:
                self.anim = None
            elif kind == "flip":
                rects = bl.slide(n, old, self.bi, self.W, p, 1000)
            else:  # intro: the whole row slides in from the right
                ox = self.W * (1000 - p) // 1000
        d.erase()
        ax, aw = 0, 0
        for i, x, w in rects:
            x += ox
            if x >= self.W:
                continue
            w = min(w, self.W - x)
            c = self.pal(bs[i][2])
            if i == self.bi:
                ax, aw = x, w
            elif w <= bl.SPINE + 2:
                self.spine(x, w, bs[i][1], c, bot)
            else:  # the blade that is closing, caught mid-slide: it keeps its name
                self.header(x, w, bs[i][1], c)
                d.fill_rectangle(V(x + w - 1, 0), V(1, bot), bl.EDGE)
        self.hintbar(self.blade_hint(bid))
        if aw <= 0:
            self.end()
            return
        # The open blade shows its content on every frame, cut to the width it has
        # right now, so nothing waits for the slide to finish.
        items = self.items(bid)
        self.header(ax, aw, name, col)
        d.fill_rectangle(V(ax + aw - 1, 0), V(1, bot), bl.EDGE)
        hcw = self.W // self.hcols
        clip = max(0, (aw - 24) // self.cw)          # body characters that fit right now
        cols = (final[self.bi][2] - 24) // self.cw   # ...and once the blade is fully open
        ctx = self.context(bid)
        self.t(V(ax + 12, self.top_h + 5), ctx[: max(0, (aw - 20) // hcw)], bl.MUTED, F_HINT)
        top = self.top_h + self.hint_h + 8
        k = self.bkey()
        self.sel = min(self.bsel.get(k, 0), max(0, len(items) - 1))
        self.scroll = self.bscroll.get(k, 0)
        self.list_view(items, top=top, big=False, x=ax, w=aw, hi=col)
        self.bscroll[k] = self.scroll
        if bid in self.EMPTY and not any(self.recs[bid]):
            y = top + (len(items) + 1) * (self.lh + 4)
            for part in bl.wrap(self.EMPTY[bid], cols):
                self.t(V(ax + 12, y), part[:clip], bl.MUTED)
                y += self.lh
        self.toast(ax, aw)
        self.end()
        if not self.miss:
            self.ft = (self.ft * 3 + self.since(t0)) // 4

    def key_blades(self, b):
        bs = self.blade_set()
        bid = self.blade()[0]
        items = self.items(bid)
        n = len(items)
        sel = min(self.bsel_get(), max(0, n - 1))
        self.msg = ""
        if b in (BUTTON_LEFT, BUTTON_RIGHT):
            nb = bl.move(self.bi, 1 if b == BUTTON_RIGHT else -1, len(bs))
            if nb != self.bi:
                old, self.bi = self.bi, nb
                self.start_anim("flip", old)
        elif b == BUTTON_UP and n:
            self.bsel_set((sel - 1) % n)
        elif b == BUTTON_DOWN and n:
            self.bsel_set((sel + 1) % n)
        elif b in SELECT and n:
            self.blade_enter(bid, sel)
        elif b in (BUTTON_SPACE, BUTTON_O) and n:
            self.blade_opts(bid, sel)
        elif b == BUTTON_N and n and items[0][:1] == "+":
            self.blade_enter(bid, 0)
        elif b == BUTTON_F and bid == "parts":
            self.ask("Find a part", "", self.find, 30)
        elif b == BUTTON_BACK:
            if self.bset == "project":
                self.close_project()
            elif self.flush() or self.store.error:
                self.vm.back()
            else:  # the card is gone: do not throw the changes away without asking
                self.popup("Not saved. Leave anyway?", [("No", None), ("Yes", self.vm.back)])
        self.dirty = True

    def blade_enter(self, bid, i):
        if self.store.error and (bid != "setup" or i == 2):
            self.flash("Can't read the card: see About")
            return
        rec = self.recs[bid][i] if self.recs[bid] else None
        if bid in ("builds", "projects"):
            if rec:
                self.open_project(rec)
            else:
                self.ask("Project name", "", self.made_project, 40)
        elif bid == "parts":
            if i == 0:
                self.new_part()
            elif i == 1:
                self.ask("Find a part", "", self.find, 30)
            else:
                self.show_list(title(rec) or "All parts", lambda p: not rec or p[sk.P_CAT] == rec)
        elif bid == "low":
            self.open_form("part", rec)
        elif bid == "list":
            if rec:
                self.open_form("row", rec)
            else:
                self.pick("What kind of part?", sk.CATS, "resistor", self.new_row)
        elif bid == "buy":
            self.popup("%d x %s" % (rec.short, rec.val), [
                ("Bought: add %d to stock" % rec.short, lambda: self.bought(rec)),
                ("Not yet", None)])
        elif bid == "info":
            self.info_enter(self.INFO[i])
        elif bid == "setup":
            self.setup_enter(self.SETUP[i])

    def blade_opts(self, bid, i):
        rec = self.recs[bid][i] if self.recs[bid] else None
        if bid == "list" and rec:
            s = self.store
            self.popup(rec[sk.R_VAL], [
                ("Edit", lambda: self.open_form("row", rec)),
                ("Required" if rec[sk.R_OPT] else "Optional", lambda: (
                    s.set_row(rec, sk.R_OPT, 0 if rec[sk.R_OPT] else 1), self.changed())),
                ("Delete", lambda: (s.delete_row(rec), self.changed()))])
        elif bid in ("builds", "projects", "parts", "low", "buy"):
            self.blade_enter(bid, i)
        else:
            self.flash("No options for this item")

    # ---- parts
    def new_part(self):
        def got(cat):
            self.ask(title(cat) + " value", "", lambda t: made(cat, t), 40)

        def made(cat, t):
            if t.strip():
                self.open_form("part", self.store.add_part(cat, t.strip()))
                self.changed()
        self.pick("What kind of part?", sk.CATS, "resistor", got)

    def find(self, t):
        """By text, or by value however it is written: 4k7 finds 4.7k."""
        t = t.strip().lower()
        if not t:
            return
        keys = [k for k in (sk.part_key(c, t) for c in
                            ("resistor", "potentiometer", "capacitor", "inductor")) if k[2]]
        key = self.stock().key

        def test(p):
            k = key.get(p[sk.P_ID])
            if any(sk.satisfies(k, want) for want in keys):
                return True
            return any(t in p[i].lower() for i in
                       (sk.P_VAL, sk.P_CAT, sk.P_LOC, sk.P_DESC, sk.P_MPN))
        ids = [p[sk.P_ID] for p in self.sorted_parts(test)]
        if ids:
            self.show_list("Found: " + t, lambda p: p[sk.P_ID] in ids)
        else:
            self.flash("No part matches " + t[:16])

    def show_list(self, text, test):
        self.lst = (text, self.sorted_parts(test))
        self.go("list")

    def open_form(self, kind, rec):
        self.form = (kind, rec)
        self.go("form")

    # ---- projects
    def made_project(self, t):
        if t.strip():
            j = self.store.add_project(t.strip())
            self.changed()
            self.open_project(j)

    def open_project(self, j):
        self.home = self.bi
        self.proj = j
        for k in ("list", "buy", "info"):
            self.bsel.pop("project:" + k, None)
            self.bscroll.pop("project:" + k, None)
        self.bset, self.bi = "project", 0
        self.icache = {}
        self.start_anim("intro")

    def close_project(self):
        self.proj = None
        self.bset, self.bi = "home", self.home
        self.icache = {}
        self.start_anim("intro")

    def new_row(self, cat):
        def made(t):
            if t.strip():
                r = self.store.add_row(self.proj[sk.J_ID], cat, t.strip())
                self.changed()
                self.bsel_set(len(self.store.rows_of(self.proj[sk.J_ID])))
                self.open_form("row", r)
        self.ask(title(cat) + " value", "", made, 40)

    def bought(self, need):
        s = self.store
        ids = self.stock().part_ids(need.source)
        if ids:
            s.adjust(self.stock().by_id[ids[0]], need.short)
        else:
            s.add_part(need.cat, need.val, need.short)
        self.changed()
        self.flash("Added %d x %s" % (need.short, need.val))

    def set_proj(self, i, v):
        if self.proj[i] != v:
            self.proj[i] = v
            self.store.dirty = True
        self.changed()

    def info_enter(self, f):
        j = self.proj
        if f == "name":
            self.ask_text("Project name", j[sk.J_NAME],
                          lambda t: self.set_proj(sk.J_NAME, t.strip() or j[sk.J_NAME]), 40)
        elif f == "type":
            self.pick("Effect type", sk.TYPES, j[sk.J_TYPE], lambda v: self.set_proj(sk.J_TYPE, v))
        elif f == "status":
            self.pick("Status", sk.STATUSES, j[sk.J_STATUS],
                      lambda v: self.set_proj(sk.J_STATUS, v))
        elif f == "notes" and not j[sk.J_NOTES].endswith(CLIPPED):
            self.ask_text("Notes", j[sk.J_NOTES],
                          lambda t: self.set_proj(sk.J_NOTES, t.strip()), 200)
        elif f == "delete":
            def gone():
                self.store.delete_project(j)
                self.close_project()
                self.changed()
            self.ask_confirm("Delete project and its list?", gone)
        else:
            self.page(title(f), j[sk.J_NOTES if f == "notes" else sk.J_DESC] or "Nothing here yet.")

    def page(self, text, body):
        self.popup(text, [(ln, None) for ln in bl.wrap(plain(body), (self.W - 44) // self.cw - 5)])

    # ---- settings
    def setup_enter(self, key):
        c = self.cfg
        if key == "about":
            import gc
            gc.collect()
            s = self.store
            rows = ["Pedal Workshop " + VERSION,
                    "%s, %s" % (plural(len(s.parts), "part"), plural(len(s.projects), "project")),
                    "Files: " + s.root, "Free memory: %d KB" % (gc.mem_free() // 1024),
                    "Screen redraw: %d ms" % self.ft]
            if s.error:
                rows += ["a.txt and b.txt can't be read.", "They were left as they are,",
                         "and nothing is saved."]
            self.popup("About", [(r, None) for r in rows])
            return
        if key == "sample":
            self.add_sample()
            return
        if key == "anim":
            i = self.ANIMS.index(c["anim"]) if c["anim"] in self.ANIMS else 0
            c["anim"] = self.ANIMS[(i + 1) % len(self.ANIMS)]
        else:
            c["theme"] = (c["theme"] + 1) % len(bl.THEMES)
        self.icache = {}
        self.store.save_settings(c)

    def add_sample(self):
        s = self.store
        if s.parts or s.projects:
            self.flash("Only for an empty workshop")
            return
        ok = s.load_sample(s._lines("/picoware/apps/pworks/sample.txt"))
        self.changed()
        self.flash("Sample workshop added" if ok else "Sample file is not on the card")
