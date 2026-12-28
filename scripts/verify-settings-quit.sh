#!/usr/bin/env bash
# Run the production AppDelegate and coordinator with a temporary settings file, without starting Tessera's services.
set -euo pipefail
FRAMEWORKS="$(cd "$1" && pwd -P)"
cd "$(dirname "$0")/.."
source scripts/core-objects.sh
build_core "${TESSERA_SETTINGS_SCRATCH:-$CORE_SCRATCH}" --jobs 2
WORK="$(mktemp -d "${TMPDIR:-/tmp}/tessera-settings-quit.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
APP="$WORK/QuitFixture.app/Contents"
mkdir -p "$APP/MacOS"
plutil -create xml1 "$APP/Info.plist"
plutil -insert CFBundleIdentifier -string "local.tessera.quit-check.$(uuidgen)" "$APP/Info.plist"
plutil -insert CFBundleExecutable -string quit-fixture "$APP/Info.plist"
plutil -insert CFBundlePackageType -string APPL "$APP/Info.plist"
plutil -insert LSUIElement -bool true "$APP/Info.plist"
COVER="$WORK/QuitCoverFixture.app/Contents"
mkdir -p "$COVER/MacOS"
cp "$APP/Info.plist" "$COVER/Info.plist"
plutil -replace CFBundleIdentifier -string "local.tessera.quit-cover.$(uuidgen)" "$COVER/Info.plist"
SOURCES=()
for SOURCE in Tessera/{App,Automation,Help,Intents,Overlay,Services,UI}/*.swift; do
  if [[ "$SOURCE" != Tessera/App/TesseraApp.swift ]]; then SOURCES+=("$SOURCE"); fi
done
xcrun swiftc -parse-as-library -swift-version 6 -whole-module-optimization -j 2 -I "$MODULES" \
  -F "$FRAMEWORKS" -framework Sparkle -Xlinker -rpath -Xlinker "$FRAMEWORKS" \
  "${SOURCES[@]}" scripts/verify-settings-quit{,-followup}.swift "${CORE_OBJECTS[@]}" -o "$APP/MacOS/quit-fixture"
ln "$APP/MacOS/quit-fixture" "$COVER/MacOS/quit-fixture"
STATUS=0
for CASE in keep retry discard logout restart shutdown sparkle import update protected newest import-pending cancel-import logout-during saved-later centre front clean deadline floating-settings active-space; do
  mkdir "$WORK/$CASE"
  if ! "$APP/MacOS/quit-fixture" "$CASE" "$WORK/$CASE" "$COVER/MacOS/quit-fixture" > "$WORK/$CASE/result.log" ||
     ! grep -q "^PASS $CASE:" "$WORK/$CASE/result.log"; then
    STATUS=1
  fi
  cat "$WORK/$CASE/result.log"
done
exit "$STATUS"
