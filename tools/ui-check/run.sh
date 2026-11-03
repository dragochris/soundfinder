#!/bin/bash
# Checks the sound list and the window without showing anything on screen (see main.swift).
# Usage: tools/ui-check/run.sh <folder with library.sqlite>
# Use a COPY of a catalogue, never the real one: the app rescans its folders and writes to it. A big one (100 000
# sounds) shows the stalls that matter; `sqlite3 -readonly <real.sqlite> ".backup '<copy>/library.sqlite'"` makes a copy.
set -euo pipefail

[ $# -eq 1 ] || { echo "usage: $0 <folder with library.sqlite>" >&2; exit 2; }
HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/../../SoundFinder"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT

# The whole app except its entry point, plus the check's own.
FILES=$(find "$SRC" -name '*.swift' ! -name 'SoundFinderApp.swift' ! -name 'Updates.swift')
swiftc -swift-version 5 -default-isolation MainActor -parse-as-library -module-name SoundFinder \
    -import-objc-header "$HERE/../../Bridge/shared/sf_bridge.h" \
    $FILES "$HERE/main.swift" -o "$OUT/uicheck" 2> >(grep -E "error" >&2 || true)
SOUNDFINDER_DATA_DIR="$1" "$OUT/uicheck"
