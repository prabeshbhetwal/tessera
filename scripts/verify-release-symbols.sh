#!/usr/bin/env bash
# Check that a Release app is stripped and that the private dSYMs beside it are usable and match every architecture it
# ships. Never add the dSYMs to the bundle, a release or a CI artifact: those are public. Only upload-symbols.sh sends them on.
#
#   scripts/verify-release-symbols.sh /path/to/Tessera.app [dSYM folder]
set -euo pipefail
APP="${1:?Usage: verify-release-symbols.sh /path/to/Tessera.app [dSYM folder]}"
SYMBOLS="${2:-$(dirname "$APP")}"
fail() { echo "FAIL: $*" >&2; exit 1; }
uuids() { xcrun dwarfdump --uuid "$1" | awk '$1 == "UUID:" {print $3, $2}' | sort; }

STRAY="$(find "$APP" \( -name '*.dSYM' -o -name '*.swiftmodule' -o -name '*.bcsymbolmap' \) -print)" || fail "can't read $APP"
[[ -z "$STRAY" ]] || fail "debugging files are inside the app bundle"
SUMMARY=""
# Every tool's own failure counts: no output must never read as "nothing wrong".
check() {
  local binary="$1" dsym="$2" name archs arch ours theirs symbols markers units count
  name="$(basename "$binary")"
  [[ -d "$dsym" ]] || fail "$dsym is missing"
  archs="$(lipo -archs "$binary")" || fail "can't read the architectures of $name"
  [[ -n "$archs" ]] || fail "$name has no architectures"
  ours="$(uuids "$binary")" || fail "can't read the UUIDs of $name"
  theirs="$(uuids "$dsym")" || fail "can't read the UUIDs of $(basename "$dsym")"
  [[ "$ours" == "$theirs" ]] || fail "$(basename "$dsym") does not match $name"
  xcrun dwarfdump --verify --quiet "$dsym" >/dev/null || fail "$(basename "$dsym") is damaged"
  for arch in $archs; do
    grep -qE "^\($arch\) [0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}$" <<<"$ours" || fail "$name ($arch) has no UUID"
    # Even a stripped binary lists the symbols it imports, so an empty list means it wasn't read.
    symbols="$(nm -a -arch "$arch" "$binary")" || fail "can't read the symbols of $name ($arch)"
    [[ -n "$symbols" ]] || fail "$name ($arch) lists no symbols at all"
    # Debug-map entries name the builder's own file paths, so none may ship. `strip` leaves one that doesn't: its marker.
    markers="$(awk '$2 == "-" && !/ OPT radr:\/\/5614542$/' <<<"$symbols")" || fail "can't check the symbols of $name"
    [[ -z "$markers" ]] || fail "$name ($arch) still has debugging symbols"
    # A dSYM made from a stripped binary has the right UUID, passes --verify and holds nothing.
    units="$(xcrun dwarfdump --arch="$arch" --debug-info -r 0 "$dsym")" || fail "can't read $(basename "$dsym") ($arch)"
    count="$(grep -c DW_TAG_compile_unit <<<"$units")" || fail "$(basename "$dsym") ($arch) has no debugging information"
    SUMMARY+=" $name/$arch:$count"
  done
}
check "$APP/Contents/MacOS/Tessera" "$SYMBOLS/Tessera.app.dSYM"
check "$APP/Contents/Helpers/tessera" "$SYMBOLS/tessera.dSYM"
echo "PASS: Stripped app and CLI match their private dSYMs. Compile units:$SUMMARY."
