#!/usr/bin/env bash
# Check that a Release app is stripped and that the private dSYMs beside it match every architecture it ships.
# The dSYMs stay on the machine that built them: never add them to the bundle, a release or a CI artifact.
#
#   scripts/verify-release-symbols.sh /path/to/Products/Release/Tessera.app [dSYM folder]
set -euo pipefail
APP="${1:?Usage: verify-release-symbols.sh /path/to/Tessera.app [dSYM folder]}"
SYMBOLS="${2:-$(dirname "$APP")}"
fail() { echo "FAIL: $*" >&2; exit 1; }
uuids() { xcrun dwarfdump --uuid "$1" | awk '{print $3, $2}' | sort; }

[[ -z "$(find "$APP" \( -name '*.dSYM' -o -name '*.swiftmodule' -o -name '*.bcsymbolmap' \) -print -quit)" ]] \
  || fail "debugging files are inside the app bundle"
check() {
  local binary="$1" dsym="$2" arch
  [[ -d "$dsym" ]] || fail "$dsym is missing"
  [[ -n "$(uuids "$binary")" && "$(uuids "$binary")" == "$(uuids "$dsym")" ]] \
    || fail "$(basename "$dsym") does not match $(basename "$binary")"
  xcrun dwarfdump --verify --quiet "$dsym" >/dev/null 2>&1 || echo "note: dwarfdump reports problems in $(basename "$dsym")" >&2
  for arch in $(lipo -archs "$binary"); do
    # Debug-map entries name the builder's own file paths, so none may ship. `strip` leaves one that doesn't: its own marker.
    [[ -z "$(nm -a -arch "$arch" "$binary" 2>/dev/null | awk '$2 == "-" && !/ OPT radr:\/\/5614542$/')" ]] \
      || fail "$(basename "$binary") ($arch) still has debugging symbols"
  done
}
check "$APP/Contents/MacOS/Tessera" "$SYMBOLS/Tessera.app.dSYM"
check "$APP/Contents/Helpers/tessera" "$SYMBOLS/tessera.dSYM"
echo "PASS: Stripped app and CLI match their private dSYMs ($(lipo -archs "$APP/Contents/MacOS/Tessera"))."
