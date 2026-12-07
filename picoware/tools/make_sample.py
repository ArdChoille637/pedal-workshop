#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Build apps/pworks/sample.txt from the repo's generic seeds/ (run after changing them)."""
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "apps"))
from pworks.store import lines_of  # noqa: E402


def build():
    seeds = os.path.join(HERE, "..", "..", "seeds")
    with open(os.path.join(seeds, "common_components.json"), encoding="utf-8") as f:
        comps = json.load(f)
    with open(os.path.join(seeds, "sample_project.json"), encoding="utf-8") as f:
        j = json.load(f)
    parts = [[n, c["category"], c["value"], 5, 5, "", c.get("description") or "", ""]
             for n, c in enumerate(comps, 1)]
    rows = [[n, 1, None, r.get("reference") or "", r["category"], r["value"], r.get("quantity", 1),
             r.get("is_optional", 0), r.get("notes") or ""] for n, r in enumerate(j["bom"], 1)]
    project = [1, j["name"], j["effect_type"], j["status"], "", j["description"]]
    return b"".join(ln + b"\n" for ln in lines_of(0, 0, 0, parts, [project], rows))


if __name__ == "__main__":
    with open(os.path.join(HERE, "..", "apps", "pworks", "sample.txt"), "wb") as f:
        f.write(build())
