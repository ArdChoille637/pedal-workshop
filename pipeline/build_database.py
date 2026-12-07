#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Build pedal_schematics.db from extractions/*.json.

The new database replaces the old one only after a successful import. A file
that cannot be imported is left out completely and reported.
"""
import json
import os
import sqlite3
import sys
from pathlib import Path

from lint_extractions import split_pin

HERE = Path(__file__).resolve().parent
EXTRACTIONS = HERE / "extractions"
DB_PATH = HERE / "pedal_schematics.db"
SCHEMA = HERE / "schema.sql"


def import_file(conn: sqlite3.Connection, file: Path) -> None:
    data = json.loads(file.read_text(encoding="utf-8"))
    issues = data.get("issues") or []
    notes = "\n".join(map(str, issues)) if isinstance(issues, list) else str(issues)
    schematic_id = conn.execute(
        "INSERT INTO schematics (source_image, name, design_notes) VALUES (?, ?, ?)",
        (data.get("source_image") or file.name, data.get("name", ""), notes)).lastrowid

    for part in data.get("parts") or []:
        conn.execute("INSERT INTO components (schematic_id, name, type, value) VALUES (?, ?, ?, ?)",
                     (schematic_id, part.get("ref", part.get("name", "")),
                      part.get("type", ""), part.get("value", "")))

    for i, net in enumerate(data.get("nets") or [], 1):
        pins = net.get("pins") or []
        # An unnamed net gets its own name so it never joins another unnamed net.
        name = str(net.get("name") or f"unnamed-{i}")
        conn.executemany("INSERT INTO net_pins (schematic_id, net, ref, pin) VALUES (?, ?, ?, ?)",
                         [(schematic_id, name, *split_pin(p)) for p in pins])
        # `connections` is a chain (A-B, B-C); use net_pins to ask what shares a net.
        conn.executemany("INSERT INTO connections (schematic_id, from_pin, to_pin) VALUES (?, ?, ?)",
                         [(schematic_id, a, b) for a, b in zip(pins, pins[1:])])


def build_db() -> None:
    files = sorted(EXTRACTIONS.glob("*.json"))
    if not files:
        sys.exit(f"error: no extractions in {EXTRACTIONS}; keeping the existing database")
    print(f"Found {len(files)} extractions to import.")

    tmp = DB_PATH.with_name(DB_PATH.name + ".tmp")
    tmp.unlink(missing_ok=True)
    # Manual transactions, so Python does not open its own around the savepoints.
    conn = sqlite3.connect(tmp, isolation_level=None)
    failed = 0
    try:
        conn.executescript(SCHEMA.read_text(encoding="utf-8"))
        conn.execute("BEGIN")
        for file in files:
            conn.execute("SAVEPOINT f")
            try:
                import_file(conn, file)
            except Exception as e:
                conn.execute("ROLLBACK TO f")
                failed += 1
                print(f"Error importing {file.name}: {e}", file=sys.stderr)
            conn.execute("RELEASE f")
        conn.execute("COMMIT")
        counts = {t: conn.execute(f"SELECT COUNT(*) FROM {t}").fetchone()[0]
                  for t in ("schematics", "components", "connections")}
    finally:
        conn.close()

    if failed == len(files):
        tmp.unlink()
        sys.exit("error: every file failed; keeping the existing database")
    os.replace(tmp, DB_PATH)
    print("Imported " + ", ".join(f"{n} {t}" for t, n in counts.items()) + f"; {failed} files failed.")


if __name__ == "__main__":
    build_db()
