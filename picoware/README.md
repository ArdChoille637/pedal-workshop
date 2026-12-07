<!-- SPDX-License-Identifier: MIT -->
# Pedal Workshop for Picoware (PicoCalc)

The workbench half of Pedal Workshop on a ClockworkPi PicoCalc: stock, builds, parts lists and
shopping lists, with the same matching rules as the Mac app (`4k7` = `4.7k`, `100n` = `0.1uF`).
It works offline and syncs both ways with the Mac app.

![Screens](docs/preview.png)

| Key | Does |
| --- | --- |
| Left / Right | flip to the next blade; in a list of parts: take one out / put one in |
| Up / Down | pick a row |
| Enter | open or change it |
| N / F | Parts blade: new part / find a part |
| Space or O | options for a row of a parts list |
| Back | one step back |

Blades: **Builds** (what you can build now), **Parts**, **Projects**, **Low stock**, **Settings**.
A project opens its own: **Parts list**, **Shopping** (Enter = bought, adds it to stock), **Project**.
Changes save themselves about 1.5 seconds after the last key.

Not here: schematics, clients and jobs, supplier prices, barcode entry. Those stay on the Mac.

## Install and sync

With the PicoCalc's SD card (volume `PICOCALC`) in the Mac:

```sh
python3 picoware/tools/picocalc.py install
python3 picoware/tools/picocalc.py sync --eject
```

Later, `sync` also works over WiFi while the PicoCalc's `ftp-server` app is open, and `update`
sends a newer version of the app. `picocalc.py --help` explains how changes are merged.

## Tests

`make test` runs them. `tests/scripts/sim.sh NAME OUT_DIR` plays a key script in the Picoware
desktop simulator and saves a screenshot.
