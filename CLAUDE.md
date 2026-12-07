# Pedal Workshop — agent guide

Native **macOS SwiftUI** app for guitar-pedal builders: inventory, build
analyzer, schematic browser. Plus an **optional, separate** offline pipeline
that converts a schematic library into KiCad projects + a SQLite DB.

## HARD boundary — no AI in the app
The app is a plain inventory/schematic-browser tool. It reads **only static
JSON** and contains **zero AI/LLM/vision code**. All AI/vision schematic
processing is **external batch tooling** under `pipeline/`, driven by separate
Claude/Gemini sessions — never wire LLM calls, API keys, or "AI assistant"
features into the app. The app never imports or invokes a `pipeline/` module.

## Layout
- `native/` — the product. SwiftUI app + `WorkshopCore` Swift package.
  - `App/macOS/` — the single app target's entry point + navigation.
  - `App/Shared/Views/` — SwiftUI feature views.
  - `Sources/WorkshopCore/` — models, services (`WorkshopStore`, `BuildAnalyzer`,
    `SupplierSearch`), persistence (`LocalDataStore`), and bundled JSON seeds.
- `pipeline/` — offline schematic→KiCad tooling (see `pipeline/README.md`).
- `picoware/` — PicoCalc (MicroPython) app + `tools/picocalc.py`, its install and two-way
  sync tool. Matching rules must stay equal to `WorkshopCore`; run `tools/make_sample.py`
  after changing `seeds/`.
- `seeds/` — generic default data mirrored into the app's bundle Resources.

## Build
```sh
cd native && ./launch.sh     # xcodegen → Release build → quit app → install to /Applications → launch
cd native && swift test      # WorkshopCore tests (use a temporary data folder, never your own)
make test                    # the above + pipeline tests (pytest through uv)
```
The Xcode project is generated from `native/project.yml` by **XcodeGen** and is
gitignored — `project.yml` is the source of truth. macOS-only (one target,
scheme `PedalWorkshop-macOS`).

## Data model
- Live user data: `~/Library/Application Support/PedalWorkshop/*.json`
  (inventory, projects, parts lists). Seeded on first run from bundle Resources.
  Set `PEDALWORKSHOP_DATA_DIR` to use another folder during development.
- State ownership: `WorkshopStore` (`@Observable @MainActor`) is the **only**
  gateway between views and persistence (`actor LocalDataStore`). Views call
  async store methods; never reach past the store into `LocalDataStore`.
- The schematic index seed (`schematics.json`) ships **empty** in git (it would
  otherwise leak home paths + copyrighted schematic names). Regenerate locally
  with `pipeline/tools/generate_native_index.py <library-folder>`. The app is a read-only
  image/PDF browser over that index — no OCR, no BOM extraction, no
  schematic→project derivation (all that lives in the pipeline).

## Architecture notes
- `BuildAnalyzer` aggregates per-project BOM demand by `PartKey` vs. on-hand
  stock. Passive values are compared by number (`4k7` = `4.7k`, `100n` = `0.1uF`);
  other parts by trimmed, case-insensitive text.
- `SupplierSearch.searchAll` queries **Mouser only** (Keychain key); Tayda, Love My
  Switches and Mammoth block scripted access, so they are reference-only.
- Barcode parsing (MH10.8.2 bag labels and plain part numbers) lives in `WorkshopCore`, unit-testable.
