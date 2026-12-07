#!/usr/bin/env python3
"""Build a simulator key script: one key per frame, optional start wait.
DSL on stdin/argv file: tokens separated by whitespace; 'text:Some words' types text;
'name*3' repeats a key; 'wait:200' waits that many frames; everything else is a
key name (enter, down, n, 1 ...). The simulator has no name for Space: use O or Enter.
'SAVE' ends a text prompt the way the PicoCalc does it: Enter (its on-screen keyboard
is hidden because it has real keys)."""
import sys
SAVE = ["enter"]


def build(src, start_wait=60):
    out = ["wait %d" % start_wait]
    for tok in src.split("\n"):
        tok = tok.strip()
        if not tok or tok.startswith("#"):
            continue
        for part in tok.split("  "):
            part = part.strip()
            if part.startswith("wait:"):  # 'wait:200' lets time pass (playback, animation)
                out.append("wait " + part[5:])
                continue
            if part == "SAVE":
                keys = SAVE
            elif part.startswith("text:"):
                keys = list(part[5:])  # no spaces: the sim has no key name for space
            elif "*" in part:
                k, n = part.rsplit("*", 1)
                keys = [k] * int(n)
            else:
                keys = part.split()
            for k in keys:
                out.append("keys " + k)
                out.append("wait 4")  # the text screen drops keys faster than ~1 per 5 frames
    return "\n".join(out) + "\n"


if __name__ == "__main__":
    sys.stdout.write(build(open(sys.argv[1]).read()))
