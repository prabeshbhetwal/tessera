#!/usr/bin/env bash
# Feed CGEvents to the production tap handler without starting a tap or posting to the desktop.
set -euo pipefail
cd "$(dirname "$0")/.."
SCRATCH="${TESSERA_INPUT_SCRATCH:-$HOME/Library/Caches/tessera-build/core-input-reliability}"
xcrun swift build --target TesseraCore --package-path Packages/TesseraCore --scratch-path "$SCRATCH"
PRODUCTS="$(xcrun swift build --show-bin-path --package-path Packages/TesseraCore --scratch-path "$SCRATCH")"
MODULES="$PRODUCTS"
if [[ -d "$PRODUCTS/Modules" ]]; then MODULES="$PRODUCTS/Modules"; fi
OBJECT="$(find "$SCRATCH" -type f \( -name 'GesturePointer.swift.o' -o -name 'GesturePointer.o' \) -print -quit)"
[[ -n "$OBJECT" ]] || { echo "GesturePointer object not found under $SCRATCH" >&2; exit 1; }
WORK="$(mktemp -d "$SCRATCH/input-fixture.XXXXXX")"
# TapSession is private to production's source file. The fixture shares that compilation unit only.
cat Tessera/Services/InputService.swift scripts/verify-input-reliability.swift > "$WORK/InputReliability.swift"
xcrun swiftc -parse-as-library -swift-version 6 -I "$MODULES" \
  "$WORK/InputReliability.swift" "$(dirname "$OBJECT")"/*.o -o "$WORK/verify-input-reliability"
"$WORK/verify-input-reliability"
