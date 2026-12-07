# SPDX-License-Identifier: MIT
#!/usr/bin/env python3
"""
chunk_driver.py — process a chunk of pending schematics into KiCad projects.

The token-heavy step is vision extraction (image -> parts+nets JSON). This can
run on different engines so work can be HANDED OFF when one hits its limits:

  --engine gemini   Local Gemini CLI (`gemini -p "@img ..."`) — uses GEMINI's
                    quota, not Claude's. Needs `gemini` CLI + live auth.
  --engine handoff  For the Gemini DESKTOP app: rasterize the next N pending
                    into handoff/images/ and write ONE paste-ready prompt
                    (handoff/PASTE_INTO_GEMINI.md). Drag the images into Gemini,
                    paste the prompt, save its reply to handoff/gemini_reply.txt.
  --engine ingest   Parse handoff/gemini_reply.txt (a JSON array or several
                    objects), match each to a pending schematic, build KiCad.
  --engine manual   One prompt+image bundle per schematic (per-item relay).
  --engine collect  (Re)generate KiCad from JSON already in extractions/.

Downstream is engine-independent: JSON -> netlist_to_kicad.py -> kicad-cli-clean
project -> manifest marked 'review'.

An existing extractions/<slug>.json is never replaced unless --force is given;
the old file is then kept in extractions_backup/.

Usage:
  python3 chunk_driver.py --engine gemini --count 6
  python3 chunk_driver.py --engine manual --count 6
  python3 chunk_driver.py --engine collect
"""
import argparse, json, re, shutil, subprocess, sys, tempfile
from datetime import datetime
from pathlib import Path, PurePath

HERE = Path(__file__).resolve().parent
EXTRACT_DIR = HERE / "extractions"
BACKUP_DIR = HERE / "extractions_backup"
HANDOFF_DIR = HERE / "handoff"
REPLY = HANDOFF_DIR / "gemini_reply.txt"
PROMPT = (HERE / "extraction_prompt.txt").read_text()
OUT_ROOT = Path.home() / "Documents/schematics/kicad-projects"
REQUIRED_KEYS = {"name", "parts", "nets"}


def sh(cmd, **kw):
    return subprocess.run(cmd, capture_output=True, text=True, **kw)


def timestamp() -> str:
    # Microseconds, so two backups made in the same second keep separate names.
    return datetime.now().strftime("%Y%m%d-%H%M%S-%f")


def load_entries() -> dict:
    return json.loads((HERE / "manifest.json").read_text(encoding="utf-8"))["entries"]


def mark_review(path: str) -> None:
    """Mark by path, because two schematics can share a slug."""
    r = sh([sys.executable, str(HERE / "manifest.py"), "mark", path, "review"])
    if r.returncode != 0:
        sys.exit(r.stderr.strip() or "error: manifest.py mark failed")


def rasterize(path: Path, outdir: Path) -> Path:
    """Return an image the vision model can read: the file itself for PNG/JPEG,
    otherwise a PNG in `outdir` (page 1 of a PDF). Raises RuntimeError on failure."""
    if not path.is_file():
        raise RuntimeError(f"image not found (is the drive plugged in?): {path}")
    ext = path.suffix.lower()
    if ext in (".png", ".jpg", ".jpeg"):
        return path
    out = outdir / "converted.png"
    out.unlink(missing_ok=True)
    tool = "pdftoppm" if ext == ".pdf" else "sips"
    if ext == ".pdf":
        # -singlefile: otherwise the page number in the name depends on the page count.
        cmd = ["pdftoppm", "-png", "-r", "200", "-f", "1", "-singlefile", str(path), str(out.with_suffix(""))]
    else:
        cmd = ["sips", "-s", "format", "png", str(path), "--out", str(out)]
    try:
        sh(cmd)
    except FileNotFoundError:
        raise RuntimeError(f"{tool} is not installed") from None
    if not out.exists():
        raise RuntimeError(f"{tool} could not convert {path.name}")
    return out


def parse_json(text: str) -> dict | None:
    """Pull one JSON object out of model output (strip fences/prose)."""
    text = re.sub(r"^```(?:json)?|```$", "", text.strip(), flags=re.MULTILINE)
    a, b = text.find("{"), text.rfind("}")
    if a < 0 or b < 0:
        return None
    try:
        d = json.loads(text[a:b + 1])
    except json.JSONDecodeError:
        return None
    return d if REQUIRED_KEYS <= set(d) else None


def parse_many(text: str) -> list[dict]:
    """Extract every extraction object from a batch reply (a JSON array, or
    several objects concatenated / fenced). Brace-matched, string-aware."""
    text = re.sub(r"```(?:json)?", "", text)
    try:                                   # whole thing is a JSON array?
        arr = json.loads(text[text.find("["):text.rfind("]") + 1])
        if isinstance(arr, list):
            good = [o for o in arr if isinstance(o, dict) and REQUIRED_KEYS <= set(o)]
            if good:
                return good
    except (json.JSONDecodeError, ValueError):
        pass
    out, depth, start, instr, esc = [], 0, None, False, False
    for i, ch in enumerate(text):          # scan for top-level {...} blocks
        if esc:
            esc = False; continue
        if ch == "\\" and instr:
            esc = True; continue
        if ch == '"':
            instr = not instr; continue
        if instr:
            continue
        if ch == "{":
            if depth == 0:
                start = i
            depth += 1
        elif ch == "}" and depth:
            depth -= 1
            if depth == 0 and start is not None:
                try:
                    o = json.loads(text[start:i + 1])
                    if isinstance(o, dict) and REQUIRED_KEYS <= set(o):
                        out.append(o)
                except json.JSONDecodeError:
                    pass
                start = None
    return out


def match_entry(obj: dict, entries: dict):
    """Tie a returned object back to a pending manifest entry: by the handoff
    image name (<slug>.png), then the original file name, then the circuit name."""
    src = PurePath(str(obj.get("source_image", ""))).name.lower()
    want = slug(str(obj.get("name", "")))
    pending = [(path, v) for path, v in entries.items() if v["state"] == "pending"]
    for matches in (lambda path, v: f"{v['slug']}.png" == src,
                    lambda path, v: PurePath(path).name.lower() == src,
                    lambda path, v: v["slug"] == want):
        for path, v in pending:
            if matches(path, v):
                return path, v
    return None, None


def extract_gemini(img: Path, source: str, effect: str) -> tuple[dict | None, str]:
    prompt = PROMPT.replace("<SOURCE_IMAGE>", source).replace("<EFFECT_TYPE>", effect)
    # Gemini ends an @path at the first space and refuses files outside its
    # working folder, so run it inside a folder that holds a plainly named copy.
    with tempfile.TemporaryDirectory(prefix="pw_gemini_") as work:
        name = f"schematic{img.suffix.lower()}"
        shutil.copyfile(img, Path(work) / name)
        try:
            r = sh(["gemini", "-o", "text", "--approval-mode", "plan",
                    "-p", f"@{name} {prompt}"], timeout=360, cwd=work)
        except subprocess.TimeoutExpired:
            return None, "timeout"
    if r.returncode == 130 or "Authentication cancelled" in r.stderr:
        return None, "AUTH_EXPIRED"
    d = parse_json(r.stdout)
    return (d, "ok" if d else "parse_fail:" + (r.stdout or r.stderr)[:80].replace("\n", " "))


def pending_chunk(n: int, force: bool):
    """Next N pending, classic pedals first (matches manifest.pending_sorted).
    Entries that already have an extraction are left out unless `force`."""
    entries = load_entries()
    pend = sorted((v.get("prio", 99), v["name"].lower(), path)
                  for path, v in entries.items() if v["state"] == "pending")
    todo = [(path, entries[path]) for _, _, path in pend
            if force or not extraction_file(entries[path]).exists()]
    if len(todo) < len(pend):
        print(f"{len(pend) - len(todo)} pending already have an extraction: "
              "run --engine collect, or --force to extract them again")
    return todo[:n]


def extraction_file(v: dict) -> Path:
    return EXTRACT_DIR / f"{v['slug']}.json"


def save_extraction(doc: dict, v: dict) -> Path:
    """Write extractions/<slug>.json, keeping a copy of any file it replaces."""
    jf = extraction_file(v)
    if jf.exists():
        BACKUP_DIR.mkdir(exist_ok=True)
        shutil.copy2(jf, BACKUP_DIR / f"{jf.stem}.{timestamp()}.json")
    jf.write_text(json.dumps(doc, indent=1), encoding="utf-8")
    return jf


def build_project(path: str, v: dict) -> bool:
    """Extraction JSON -> KiCad project -> state 'review'. On failure the entry
    stays pending and its JSON stays on disk."""
    # --force is safe here: netlist_to_kicad.py keeps the old project as a backup.
    r = sh([sys.executable, str(HERE / "netlist_to_kicad.py"),
            str(extraction_file(v)), "-o", str(OUT_ROOT), "--force"])
    if r.returncode != 0:
        reason = (r.stderr.strip().splitlines() or ["unknown error"])[-1]
        print(f"  FAIL {v['slug']}: KiCad step: {reason}\n"
              f"       fix extractions/{v['slug']}.json, then run --engine collect")
        return False
    mark_review(path)
    v["state"] = "review"
    print(f"  {r.stdout.strip()}")
    return True


def set_reply_aside() -> Path:
    kept = REPLY.with_name(f"gemini_reply.{timestamp()}.txt")
    REPLY.rename(kept)
    return kept


def slug(name: str) -> str:
    return re.sub(r"[^A-Za-z0-9]+", "-", name).strip("-").lower() or "circuit"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--engine",
                    choices=["gemini", "handoff", "ingest", "manual", "collect"],
                    default="handoff")
    ap.add_argument("--count", type=int, default=8)
    ap.add_argument("--force", action="store_true",
                    help="extract again even if a JSON exists (the old one is backed up); "
                         "with handoff, also set aside a reply that was not ingested")
    args = ap.parse_args()
    EXTRACT_DIR.mkdir(exist_ok=True)

    if args.engine == "ingest":
        if not REPLY.exists():
            print(f"paste Gemini's reply into {REPLY} first."); return
        entries = load_entries()
        objs = parse_many(REPLY.read_text(encoding="utf-8"))
        print(f"parsed {len(objs)} objects from the reply\n")
        ok = saved = skipped = unmatched = 0
        for obj in objs:
            path, v = match_entry(obj, entries)
            if not v:
                print(f"  ?? no pending match for '{obj.get('name','?')}'"); unmatched += 1; continue
            if extraction_file(v).exists() and not args.force:
                print(f"  SKIP {v['slug']}: extraction exists (--force replaces it)"); skipped += 1; continue
            obj["source_image"] = path
            obj.setdefault("effect_type", v["effect_type"])
            save_extraction(obj, v); saved += 1
            ok += build_project(path, v)
        print(f"\ningested {ok} ({saved - ok} failed, {skipped} skipped, {unmatched} unmatched). "
              "`manifest.py status` for totals.")
        if saved and not skipped:
            print(f"reply kept as {set_reply_aside()}")
        return

    if args.engine == "collect":
        # Regenerate from any JSON already present for pending entries.
        todo = [(path, v) for path, v in load_entries().items()
                if v["state"] == "pending" and extraction_file(v).exists()]
        done = sum(build_project(path, v) for path, v in todo)
        print(f"\ncollect: generated {done} from existing JSON, {len(todo) - done} failed"); return

    if args.engine == "handoff" and REPLY.exists() and REPLY.read_text(encoding="utf-8").strip():
        if not args.force:
            sys.exit(f"error: {REPLY} holds a reply that was not ingested.\n"
                     "Run --engine ingest first, or pass --force to set it aside.")
        print(f"reply kept as {set_reply_aside()}")
    if args.engine == "gemini" and not shutil.which("gemini"):
        sys.exit("error: gemini CLI not found")

    chunk = pending_chunk(args.count, args.force)
    if not chunk:
        print("nothing left to extract."); return
    print(f"chunk: {len(chunk)} schematics via {args.engine}\n")

    if args.engine == "handoff":
        imgdir = HANDOFF_DIR / "images"
        imgdir.mkdir(parents=True, exist_ok=True)
        names = []
        # Collect the new images first: the old batch is cleared only when there is a new one.
        with tempfile.TemporaryDirectory(dir=HANDOFF_DIR) as work:
            staged = Path(work) / "images"
            staged.mkdir()
            for path, v in chunk:
                try:
                    shutil.copyfile(rasterize(Path(path), Path(work)), staged / f"{v['slug']}.png")
                except (RuntimeError, OSError) as e:
                    print(f"  SKIP {v['slug']}: {e}"); continue
                names.append((v["slug"], v["effect_type"]))
            if not names:
                sys.exit("error: no image could be read; the previous batch is unchanged")
            shutil.rmtree(imgdir)
            staged.rename(imgdir)
        listing = "\n".join(f"  {i+1}. {s}.png  (effect_type: {et})"
                            for i, (s, et) in enumerate(names))
        batch = (
            f"I'm attaching {len(names)} guitar-pedal / audio-effect schematic images:\n{listing}\n\n"
            "For EACH attached image, extract it per these rules, then return a single JSON ARRAY "
            "with one object per image (same order). Set each object's \"source_image\" to the image's "
            "filename (e.g. \"proco-rat.png\") and \"effect_type\" to the one listed above.\n\n"
            "--- EXTRACTION RULES ---\n" + PROMPT +
            "\n--- OUTPUT: a JSON array of the above objects, and nothing else. ---\n"
        )
        (HANDOFF_DIR / "PASTE_INTO_GEMINI.md").write_text(batch)
        REPLY.write_text("")  # ready for the paste-back
        print(f"Prepared {len(names)} images in {imgdir}")
        print("1. Drag ALL images from that folder into the Gemini desktop app")
        print(f"2. Paste the text from {HANDOFF_DIR/'PASTE_INTO_GEMINI.md'}")
        print(f"3. Save Gemini's whole reply into {REPLY}")
        print(f"4. Run:  python3 {Path(__file__).name} --engine ingest")
        sh(["open", str(imgdir)]); sh(["open", str(HANDOFF_DIR / 'PASTE_INTO_GEMINI.md')])
        return

    if args.engine == "manual":
        HANDOFF_DIR.mkdir(exist_ok=True)
        for path, v in chunk:
            bundle = HANDOFF_DIR / v["slug"]
            bundle.mkdir(exist_ok=True)
            try:
                img = rasterize(Path(path), bundle)
            except RuntimeError as e:
                print(f"  SKIP {v['slug']}: {e}"); continue
            prompt = PROMPT.replace("<SOURCE_IMAGE>", path).replace("<EFFECT_TYPE>", v["effect_type"])
            (bundle / "prompt.txt").write_text(prompt)
            (bundle / "image_path.txt").write_text(str(img))
            print(f"  {v['slug']}: attach {img}\n     with handoff/{v['slug']}/prompt.txt")
        print("\nRelay each bundle to Gemini, save its JSON to extractions/<slug>.json,\n"
              "then: python3 chunk_driver.py --engine collect")
        return

    ok = fail = 0
    for path, v in chunk:
        try:
            with tempfile.TemporaryDirectory(prefix="pw_image_") as work:
                d, status = extract_gemini(rasterize(Path(path), Path(work)), path, v["effect_type"])
        except (RuntimeError, OSError) as e:
            d, status = None, str(e)
        if status == "AUTH_EXPIRED":
            print("\n!! Gemini auth expired. Run `gemini` once interactively to re-login\n"
                  "   (or export GEMINI_API_KEY), then re-run this command.")
            break
        if d:
            d.setdefault("source_image", path)
            d.setdefault("effect_type", v["effect_type"])
            save_extraction(d, v)
            if build_project(path, v):
                ok += 1
            else:
                fail += 1
        else:
            print(f"  FAIL {v['slug']}: {status}"); fail += 1
    print(f"\nchunk done: {ok} ok, {fail} failed. `python3 manifest.py status` for totals.")


if __name__ == "__main__":
    main()
