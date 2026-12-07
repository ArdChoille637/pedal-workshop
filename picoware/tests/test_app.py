# SPDX-License-Identifier: MIT
"""Random key presses over every screen, on stand-ins for Picoware's modules."""
import os
import random
import sys
import types

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path[:0] = [HERE, os.path.join(HERE, "..", "apps")]


def stub(name, **attrs):
    mod = sys.modules.setdefault(name, types.ModuleType(name))
    mod.__dict__.update(attrs)
    return mod


class Vec:
    def __init__(self, x, y):
        self.x, self.y = x, y


KEYS = ["UP", "DOWN", "LEFT", "RIGHT", "BACK", "CENTER", "SPACE", "N", "O", "F", "PLUS", "EQUAL",
        "MINUS", "OK", "ENTER"]
stub("picoware")
stub("picoware.system")
stub("picoware.system.vector", Vector=Vec)
stub("picoware.system.colors", TFT_BLACK=0, TFT_WHITE=65535, TFT_YELLOW=65504)
stub("picoware.system.buttons", **{"BUTTON_" + k: i for i, k in enumerate(KEYS)})
import time  # noqa: E402

CLOCK = [0]
time.ticks_ms = lambda: CLOCK[0]
time.ticks_diff = lambda a, b: a - b
from pworks import stock as sk  # noqa: E402
from pworks.app import App  # noqa: E402
from pworks.store import Store  # noqa: E402
from test_store import Card, make_sample  # noqa: E402
import gc  # noqa: E402

gc.mem_free = lambda: 0


class Draw:
    size = Vec(320, 320)

    def get_font(self, size):
        w, h = {0: (5, 8), 1: (7, 12), 2: (11, 16)}[size]
        return types.SimpleNamespace(width=w, height=h, spacing=1)

    def text(self, pos, text, color, size):
        assert all(" " <= c <= "~" for c in text), text
        w = self.get_font(size).width + 1
        assert not text or pos.x + len(text) * w <= 320 + w, text

    def fill_rectangle(self, pos, size, color):
        pass

    def erase(self):
        pass

    swap = erase


class Keyboard:
    """Answers each prompt with a random text on its second tick."""
    rnd = random.Random(3)

    def reset(self):
        self.title = self.response = ""
        self.is_finished = False

    def run(self, force=False, max_characters=0):
        if not force:
            self.response = self.rnd.choice(["", "10k", "4k7", "7", "x" * max_characters, "TL", "µ"])
            self.is_finished = True
        return True


class VM:
    def __init__(self, card):
        self.draw, self.storage, self.keyboard = Draw(), card, Keyboard()
        self.input_manager = types.SimpleNamespace(reset=lambda: None)
        self.button = -1
        self.left = 0

    def back(self):
        self.left += 1


def test_random_keys():
    weights = [4, 8, 4, 6, 2, 8, 1, 1, 1, 1, 1, 1, 1, 0, 0]
    seen = set()
    for seed in range(40):
        rnd = random.Random(seed)
        card = Card()
        s = Store(card)
        s.load_sample(iter(make_sample.build().split(b"\n")))
        s.add_part("odd one", "Ω thing")
        s.save()
        a = App(VM(card))
        for _ in range(1500):
            a.vm.button = -1 if rnd.random() < .3 else rnd.choices(range(len(KEYS)), weights)[0]
            CLOCK[0] += rnd.choice([5, 60, 900])
            a.tick()
            assert not a.msg.startswith(("Could not", "Screen closed", "NOT SAVED")), a.msg
            seen.add((a.mode, a.bset, a.bi, bool(a.pop)))
        a.flush()
        t = Store(card)
        assert (t.parts, t.projects, t.rows) == (a.store.parts, a.store.projects, a.store.rows)
        pids = {j[0] for j in t.projects}
        cids = {p[0] for p in t.parts} | {None}
        assert all(r[sk.R_PID] in pids and r[sk.R_CID] in cids for r in t.rows)
    assert {m for m, _, _, _ in seen} == {"blades", "list", "form", "ask"}


def test_empty_workshop_every_blade():
    a = App(VM(Card()))
    for k in ["CENTER", "SPACE", "DOWN", "BACK", "RIGHT"] * 8:
        a.vm.button = KEYS.index(k)
        a.tick()
        while a.mode == "ask":
            a.vm.button = KEYS.index("BACK")
            a.tick()


def test_leaving_with_no_card_asks_first():
    card = Card()
    a = App(VM(card))
    a.store.add_part("ic", "x")
    card.fail_after = 0
    a.vm.button = KEYS.index("BACK")
    a.tick()
    assert a.vm.left == 0 and a.pop
