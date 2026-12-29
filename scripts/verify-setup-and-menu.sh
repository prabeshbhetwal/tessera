#!/usr/bin/env bash
# Check setup and the menu bar menu with the app's own code. Nothing is launched, shown on screen or changed on this Mac.
#
#   scripts/verify-setup-and-menu.sh <Xcode products folder holding Sparkle.framework> [folder for pictures]
set -euo pipefail
if [[ $# -lt 1 || $# -gt 2 ]]; then echo "Usage: $0 /path/to/Build/Products/Debug [pictures folder]" >&2; exit 2; fi
FRAMEWORKS="$(cd "$1" && pwd -P)"
OUTPUT="${2:-$(mktemp -d "${TMPDIR:-/tmp}/tessera-setup-renders.XXXXXX")}"
mkdir -p "$OUTPUT"
OUTPUT="$(cd "$OUTPUT" && pwd -P)"
cd "$(dirname "$0")/.."
source scripts/core-objects.sh
build_core "${TESSERA_SETTINGS_SCRATCH:-$CORE_SCRATCH}" --jobs 2
WORK="$(mktemp -d "${TMPDIR:-/tmp}/tessera-setup-check.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
APP="$WORK/SetupFixture.app/Contents"
mkdir -p "$APP/MacOS"
plutil -create xml1 "$APP/Info.plist"
plutil -insert CFBundleIdentifier -string "local.tessera.setup-check.$(uuidgen)" "$APP/Info.plist"
plutil -insert CFBundleExecutable -string setup-fixture "$APP/Info.plist"
plutil -insert CFBundlePackageType -string APPL "$APP/Info.plist"
plutil -insert LSUIElement -bool true "$APP/Info.plist"
SOURCES=()
for SOURCE in Tessera/{App,Automation,Help,Intents,Overlay,Services,UI}/*.swift; do
  if [[ "$SOURCE" != Tessera/App/TesseraApp.swift ]]; then SOURCES+=("$SOURCE"); fi
done
xcrun swiftc -parse-as-library -swift-version 6 -whole-module-optimization -j 2 -I "$MODULES" \
  -F "$FRAMEWORKS" -framework Sparkle -Xlinker -rpath -Xlinker "$FRAMEWORKS" \
  "${SOURCES[@]}" scripts/verify-setup-and-menu{,-progress,-renders,-layouts}.swift "${CORE_OBJECTS[@]}" -o "$APP/MacOS/setup-fixture"
"$APP/MacOS/setup-fixture" "$WORK" "$OUTPUT"
echo "Pictures: $OUTPUT"
