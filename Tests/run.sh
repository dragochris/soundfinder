#!/bin/bash
# Builds the app's non-UI sources together with IdentityTests.swift into a throw-away binary and runs it.
# Usage: Tests/run.sh   (exit status 0 = all tests passed)
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/../SoundFinder"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT

# Same language mode as the Xcode target: Swift 5, main-actor isolation by default.
swiftc -swift-version 5 -default-isolation MainActor -parse-as-library -module-name SoundFinderTests \
    -import-objc-header "$HERE/../Bridge/shared/sf_bridge.h" \
    "$SRC"/Models/*.swift "$SRC"/Services/*.swift "$SRC"/Services/*/*.swift \
    "$HERE"/*.swift \
    -o "$OUT/SoundFinderTests" 2> >(grep -v "deprecated" | grep -E "error|warning: unre" >&2 || true)

status=0
"$OUT/SoundFinderTests" "$SRC/schema.sql" "$HERE/fixtures/schema_v8.sql" "$HERE/fixtures/schema_v9.sql" "$HERE/fixtures/schema_v10.sql" "$HERE/fixtures/schema_v11.sql" "$HERE/fixtures/schema_v12.sql" "$HERE/fixtures/schema_v13.sql" "$HERE/fixtures/schema_v14.sql" "$HERE/fixtures/schema_v15.sql" "$HERE/fixtures/schema_v16.sql" "$HERE/fixtures/schema_v17.sql" "$HERE/fixtures/schema_v18.sql" "$HERE/fixtures/schema_v19.sql" "$HERE/fixtures/schema_v20.sql" "$HERE/fixtures/schema_v21.sql" "$HERE/fixtures/schema_v22.sql" "$HERE/fixtures/schema_v23.sql" "$HERE/fixtures/schema_v24.sql" "$HERE/fixtures/schema_v25.sql" || status=$?
rmdir "$HOME/Library/Caches/SoundFinderTests" 2>/dev/null || true
exit $status
