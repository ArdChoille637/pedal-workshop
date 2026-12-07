#!/bin/sh
# SPDX-License-Identifier: MIT
# Run a key script (tests/scripts/NAME.dsl) through the Picoware desktop simulator and
# save the last screen as NAME.png.
#   usage: tests/scripts/sim.sh NAME OUT_DIR
#   PICOWARE=/path/to/picoware   (default: a "picoware" folder next to this repo)
#   KEEP=1                       start from the data the last run left in OUT_DIR
# The simulator's own saved workshop is set aside first and put back afterwards.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
app=$(cd "$here/../.." && pwd)
pw=${PICOWARE:-$app/../../picoware}
name=$1
mkdir -p "$2"
out=$(cd "$2" && pwd)
card="$pw/simulator/sdcard/picoware"
data="$card/pworks"
keep="$out/data-before"
[ ! -e "$keep" ] || { echo "Found $keep from an earlier run. Move it back to $data first."; exit 1; }
[ ! -e "$data" ] || mv "$data" "$keep"
restore() {
    rm -rf "$data"
    if [ -e "$keep" ]; then mv "$keep" "$data"; fi
}
trap restore EXIT
if [ "${KEEP:-}" ] && [ -e "$out/data" ]; then mkdir -p "$card" && cp -R "$out/data" "$data"; fi
python3 -I "$here/gen.py" "$here/$name.dsl" > "$out/$name.txt"
frames=$(awk '$1=="wait"{f+=$2} $1=="keys"{f+=1} END{print f+40}' "$out/$name.txt")
(cd "$pw" && sh tools/run-micropython-desktop.sh --headless --audio silent --network offline \
    --board picocalc-pico2w --apps-source "$app/apps" --app PedalWorkshop \
    --script "$out/$name.txt" --frames "$frames" --screenshot "$out/$name.bmp") > "$out/$name.log" 2>&1 || true
rm -rf "$out/data"
cp -R "$data" "$out/data" 2>/dev/null || true
if grep -n "Traceback\|Error\|\[PedalWorkshop\]" "$out/$name.log" || [ ! -e "$out/$name.bmp" ]; then
    echo "FAILED: see $out/$name.log"
    exit 1
fi
if command -v sips >/dev/null; then sips -s format png "$out/$name.bmp" --out "$out/$name.png" >/dev/null; fi
echo "ok: $name, last screen in $out/$name.png"
