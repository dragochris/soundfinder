#!/bin/bash
# Builds a synthetic catalogue of N sounds (default 100 000) and times the queries the app runs.
# Usage: tools/bench/run.sh [count] [output folder]
#   The catalogue is left in the output folder (default ~/Library/Caches/SoundFinderBench), so the app can be
#   opened on it: SOUNDFINDER_DATA_DIR=<folder> open SoundFinder.app
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/../../SoundFinder"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
swiftc -O -swift-version 5 -default-isolation MainActor -parse-as-library -module-name SoundFinderBench \
    "$SRC"/Models/*.swift "$SRC"/Services/*.swift "$SRC"/Services/*/*.swift "$HERE/Bench.swift" \
    -o "$OUT/bench" 2> >(grep -E "error" >&2 || true)
"$OUT/bench" "$SRC/schema.sql" "${1:-100000}" "${2:-$HOME/Library/Caches/SoundFinderBench}"
