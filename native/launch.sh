#!/bin/bash
# Build, install and launch Pedal Workshop.
# The installed app is replaced only after a successful build and a complete copy.
set -euo pipefail
cd "$(dirname "$0")"

SCHEME="PedalWorkshop-macOS"
PROJECT="PedalWorkshop.xcodeproj"
CONFIG="Release"
INSTALLED="/Applications/Pedal Workshop.app"
EXECUTABLE="$INSTALLED/Contents/MacOS/Pedal Workshop"
# Hidden siblings: a rename inside one folder cannot stop halfway.
NEW="/Applications/.Pedal Workshop.app.new"
OLD="/Applications/.Pedal Workshop.app.old"

LOG=$(mktemp "${TMPDIR:-/tmp}/pedal-workshop-build.XXXXXX")

# Runs however the script ends, so a failed swap always puts the old app back.
cleanup() {
  rm -f "$LOG"
  if [[ ! -e "$INSTALLED" && -e "$OLD" ]]; then
    mv "$OLD" "$INSTALLED"
  fi
  rm -rf "$NEW"
}
trap cleanup EXIT

# ── Generate the Xcode project ───────────────────────────────────────────────
# project.yml is the source of truth; generating every time picks up its changes
# and any new source files.
if command -v xcodegen >/dev/null 2>&1; then
  xcodegen generate --quiet
elif [[ ! -d "$PROJECT" ]]; then
  echo "error: $PROJECT is missing and 'xcodegen' is not installed." >&2
  echo "       Install it with:  brew install xcodegen" >&2
  echo "       then re-run ./launch.sh" >&2
  exit 1
else
  echo "warning: xcodegen is not installed; $PROJECT may be out of date." >&2
fi

# ── Build ────────────────────────────────────────────────────────────────────
BUILD=(xcodebuild -project "$PROJECT" -scheme "$SCHEME" -configuration "$CONFIG"
       -destination "platform=macOS" ONLY_ACTIVE_ARCH=YES)

echo "Building $SCHEME ($CONFIG)…"
STATUS=0
"${BUILD[@]}" build >"$LOG" 2>&1 || STATUS=$?

# Print only meaningful lines (errors, warnings, result)
grep -E "(error:|warning:|BUILD SUCCEEDED|BUILD FAILED)" "$LOG" \
  | grep -v appintentsmetadataprocessor \
  || true

if [[ $STATUS -ne 0 ]]; then
  echo "" >&2
  echo "Build failed (xcodebuild exit status $STATUS). Last lines of the log:" >&2
  tail -20 "$LOG" >&2
  exit 1
fi

# awk reads to the end: stopping early would make xcodebuild fail with a broken pipe.
BUILD_DIR=$("${BUILD[@]}" -showBuildSettings 2>/dev/null \
  | awk '/^ *BUILT_PRODUCTS_DIR = / && !found { sub(/^ *BUILT_PRODUCTS_DIR = /, ""); print; found = 1 }') \
  || true
APP="$BUILD_DIR/Pedal Workshop.app"
if [[ -z "$BUILD_DIR" || ! -d "$APP" ]]; then
  echo "error: the build finished, but the app was not found in '$BUILD_DIR'." >&2
  exit 1
fi

# ── Install ──────────────────────────────────────────────────────────────────
# Compares whole executable paths, so no other process can match.
is_running() {
  [[ $'\n'"$(ps -xwwo comm=)"$'\n' == *$'\n'"$EXECUTABLE"$'\n'* ]]
}

echo "Installing to $INSTALLED…"
rm -rf "$NEW"
ditto "$APP" "$NEW"

if is_running; then
  echo "Quitting the running app…"
  osascript -e 'with timeout of 10 seconds' \
            -e "tell application \"$INSTALLED\" to quit" \
            -e 'end timeout' >/dev/null 2>&1 || true
  for _ in {1..50}; do
    is_running || break
    sleep 0.2
  done
  # Never force it: an open form with unsaved work can be what keeps it running.
  if is_running; then
    echo "error: Pedal Workshop is still open. Quit it, then run ./launch.sh again." >&2
    exit 1
  fi
fi

if [[ -e "$INSTALLED" ]]; then
  rm -rf "$OLD"
  mv "$INSTALLED" "$OLD"
fi
mv "$NEW" "$INSTALLED"
rm -rf "$OLD"

echo "Launching Pedal Workshop…"
open "$INSTALLED"
