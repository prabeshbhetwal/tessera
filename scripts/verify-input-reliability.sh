#!/usr/bin/env bash
# Feed CGEvents to the production tap handler without starting a tap or posting to the desktop.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/core-objects.sh
SCRATCH="${TESSERA_INPUT_SCRATCH:-$CORE_SCRATCH}"
build_core "$SCRATCH" --jobs 2
WORK="$(mktemp -d "${TMPDIR:-/tmp}/tessera-input-fixture.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
# TapSession is private to production's source file. The fixture shares that compilation unit only.
cat Tessera/Services/InputService.swift scripts/verify-input-reliability.swift > "$WORK/InputReliability.swift"
xcrun swiftc -parse-as-library -swift-version 6 -I "$MODULES" \
  "$WORK/InputReliability.swift" Tessera/Services/KeyboardLayout.swift "${CORE_OBJECTS[@]}" -o "$WORK/verify-input-reliability"
"$WORK/verify-input-reliability"
