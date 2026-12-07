# SPDX-License-Identifier: MIT
"""Tests for the pipeline scripts. Each one runs on a copy in a temporary folder
with a temporary HOME, so real manifests, extractions and projects are never touched."""

import json
import os
import shutil
import sqlite3
import subprocess
import sys
import zipfile
from pathlib import Path

import pytest

PIPELINE = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(PIPELINE), str(PIPELINE / "tools")]

import analyze_schematics  # noqa: E402
import download_schematics  # noqa: E402
from netlist_to_kicad import esc, generate_cir, generate_sch, sanity_check  # noqa: E402
from rank_pedals import get_priority  # noqa: E402


class Sandbox:
    def __init__(self, root: Path):
        self.dir, self.home, self.bin = root / "pipeline", root / "home", root / "bin"
        for d in (self.dir / "extractions", self.home, self.bin):
            d.mkdir(parents=True)
        for f in [*PIPELINE.glob("*.py"), PIPELINE / "schema.sql", PIPELINE / "extraction_prompt.txt"]:
            shutil.copy(f, self.dir)
        self.stub("open", "exit 0")
        self.projects = self.home / "Documents/schematics/kicad-projects"

    def stub(self, name: str, body: str):
        f = self.bin / name
        f.write_text("#!/bin/sh\n" + body + "\n")
        f.chmod(0o755)

    def run(self, script: str, *args, code: int = 0) -> str:
        env = {**os.environ, "HOME": str(self.home), "PATH": f"{self.bin}:/usr/bin:/bin"}
        r = subprocess.run([sys.executable, str(self.dir / script), *map(str, args)],
                           capture_output=True, text=True, env=env, cwd=self.home)
        assert r.returncode == code, r.stdout + r.stderr
        return r.stdout + r.stderr

    def manifest(self, entries: dict | None = None) -> dict:
        f = self.dir / "manifest.json"
        if entries is not None:
            f.write_text(json.dumps({"entries": entries}))
        return json.loads(f.read_text())["entries"]

    def index(self, *paths: Path):
        f = self.home / "Library/Application Support/PedalWorkshop/schematics.json"
        f.parent.mkdir(parents=True, exist_ok=True)
        f.write_text(json.dumps([{"file_path": str(p), "file_name": p.name, "effect_type": "fuzz",
                                  "file_type": p.suffix[1:]} for p in paths]))

    def extraction(self, slug: str) -> Path:
        return self.dir / "extractions" / f"{slug}.json"


@pytest.fixture
def box(tmp_path):
    return Sandbox(tmp_path)


def entry(slug, state="pending", **kw):
    return {"name": slug, "slug": slug, "effect_type": "fuzz", "file_type": "png", "prio": 1, "state": state, **kw}


def circuit(name="x", **kw):
    return {"name": name, "parts": [{"ref": "R1", "type": "resistor", "value": "1M", "pins": 2},
                                    {"ref": "C1", "type": "capacitor", "value": "100n", "pins": 2}],
            "nets": [{"name": "IN", "pins": ["R1.1", "C1.1"]}, {"name": "GND", "pins": ["R1.2", "C1.2"]}], **kw}


# ── manifest ─────────────────────────────────────────────────────────────────

def test_build_keeps_state_when_the_library_moves(box):
    box.manifest({"/old/Fuzz/Face.gif": entry("face", "done", prio=5)})
    box.index(Path("/new/Fuzz/Face.gif"), Path("/new/Fuzz/Face.jpg"))
    box.run("manifest.py", "build")
    e = box.manifest()
    assert set(e) == {"/new/Fuzz/Face.gif", "/new/Fuzz/Face.jpg"}
    assert (e["/new/Fuzz/Face.gif"]["state"], e["/new/Fuzz/Face.gif"]["prio"]) == ("done", 5)
    assert (e["/new/Fuzz/Face.jpg"]["state"], e["/new/Fuzz/Face.jpg"]["slug"]) == ("pending", "face-2")


def test_mark_rejects_bad_state_unknown_and_shared_slug(box):
    before = box.manifest({"/a/x.gif": entry("x", "done"), "/a/x.png": entry("x")})
    box.run("manifest.py", "mark", "/a/x.png", "dnoe", code=1)
    box.run("manifest.py", "mark", "zz", "done", code=1)
    assert "/a/x.gif" in box.run("manifest.py", "mark", "x", "review", code=1)
    box.run("manifest.py", "mark", "x", code=2)
    assert box.manifest() == before
    box.run("manifest.py", "mark", "/a/x.png", "review")
    assert [v["state"] for v in box.manifest().values()] == ["done", "review"]


def test_rat_is_matched_as_a_word():
    assert get_priority("ProCo Rat 2") == 1
    assert get_priority("Random Number Generator") == 10 and get_priority("Morley Vibrato") == 10
    assert get_priority("Superfuzz") == 5


# ── chunk_driver ─────────────────────────────────────────────────────────────

@pytest.fixture
def images(box, tmp_path):
    lib = tmp_path / "my library"
    lib.mkdir()
    for n in ("a", "b"):
        (lib / f"{n}.png").write_bytes(b"\x89PNG " + n.encode())
    return lib


def test_gemini_gets_the_image_and_a_failure_does_not_stop_the_chunk(box, images):
    box.manifest({str(images / "a.png"): entry("a"), str(images / "b.png"): entry("b"),
                  str(images / "gone.png"): entry("gone")})
    bad = circuit("b", parts=[{"type": "resistor"}])
    (box.home / "a.json").write_text(json.dumps(circuit("a")))
    (box.home / "b.json").write_text(json.dumps(bad))
    box.stub("gemini", 'case "$*" in *@schematic.png*) ;; *) exit 1;; esac\n'
                       'if LC_ALL=C grep -q "PNG a" schematic.png; then cat "$HOME/a.json"; else cat "$HOME/b.json"; fi')
    out = box.run("chunk_driver.py", "--engine", "gemini")
    assert "1 ok, 2 failed" in out
    assert {v["slug"]: v["state"] for v in box.manifest().values()} == {"a": "review", "b": "pending", "gone": "pending"}
    assert (box.projects / "a/a.kicad_sch").exists() and not (box.projects / "b").exists()
    box.extraction("b").write_text(json.dumps(circuit("b")))
    assert "generated 1" in box.run("chunk_driver.py", "--engine", "collect")


def test_missing_gemini_cli_is_reported(box, images):
    box.manifest({str(images / "a.png"): entry("a")})
    assert "gemini CLI not found" in box.run("chunk_driver.py", "--engine", "gemini", code=1)


def test_existing_extraction_needs_force_and_is_backed_up(box, images):
    box.manifest({"/lib/x.gif": entry("x", "done"), str(images / "a.png"): entry("x")})
    box.extraction("x").write_text(json.dumps(circuit("refined")))
    reply = box.dir / "handoff/gemini_reply.txt"
    reply.parent.mkdir()
    reply.write_text(json.dumps([circuit("new", source_image="x.png")]))
    box.run("chunk_driver.py", "--engine", "ingest")
    assert json.loads(box.extraction("x").read_text())["name"] == "refined" and reply.exists()
    box.run("chunk_driver.py", "--engine", "ingest", "--force")
    assert json.loads(box.extraction("x").read_text())["name"] == "new"
    backup, = (box.dir / "extractions_backup").iterdir()
    assert json.loads(backup.read_text())["name"] == "refined"
    assert [v["state"] for v in box.manifest().values()] == ["done", "review"]
    assert not reply.exists() and len(list(reply.parent.glob("gemini_reply.*.txt"))) == 1


def test_shared_slug_ingest_keeps_every_replaced_extraction(box):
    box.manifest({"/lib/x.gif": entry("x"), "/lib/x.png": entry("x")})
    box.extraction("x").write_text(json.dumps(circuit("refined")))
    reply = box.dir / "handoff/gemini_reply.txt"
    reply.parent.mkdir()
    reply.write_text(json.dumps([circuit("new A", source_image="x.gif"), circuit("new B", source_image="x.png")]))
    box.run("chunk_driver.py", "--engine", "ingest", "--force")
    kept = [json.loads(f.read_text())["name"] for f in (box.dir / "extractions_backup").iterdir()]
    assert sorted(kept) == ["new A", "refined"]
    assert json.loads(box.extraction("x").read_text())["name"] == "new B"
    assert len(list(box.projects.glob("x.bak-*"))) == 1


def test_handoff_keeps_a_pasted_reply_and_the_old_batch(box, images):
    box.manifest({str(images / "a.png"): entry("a"), "/unplugged/b.png": entry("b")})
    box.run("chunk_driver.py")
    handoff = box.dir / "handoff"
    assert [f.name for f in (handoff / "images").iterdir()] == ["a.png"]
    (handoff / "gemini_reply.txt").write_text("pasted")
    assert "not ingested" in box.run("chunk_driver.py", code=1)
    assert (handoff / "gemini_reply.txt").read_text() == "pasted"
    (images / "a.png").unlink()
    box.run("chunk_driver.py", "--force", code=1)
    assert [f.name for f in (handoff / "images").iterdir()] == ["a.png"]
    assert [f.read_text() for f in handoff.glob("gemini_reply.*.txt")] == ["pasted"]


# ── netlist_to_kicad ─────────────────────────────────────────────────────────

def test_projects_are_named_by_file_and_force_keeps_the_old_one(box):
    for s in ("one", "two"):
        box.extraction(s).write_text(json.dumps(circuit("Same Title")))
        box.run("netlist_to_kicad.py", box.extraction(s), "-o", box.projects)
    (box.projects / "one/one.kicad_sch").write_text("edited by hand")
    assert "SKIP" in box.run("netlist_to_kicad.py", box.extraction("one"), "-o", box.projects)
    box.run("netlist_to_kicad.py", box.extraction("one"), "-o", box.projects, "--force")
    old, = box.projects.glob("one.bak-*")
    assert (old / "one.kicad_sch").read_text() == "edited by hand"
    assert (box.projects / "one/one.kicad_sch").read_text().startswith("(kicad_sch")
    assert (box.projects / "two").is_dir()


def test_spice_values_models_and_unmodeled_parts():
    d = circuit("two\nlines")
    d["parts"] += [{"ref": "R2", "type": "resistor", "value": "4k7"},
                   {"ref": "C2", "type": "capacitor", "value": ".022"},
                   {"ref": "Q1", "type": "jfet", "value": "J201"},
                   {"ref": "L1", "type": "inductor", "value": "500mH"},
                   {"ref": "J1", "type": "jack", "value": None}]
    deck, unmodeled = generate_cir(d)
    lines = deck.splitlines()
    assert "R1 n1 0 1e+06" in lines and "C1 n1 0 1e-07" in lines
    assert any(x.startswith("R2 ") and x.endswith(" 4700") for x in lines)
    assert any(x.startswith("JQ1 ") for x in lines)
    assert [u.split()[0] for u in unmodeled] == ["C2", "L1"]
    assert "* net IN = n1" in lines and any(x.startswith("* Vin n1 0") for x in lines)
    assert not any(x.startswith("lines") for x in lines)


def test_pin_in_two_nets_is_a_problem():
    d = circuit()
    assert sanity_check(d)["problems"] == []
    d["nets"].append({"name": "B", "pins": ["R1.1", "C1.1"]})
    assert "pin R1.1 is in nets IN and B" in sanity_check(d)["problems"]


def test_kicad_strings_stay_closed():
    assert esc('TL072\nor "4558"') == 'TL072 or \\"4558\\"'
    sch = generate_sch(circuit(signal_path="a" * 119 + '"tail'), "id")
    assert 'a\\"")' in sch


# ── database + export ────────────────────────────────────────────────────────

def test_database_skips_bad_files_whole_and_survives_missing_input(box):
    box.extraction("good").write_text(json.dumps(circuit("good")))
    bad = circuit("bad")
    bad["parts"].append({"ref": None})
    box.extraction("bad").write_text(json.dumps(bad))
    assert "1 files failed" in box.run("build_database.py")
    db = box.dir / "pedal_schematics.db"

    def names():
        conn = sqlite3.connect(db)
        try:
            return conn.execute("SELECT s.name, COUNT(*) FROM schematics s "
                                "JOIN components c ON c.schematic_id = s.id GROUP BY s.id").fetchall()
        finally:
            conn.close()

    assert names() == [("good", 2)]
    box.extraction("good").unlink()
    box.run("build_database.py", code=1)                  # only the bad file is left
    box.extraction("bad").unlink()
    box.run("build_database.py", code=1)                  # nothing is left
    assert names() == [("good", 2)] and not list(box.dir.glob("*.tmp"))


def test_topology_query_uses_exact_refs_and_whole_nets(box):
    box.extraction("x").write_text(json.dumps({
        "name": "x", "parts": [{"ref": r, "type": t} for r, t in
                               [("U1", "opamp"), ("R1", "resistor"), ("D1", "diode"), ("D10", "diode"), ("D2", "diode")]],
        "nets": [{"name": "N1", "pins": ["U1.1", "R1.1", "D10.2"]}, {"name": "GND", "pins": ["U1.4", "D2.1"]}]}))
    box.run("build_database.py")
    out = box.run("query_topology.py")
    assert "Found 1 matching" in out and "U1.1 <-> D10.2" in out


def test_export_has_no_images_or_paths(box, tmp_path):
    img = tmp_path / "x.gif"
    img.write_bytes(b"GIF8")
    box.manifest({str(img): entry("x"), "/other/x.png": entry("x")})
    box.extraction("x").write_text(json.dumps(circuit(source_image=str(img))))
    box.run("package_dataset.py", code=2)
    box.run("package_dataset.py", "-o", tmp_path / "out.zip")
    with zipfile.ZipFile(tmp_path / "out.zip") as z:
        assert z.namelist() == ["dataset/json/x.json"]
        assert json.loads(z.read("dataset/json/x.json"))["source_image"] == "x.gif"


# ── download + OCR ───────────────────────────────────────────────────────────

def test_download_rejects_error_pages_and_replaces_saved_ones(tmp_path, monkeypatch):
    dest = tmp_path / "Foo.gif"
    dest.write_bytes(b"<html>" + b"x" * 2000)
    body = b"<html>503" + b"x" * 2000
    monkeypatch.setattr(download_schematics, "curl_download", lambda url, p: bool(p.write_bytes(body)))
    assert download_schematics.download_file("Foo.gif", dest)[1] == "err:not_an_image"
    assert [f.name for f in tmp_path.iterdir()] == ["Foo.gif"]
    body = b"GIF89a" + b"x" * 10
    assert download_schematics.download_file("Foo.gif", dest)[1] == "ok"
    assert download_schematics.download_file("Foo.gif", dest)[1] == "skip"


def test_download_folder_names_stay_inside_the_library():
    ok = download_schematics.local_name
    assert ok("Chorus/") == "Chorus"
    assert [ok(n) for n in ("../x", "/tmp/abs", "..", "./", "")] == [None] * 5


def test_ocr_resume_follows_the_file_and_retries_failures(tmp_path, monkeypatch):
    from concurrent.futures import ThreadPoolExecutor

    def item(i, name, **kw):
        return {"id": i, "file_name": name, "category_folder": "Fuzz", "file_type": "gif",
                "file_path": f"/new/Fuzz/{name}", **kw}

    index, out = tmp_path / "index.json", tmp_path / "out.json"
    index.write_text(json.dumps([item(1, "added.gif"), item(2, "done.gif"), item(3, "failed.gif")]))
    old = [analyze_schematics._result(item(1, "done.gif", file_path="/old"), "kept", [], []),
           analyze_schematics._result(item(2, "failed.gif"), "", [], [], analyzed=False)]
    out.write_text(json.dumps(old))
    seen = []

    def fake_ocr(s):
        seen.append(s["file_name"])
        return analyze_schematics._result(s, "new", [], [])

    monkeypatch.setattr(analyze_schematics, "SCHEMATICS_JSON", index)
    monkeypatch.setattr(analyze_schematics, "OUTPUT_JSON", out)
    monkeypatch.setattr(analyze_schematics, "ProcessPoolExecutor", ThreadPoolExecutor)
    monkeypatch.setattr(analyze_schematics, "ocr_schematic", fake_ocr)
    monkeypatch.setattr(analyze_schematics.shutil, "which", lambda name: name)
    monkeypatch.setattr(sys, "argv", ["analyze_schematics.py"])
    analyze_schematics.main()
    assert sorted(seen) == ["added.gif", "failed.gif"]
    assert [(r["id"], r["file_name"], r["text_excerpt"], r["file_path"]) for r in json.loads(out.read_text())] == [
        (1, "added.gif", "new", "/new/Fuzz/added.gif"), (2, "done.gif", "kept", "/new/Fuzz/done.gif"),
        (3, "failed.gif", "new", "/new/Fuzz/failed.gif")]


def test_unreadable_file_is_not_saved_as_analyzed():
    r = analyze_schematics.ocr_schematic({"id": 1, "file_name": "x.gif", "category_folder": "Fuzz",
                                          "file_type": "gif", "file_path": "/no/such/x.gif"})
    assert r["analyzed"] is False


@pytest.mark.skipif(not (shutil.which("pdftoppm") and shutil.which("tesseract")), reason="needs poppler and tesseract")
def test_long_pdf_is_read(tmp_path):
    image = pytest.importorskip("PIL.Image")
    pages = [image.new("RGB", (200, 200), "white") for _ in range(12)]
    pdf = tmp_path / "long.pdf"
    pages[0].save(pdf, save_all=True, append_images=pages[1:])
    r = analyze_schematics.ocr_schematic({"id": 1, "file_name": pdf.name, "category_folder": "Fuzz",
                                          "file_type": "pdf", "file_path": str(pdf)})
    assert r["analyzed"] is True
