#!/usr/bin/env bash
# Generate the Xcode project, build Tessera, sign it, print the .app path.
# Build output lives outside the repo: the repo may sit in iCloud Drive, which breaks codesign.
# Diagnostics go to stderr; stdout is only the built app path.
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
DERIVED="${TESSERA_DERIVED_DATA:-$HOME/Library/Caches/tessera-build/dd-main}"
CONFIG="${CONFIGURATION:-Debug}"
LOCAL_ID="Tessera Local Signing"

if [[ -n "${TESSERA_SIGN_IDENTITY:-}" ]]; then
  SIGN_ID="$TESSERA_SIGN_IDENTITY"
elif [[ "$(security find-identity -p codesigning 2>/dev/null || true)" == *"\"$LOCAL_ID\""* ]]; then
  SIGN_ID="$LOCAL_ID"
else
  SIGN_ID="-"
fi

xcodegen generate --quiet >&2

# Resolve packages before building. Keep package repositories and downloaded artifacts in this build's cache.
mkdir -p "$DERIVED"
PACKAGES="$DERIVED/SourcePackages"
PACKAGE_CACHE="$DERIVED/PackageCache"
PACKAGE_ARGS=(-derivedDataPath "$DERIVED" -clonedSourcePackagesDirPath "$PACKAGES"
  -packageCachePath "$PACKAGE_CACHE" -disablePackageRepositoryCache)
for attempt in 1 2 3; do
  if xcodebuild -resolvePackageDependencies -project Tessera.xcodeproj -scheme Tessera \
    "${PACKAGE_ARGS[@]}" -quiet >&2; then
    break
  fi
  if ((attempt == 3)); then
    echo "Package resolution failed 3 times; giving up." >&2
    exit 1
  fi
  # A partial download can spoil a subsequent resolve. Move the failed build-local caches aside for diagnosis.
  FAILED_PACKAGES="$(mktemp -d "$DERIVED/failed-packages.XXXXXX")"
  for cache in "$PACKAGES" "$PACKAGE_CACHE"; do
    if [[ -e "$cache" || -L "$cache" ]]; then mv "$cache" "$FAILED_PACKAGES"; fi
  done
  echo "Package resolution failed (attempt $attempt of 3); retrying with fresh build-local caches." >&2
  sleep $((attempt * 20))
done

# A build number that always increases, so macOS launches this build rather than an older copy with the
# same bundle ID (it picks the highest CFBundleVersion).
BUILD_NUMBER="$(date -u +%Y%m%d.%H%M%S)"
BUILD_SETTINGS=(CURRENT_PROJECT_VERSION="$BUILD_NUMBER")
if [[ -n "${TESSERA_VERSION:-}" ]]; then BUILD_SETTINGS+=(MARKETING_VERSION="$TESSERA_VERSION"); fi
if [[ "$CONFIG" == Release && "${TESSERA_UNIVERSAL_RELEASE:-0}" == 1 ]]; then
  BUILD_SETTINGS+=(-destination "generic/platform=macOS" "ARCHS=x86_64 arm64" ONLY_ACTIVE_ARCH=NO TESSERA_CLI_UNIVERSAL=YES)
fi
xcodebuild -project Tessera.xcodeproj -scheme Tessera -configuration "$CONFIG" \
  "${PACKAGE_ARGS[@]}" build -quiet "${BUILD_SETTINGS[@]}" >&2

APP="$DERIVED/Build/Products/$CONFIG/Tessera.app"
# --deep: re-signs nested code (embedded CLI, debug dylib) with the same identity.
codesign --force --deep -s "$SIGN_ID" "$APP" >&2
if [[ "${TESSERA_REGISTER_APP:-1}" == 1 ]]; then
  # Deliberate local builds can be opened by bundle ID.
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP" >&2
fi
echo "$APP"
