#!/usr/bin/env bash
# Check what a private developer build's reports hold, by sending real ones to a server on this Mac. Nothing reaches
# Sentry. Build the app with TESSERA_DIAGNOSTICS=1 first.
#
#   scripts/verify-diagnostics.sh /path/to/isolated/Tessera.app
set -euo pipefail
APP="$(cd "${1:?Usage: verify-diagnostics.sh /path/to/isolated/Tessera.app}" && pwd -P)"
# build-app.sh keeps downloaded packages beside its products.
PACKAGES="${TESSERA_SOURCE_PACKAGES:-${APP%%/Build/Products/*}/SourcePackages}"
SENTRY="$(find "$PACKAGES/artifacts" -type d -path '*/Sentry.xcframework/macos-*/Sentry.framework' -prune -print -quit)"
[[ -n "$SENTRY" ]] || { echo "Sentry's framework isn't under $PACKAGES/artifacts" >&2; exit 1; }
cd "$(dirname "$0")/.."
source scripts/core-objects.sh
build_core "${TESSERA_DIAGNOSTICS_SCRATCH:-$CORE_SCRATCH}" --jobs "${TESSERA_BUILD_JOBS:-2}"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/tessera-diagnostics.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
FIXTURE="$WORK/DiagnosticsFixture.app/Contents"
mkdir -p "$FIXTURE/MacOS"
PLIST="$FIXTURE/Info.plist"
plutil -create xml1 "$PLIST"
plutil -insert CFBundleIdentifier -string local.tessera.diagnostics-check "$PLIST"
plutil -insert CFBundleExecutable -string verify-diagnostics "$PLIST"
plutil -insert CFBundleShortVersionString -string 0.0.1 "$PLIST"
plutil -insert CFBundleVersion -string 1 "$PLIST"
plutil -insert CFBundlePackageType -string APPL "$PLIST"
plutil -insert LSUIElement -bool true "$PLIST"
xcrun swiftc -parse-as-library -swift-version 6 -I "$MODULES" -F "$(dirname "$SENTRY")" -framework Sentry -lc++ \
  Diagnostics/*.swift scripts/verify-diagnostics.swift "${CORE_OBJECTS[@]}" -o "$FIXTURE/MacOS/verify-diagnostics"
python3 scripts/verify-diagnostics.py "$FIXTURE/MacOS/verify-diagnostics" "$WORK"
