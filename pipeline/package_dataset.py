#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Export the extraction JSON files as one zip. Source images are never included.

The JSON is still derived from third-party schematics, so treat the zip as
local data, not as something free to redistribute.

Usage: python3 package_dataset.py -o dataset.zip
"""
import argparse
import json
import os
import sys
import tempfile
import zipfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
MANIFEST = HERE / "manifest.json"
EXTRACTIONS = HERE / "extractions"


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("-o", "--output", required=True, type=Path, help="zip file to write")
    args = ap.parse_args()
    if not MANIFEST.exists():
        sys.exit(f"error: {MANIFEST} not found; run manifest.py build first")

    entries = json.loads(MANIFEST.read_text(encoding="utf-8"))["entries"]
    # A set, because two schematics can share one slug (and so one JSON file).
    slugs = sorted({v["slug"] for path, v in entries.items()
                    if "OOP Japanese Electronics Book" not in path})
    files = [f for f in (EXTRACTIONS / f"{s}.json" for s in slugs) if f.exists()]
    if not files:
        sys.exit("error: no extractions to package")

    fd, tmp = tempfile.mkstemp(dir=args.output.resolve().parent, suffix=".tmp")
    try:
        with os.fdopen(fd, "wb") as fh, zipfile.ZipFile(fh, "w", zipfile.ZIP_DEFLATED) as zf:
            for f in files:
                doc = json.loads(f.read_text(encoding="utf-8"))
                # Keep only the file name: the full path would reveal the home folder.
                doc["source_image"] = Path(str(doc.get("source_image") or "")).name
                zf.writestr(f"dataset/json/{f.name}", json.dumps(doc, indent=1))
        os.replace(tmp, args.output)
    except BaseException:
        os.unlink(tmp)
        raise
    print(f"Packaged {len(files)} extractions into {args.output}")


if __name__ == "__main__":
    main()
