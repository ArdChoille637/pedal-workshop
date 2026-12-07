<!-- SPDX-License-Identifier: MIT -->
# Pipeline — schematic → structured data

Offline batch tooling that turns a guitar-pedal **schematic image** into
structured data: a parts + nets JSON, an openable **KiCad** project, and rows
in a SQLite DB. This is **separate from the app** — the macOS app never runs
any of this. All vision/LLM work happens here, driven by Claude/Gemini
sessions.

## The data flow

```
schematic image ──(vision extraction)──▶ extractions/<slug>.json
                                              │
                    ┌─────────────────────────┼──────────────────────────┐
                    ▼                          ▼                          ▼
        netlist_to_kicad.py          build_database.py            package_dataset.py
        KiCad project (grid,          pedal_schematics.db          JSON-only zip
        symbols, ngspice deck)        (schematics/components/       (no images)
                                       connections/net_pins)
```

## State & the review-and-refine loop

`manifest.py` is the **single source of truth** for progress. Each pedal-subset
schematic is in one state:

| state | meaning |
|---|---|
| `pending` | no extraction yet |
| `review`  | extraction exists, **awaiting human review/refinement** |
| `done`    | human-reviewed and refined — the extraction is trusted |
| `skip`    | deliberately excluded |

```sh
python3 manifest.py status          # counts + progress
python3 manifest.py sync            # promote any pending-with-extraction → review (self-heals)
python3 manifest.py review 10       # list the next 10 awaiting review
python3 manifest.py mark <slug> done   # after you refine one
```

When two files share a slug, `mark` asks for the file path instead. If you move
your library, regenerate the index and run `manifest.py build`: files that kept
their category folder and name keep their state.

**Current state:** all 565 schematics extracted (Gemini Flash) and loaded into
`pedal_schematics.db`; `manifest.py sync` reconciled the manifest to
**review**. The next phase is reviewing each extraction to refine the DB.

## Extraction engines

Vision extraction reads `extraction_prompt.txt` (the canonical JSON schema every
engine must follow) and writes `extractions/<slug>.json`. Extraction is
token-heavy, so it can run on either quota:

- **Claude** (this session) — when limits allow.
- **Gemini** — the fallback when Claude limits are reached (Gemini scores best
  on circuit-schematic benchmarks).

`chunk_driver.py` never replaces an existing extraction by default. To extract
one again, set it back with `manifest.py mark <slug> pending` and pass `--force`
(for `handoff`, also to `ingest`); the old JSON is kept in `extractions_backup/`.

KiCad projects are named after the extraction file, not the circuit title.
Regenerating one renames the old folder to `<slug>.bak-<timestamp>`; delete those
when you no longer need them.

## Modules

| file | role |
|---|---|
| `manifest.py` | progress state authority (`status`/`sync`/`review`/`next`/`mark`) |
| `extraction_prompt.txt` | the JSON schema contract every engine reads |
| `chunk_driver.py` | drive vision extraction over a chunk of schematics |
| `netlist_to_kicad.py` | extraction JSON → openable KiCad project + ngspice deck |
| `build_database.py` | extraction JSONs → `pedal_schematics.db` |
| `rank_pedals.py` | order the queue by pedal popularity |
| `query_topology.py` | topology / circuit queries over the DB |
| `package_dataset.py` | `-o out.zip`: export the extraction JSON only, no source images (still derived from third-party schematics) |
| `lint_extractions.py` | structural lint of `extractions/*.json` (pin coverage, dangling/duplicate refs, unparseable or off-E24 values) → `netlist-candidate` / `parts-list-only` tiers; tests in `tools/tests/` |
| `schema.sql` | SQLite schema |
| `tools/` | corpus + OCR helpers that feed the app's seeds (`generate_native_index.py`, `analyze_schematics.py`, `download_schematics.py`, `make_census_batches.py`, `pick_pilot.py`, `score_pilot.py`) |

## Local-only data (not in git)

`extractions/`, `pedal_schematics.db`, `kicad-projects/`, `manifest.json`, and
any schematic images are **derived from copyrighted schematics** and stay
user-local (see the root `.gitignore`). Only the code is published.

## Setup

Needs Python 3.10 or newer (Apple's `/usr/bin/python3` can be older).

```sh
python3 -m venv venv && source venv/bin/activate
pip install -r requirements.txt
# OCR extras: brew install tesseract poppler kicad
```
