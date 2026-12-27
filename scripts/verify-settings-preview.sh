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
OUTPUT="${2:-$WORK/output}"
mkdir -p "$OUTPUT"
OUTPUT="$(cd "$OUTPUT" && pwd -P)"
cd "$(dirname "$0")/.."

FIXTURE="$WORK/SettingsPreviewFixture.app/Contents"
mkdir -p "$FIXTURE/MacOS" "$FIXTURE/Resources" "$WORK/source/Tessera"
cp Tessera/Assets.xcassets/AppIcon.appiconset/icon_256x256.png "$FIXTURE/Resources/AppIcon.png"
rsync -a Tessera/ "$WORK/source/Tessera/"
cp scripts/verify-settings-{consistency,seams,late-answers}.swift scripts/verify-settings-preview{,-checks}.swift scripts/verify-settings-visual-examples.swift "$WORK/source/"
PLIST="$FIXTURE/Info.plist"
plutil -create xml1 "$PLIST"
plutil -insert CFBundleIdentifier -string "local.tessera.settings-preview-check.$(uuidgen)" "$PLIST"
plutil -insert CFBundleExecutable -string verify-settings-preview "$PLIST"
plutil -insert CFBundleShortVersionString -string "$VERSION" "$PLIST"
plutil -insert CFBundlePackageType -string APPL "$PLIST"
plutil -insert LSUIElement -bool true "$PLIST"

xcrun swift build --target TesseraCore --package-path Packages/TesseraCore --scratch-path "$WORK/core"
PRODUCTS="$(xcrun swift build --show-bin-path --package-path Packages/TesseraCore --scratch-path "$WORK/core")"
MODULES="$PRODUCTS"
if [[ -d "$PRODUCTS/Modules" ]]; then MODULES="$PRODUCTS/Modules"; fi
OBJECT="$(find "$WORK/core" -type f \( -name 'RingFeedback.swift.o' -o -name 'RingFeedback.o' \) -print -quit)"
if [[ -z "$OBJECT" ]]; then
  echo "TesseraCore object files were not found in $WORK/core" >&2
  exit 1
fi

cd "$WORK/source"
xcrun swiftc -parse-as-library -swift-version 6 -whole-module-optimization -I "$MODULES" \
  -F "$FRAMEWORKS" -framework Sparkle -Xlinker -rpath -Xlinker "$FRAMEWORKS" \
  Tessera/UI/*.swift Tessera/Overlay/*.swift Tessera/App/SettingsModel{,+Cycles}.swift \
  Tessera/App/{MenuBarGlyph,MenuShortcuts}.swift \
  Tessera/Services/{DisplayService,WindowTopology,Permissions,UpdateService}.swift \
  Tessera/Automation/CLIInstaller.swift verify-settings-{consistency,seams,late-answers}.swift verify-settings-preview{,-checks}.swift verify-settings-visual-examples.swift \
  "$(dirname "$OBJECT")"/*.o -o "$FIXTURE/MacOS/verify-settings-preview"
"$FIXTURE/MacOS/verify-settings-preview" "$OUTPUT"
