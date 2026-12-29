#!/usr/bin/env bash
# Exercise production Settings in an isolated, never-ordered AppKit window.
set -euo pipefail
if [[ $# -lt 1 || $# -gt 2 ]]; then
  echo "Usage: $0 /path/to/isolated/Tessera.app [output-directory]" >&2
  exit 2
fi

APP="$(cd "$1" && pwd -P)"
# Xcode usually strips module maps and headers from the embedded release framework.
FRAMEWORKS="${TESSERA_PREVIEW_FRAMEWORKS:-}"
if [[ -z "$FRAMEWORKS" ]]; then
  BUILD_PRODUCTS="$(dirname "$APP")"
  for CANDIDATE in "$BUILD_PRODUCTS" "$BUILD_PRODUCTS/PackageFrameworks" "$APP/Contents/Frameworks"; do
    if [[ -f "$CANDIDATE/Sparkle.framework/Modules/module.modulemap" ]]; then
      FRAMEWORKS="$CANDIDATE"
      break
    fi
  done
fi
if [[ -z "$FRAMEWORKS" || ! -f "$FRAMEWORKS/Sparkle.framework/Modules/module.modulemap" ]]; then
  echo "Pass the app inside its Xcode products directory or set TESSERA_PREVIEW_FRAMEWORKS to Sparkle's build-time framework directory." >&2
  exit 2
fi
FRAMEWORKS="$(cd "$FRAMEWORKS" && pwd -P)"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/tessera-settings-preview.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
# The renders are the point of a standalone run, so the default folder is separate from the scratch removed on exit.
OUTPUT="${2:-$(mktemp -d "${TMPDIR:-/tmp}/tessera-settings-renders.XXXXXX")}"
mkdir -p "$OUTPUT"
OUTPUT="$(cd "$OUTPUT" && pwd -P)"
cd "$(dirname "$0")/.."
source scripts/core-objects.sh
bash scripts/verify-settings-quit.sh "$FRAMEWORKS"
bash scripts/verify-setup-and-menu.sh "$FRAMEWORKS" "$OUTPUT/setup-and-menu"

FIXTURE="$WORK/SettingsPreviewFixture.app/Contents"
mkdir -p "$FIXTURE/MacOS" "$FIXTURE/Resources" "$WORK/source/Tessera"
cp Tessera/Assets.xcassets/AppIcon.appiconset/icon_256x256.png "$FIXTURE/Resources/AppIcon.png"
rsync -a Tessera/ "$WORK/source/Tessera/"
cp scripts/verify-settings-{consistency,seams,late-answers,behaviour,persistence}.swift scripts/verify-settings-preview{,-checks}.swift scripts/verify-settings-visual-examples.swift scripts/verify-settings-drags.swift "$WORK/source/"
PLIST="$FIXTURE/Info.plist"
plutil -create xml1 "$PLIST"
plutil -insert CFBundleIdentifier -string "local.tessera.settings-preview-check.$(uuidgen)" "$PLIST"
plutil -insert CFBundleExecutable -string verify-settings-preview "$PLIST"
plutil -insert CFBundleShortVersionString -string "$VERSION" "$PLIST"
plutil -insert CFBundlePackageType -string APPL "$PLIST"
plutil -insert LSUIElement -bool true "$PLIST"

build_core "${TESSERA_SETTINGS_SCRATCH:-$CORE_SCRATCH}" --jobs 2

cd "$WORK/source"
xcrun swiftc -parse-as-library -swift-version 6 -whole-module-optimization -I "$MODULES" \
  -F "$FRAMEWORKS" -framework Sparkle -Xlinker -rpath -Xlinker "$FRAMEWORKS" \
  Tessera/UI/*.swift Tessera/Overlay/*.swift Tessera/App/{SettingsModel,SettingsModel+Cycles,RestoredDesk}.swift \
  Tessera/App/{CommandBridge,CommandCommit,MenuBarGlyph,MenuShortcuts,Coordinator+Saving,SettingsQuitSave}.swift \
  Tessera/Services/{DisplayService,KeyboardLayout,WindowTopology,Permissions,UpdateService,SystemTiling}.swift \
  Tessera/Automation/CLIInstaller.swift Tessera/Help/HelpInterruptions.swift verify-settings-{consistency,seams,late-answers,behaviour,persistence}.swift verify-settings-preview{,-checks}.swift verify-settings-visual-examples.swift verify-settings-drags.swift \
  "${CORE_OBJECTS[@]}" -o "$FIXTURE/MacOS/verify-settings-preview"
"$FIXTURE/MacOS/verify-settings-preview" "$OUTPUT"
echo "Settings renders: $OUTPUT"
