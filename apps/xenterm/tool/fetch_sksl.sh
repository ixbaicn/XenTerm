#!/usr/bin/env bash
# Capture the SkSL shaders XenTerm compiles so a Skia build can bundle them and
# avoid first-use shader-compilation jank.
#
# Only meaningful on Skia targets — Flutter 3.47+ renders macOS and Windows with
# Impeller by default, which does not use SkSL. Linux still runs Skia. See
# docs/rendering.md for the full backend matrix and the 4K/DPI matrix.
#
# Usage:
#   tool/fetch_sksl.sh [device-id] [output.json]
#
# Then build with the captured file:
#   flutter build linux --release --bundle-sksl-path=<output.json>
#
# The capture must be a PROFILE run (debug renders differently and its shaders
# are useless for a release bundle) and the run has to actually paint the UI
# you are warming: open and close the menus, the drawers, every settings tab,
# the terminal, SFTP and the log viewer before quitting.
set -euo pipefail

DEVICE="${1:-linux}"
OUT="${2:-$PWD/xenterm.sksl.json}"
APP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

echo "capturing SkSL on device '$DEVICE' -> $OUT"
echo "run the app through the main interactions, then quit (q in the runner, or close the window)"

cd "$APP_DIR"
flutter run -d "$DEVICE" \
  --profile \
  --cache-sksl \
  --write-sksl-on-exit "$OUT"

if [[ ! -s "$OUT" ]]; then
  echo "no SkSL file was written ($OUT); the run may have been killed instead of exiting cleanly" >&2
  exit 1
fi

echo
echo "captured $(wc -c <"$OUT") bytes of SkSL"
echo "bundle it with:"
echo "  flutter build linux --release --bundle-sksl-path=$OUT"