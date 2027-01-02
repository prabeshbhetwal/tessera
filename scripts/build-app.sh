#!/usr/bin/env bash
# Generate the Xcode project, build Tessera, sign it, print the .app path.
#
#   scripts/build-app.sh                         Debug, this Mac's architecture: quick rebuilds, slow code
#   scripts/build-app.sh --performance           optimised like a release, this Mac's architecture: use this to measure
#   CONFIGURATION=Release scripts/build-app.sh   the universal release build
#   TESSERA_DIAGNOSTICS=1 scripts/build-app.sh   "Tessera Diagnostics", which reports to Sentry: never distribute it
#
# Build output lives outside the repo: the repo may sit in iCloud Drive, which breaks codesign.
# Diagnostics go to stderr; stdout is only the built app path. The universal release build prints a stripped, signed
# copy with its private dSYMs beside it; the others print Xcode's own product, with its symbols.
#
# Signing: uses the local "Tessera Local Signing" identity when the login keychain has it, so macOS
# keeps the Accessibility grant across rebuilds (stable designated requirement). Falls back to
# ad-hoc ("-") everywhere else, e.g. CI. Override with TESSERA_SIGN_IDENTITY.
# Local builds register by default. Set TESSERA_REGISTER_APP=0 for isolated verification.
#
# Version: CFBundleShortVersionString comes from MARKETING_VERSION in project.yml; scripts/release.sh overrides it
# per build with TESSERA_VERSION.
set -euo pipefail

cd "$(dirname "$0")/.."
SPEC=project.yml
NAME=Tessera
PROJECT=Tessera.xcodeproj
INFO=Tessera/Info.plist
DEFAULT_DERIVED=dd-main
if [[ "${TESSERA_DIAGNOSTICS:-0}" == 1 ]]; then
  SPEC=project-diagnostics.yml
  NAME="Tessera Diagnostics"
  PROJECT=TesseraDiagnostics.xcodeproj
  INFO=Diagnostics/Info.plist
  DEFAULT_DERIVED=dd-diagnostics
fi
DERIVED="${TESSERA_DERIVED_DATA:-$HOME/Library/Caches/tessera-build/$DEFAULT_DERIVED}"
CONFIG="${CONFIGURATION:-Debug}"
REGISTER_APP="${TESSERA_REGISTER_APP-1}"
case "$REGISTER_APP" in
  0|1) ;;
  *) echo "TESSERA_REGISTER_APP must be 0 or 1" >&2; exit 2 ;;
esac
PERFORMANCE=0
case "${1:-}" in
  "") ;;
  --performance) PERFORMANCE=1 CONFIG=Release ;;
  *) echo "usage: scripts/build-app.sh [--performance]" >&2; exit 2 ;;
esac
if [[ "$SPEC" != project.yml && "$CONFIG" == Release ]] && (( ! PERFORMANCE )); then
  echo "A release can't report to Sentry: public builds carry no telemetry. Unset TESSERA_DIAGNOSTICS." >&2
  exit 2
fi
LOCAL_ID="Tessera Local Signing"

# Not `find-identity -v`: it hides a self-signed certificate that macOS doesn't trust, which this one is. Any other
# problem, such as an expired certificate, still rules it out.
IDENTITIES="$(security find-identity -p codesigning 2>/dev/null || true)"
if [[ -n "${TESSERA_SIGN_IDENTITY:-}" ]]; then
  SIGN_ID="$TESSERA_SIGN_IDENTITY"
elif grep -qE "\"$LOCAL_ID\"( \(CSSMERR_TP_NOT_TRUSTED\))?\$" <<<"$IDENTITIES"; then
  SIGN_ID="$LOCAL_ID"
else
  SIGN_ID="-"
fi

# XcodeGen's cache notices a changed spec or file list, but not edits to what it generated. Those empty the cache.
SPEC_CACHE="$PROJECT/xcodegen.cache"
generated() {
  cat "$PROJECT/project.pbxproj" "$PROJECT/xcshareddata/xcschemes/Tessera.xcscheme" "$INFO" \
    2>/dev/null | shasum -a 256
}
if [[ -f "$SPEC_CACHE" && "$(cat "$SPEC_CACHE.outputs" 2>/dev/null)" != "$(generated)" ]]; then : > "$SPEC_CACHE"; fi
xcodegen generate --quiet --spec "$SPEC" --use-cache --cache-path "$SPEC_CACHE" >&2
generated > "$SPEC_CACHE.outputs"

# A build number that always increases, so macOS launches this build rather than an older copy with the
# same bundle ID (it picks the highest CFBundleVersion).
BUILD_NUMBER="$(date -u +%Y%m%d.%H%M%S)"
# scripts/sign-app.sh signs the finished app, so Xcode doesn't sign it first.
JOBS="${TESSERA_BUILD_JOBS:-3}"
BUILD_SETTINGS=(CURRENT_PROJECT_VERSION="$BUILD_NUMBER" CODE_SIGNING_ALLOWED=NO TESSERA_BUILD_JOBS="$JOBS")
if [[ -n "${TESSERA_VERSION:-}" ]]; then BUILD_SETTINGS+=(MARKETING_VERSION="$TESSERA_VERSION"); fi
if [[ "$CONFIG" == "Release" ]] && (( ! PERFORMANCE )); then
  DEST_ARGS=(-destination 'generic/platform=macOS')
else
  DEST_ARGS=(-destination "platform=macOS,arch=$(uname -m)")
  BUILD_SETTINGS+=(ONLY_ACTIVE_ARCH=YES)
fi
if [[ "$CONFIG" == "Debug" ]]; then
  # On incremental builds Xcode 27.3 checks the launcher for AppIntents and can drop
  # Metadata.appintents when only Tessera.debug.dylib links it. Keep the app in the
  # main executable for scripted builds. Xcode previews still use the project defaults.
  BUILD_SETTINGS+=(ENABLE_DEBUG_DYLIB=NO)
  echo "Debug build: unoptimised, so don't judge speed or battery use by it. Use scripts/build-app.sh --performance." >&2
fi

# The build resolves packages itself, from this build's checkouts or the user's SwiftPM cache.
mkdir -p "$DERIVED"
PACKAGES="$DERIVED/SourcePackages"
PACKAGE_CACHE="$DERIVED/PackageCache"
PACKAGE_ARGS=(-derivedDataPath "$DERIVED" -clonedSourcePackagesDirPath "$PACKAGES")
LOG="$DERIVED/build-app.log"
PRODUCTS="$DERIVED/Build/Products/$CONFIG"
APP="$PRODUCTS/$NAME.app"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
unregister_app() {
  local path="$1" updater="$1/Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app"
  if [[ -d "$updater" ]]; then "$LSREGISTER" -u "$updater" >&2 || true; fi
  if [[ -d "$path" ]]; then "$LSREGISTER" -u "$path" >&2 || true; fi
}
if [[ "$REGISTER_APP" == 0 ]]; then
  # Xcode can register products during the build, including on a later build error.
  trap 'unregister_app "$PRODUCTS/$NAME.app"; if [[ "$APP" != "$PRODUCTS/$NAME.app" ]]; then unregister_app "$APP"; fi' EXIT
fi
for attempt in 1 2 3; do
  if xcodebuild -jobs "$JOBS" -project "$PROJECT" -scheme Tessera -configuration "$CONFIG" \
    "${DEST_ARGS[@]}" "${PACKAGE_ARGS[@]}" build -quiet "${BUILD_SETTINGS[@]}" 2>&1 | tee "$LOG" >&2; then
    break
  fi
  # Only a failed download is worth repeating; a compile error would just fail again.
  grep -q 'Could not resolve package dependencies' "$LOG" || exit 1
  if ((attempt == 3)); then
    echo "Package resolution failed 3 times; giving up." >&2
    exit 1
  fi
  # A partial download can spoil the next attempt. Set the package folders aside for diagnosis, keep compiled products,
  # and stop using the shared cache.
  FAILED_PACKAGES="$(mktemp -d "$DERIVED/failed-packages.XXXXXX")"
  for cache in "$PACKAGES" "$PACKAGE_CACHE"; do
    if [[ -e "$cache" || -L "$cache" ]]; then mv "$cache" "$FAILED_PACKAGES"; fi
  done
  PACKAGE_ARGS=(-derivedDataPath "$DERIVED" -clonedSourcePackagesDirPath "$PACKAGES"
    -packageCachePath "$PACKAGE_CACHE" -disablePackageRepositoryCache)
  echo "Package resolution failed (attempt $attempt of 3); retrying with fresh build-local caches." >&2
  sleep $((attempt * 20))
done

if [[ "$CONFIG" == "Release" ]] && (( ! PERFORMANCE )); then
  # Strip a copy. An unchanged rebuild can remake the dSYM from Xcode's own product, so that must keep its symbols.
  PACKAGED="$DERIVED/Packaged"
  mkdir -p "$PACKAGED"
  rsync -a --delete "$PRODUCTS/Tessera.app" "$PRODUCTS/Tessera.app.dSYM" "$PRODUCTS/tessera.dSYM" "$PACKAGED/"
  APP="$PACKAGED/Tessera.app"
  xcrun strip -no_code_signature_warning "$APP/Contents/MacOS/Tessera" >&2
fi
if [[ "$SPEC" != project.yml ]]; then
  # Sentry is linked into the app. Xcode also copies in its framework, emptied of code, whose signature no longer fits.
  rm -rf "$APP/Contents/Frameworks/Sentry.framework"
  # A tool left by an older private build would let Settings take over the installed Tessera's `tessera` link.
  rm -rf "$APP/Contents/Helpers"
fi
# Sign nested components (Sparkle XPCs/helpers, embedded CLI) inside-out before the outer app bundle.
if [[ "$CONFIG" == "Release" ]]; then
  bash scripts/sign-app.sh "$APP" "$SIGN_ID" --hardened >&2
else
  bash scripts/sign-app.sh "$APP" "$SIGN_ID" >&2
fi
if [[ "$REGISTER_APP" == 1 ]]; then
  # Xcode registers its own product. When a copy was packaged, only the signed copy should answer to the bundle ID.
  if [[ "$APP" != "$PRODUCTS/$NAME.app" ]]; then unregister_app "$PRODUCTS/$NAME.app"; fi
  "$LSREGISTER" -f "$APP" >&2
fi
echo "$APP"
