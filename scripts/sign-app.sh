#!/usr/bin/env bash
# Inside-out code signing for Tessera.app (replaces deprecated `codesign --deep`).
# Preserves nested Sparkle 2 XPC/helper bundle signatures cleanly and enables Hardened Runtime +
# secure timestamp automatically when signing with a Developer ID Application certificate.
#
#   scripts/sign-app.sh <path/to/Tessera.app> <identity> [--hardened]
set -euo pipefail

APP="${1:?Usage: scripts/sign-app.sh /path/to/Tessera.app <identity> [--hardened]}"
SIGN_ID="${2:?Usage: scripts/sign-app.sh /path/to/Tessera.app <identity> [--hardened]}"
HARDENED=0
if [[ "${3:-}" == "--hardened" || "$SIGN_ID" == "Developer ID Application"* ]]; then
  HARDENED=1
fi

sign_item() {
  local target="$1"
  shift || true
  local cmd=(/usr/bin/codesign --force --sign "$SIGN_ID")
  if (( HARDENED )); then
    cmd+=(--options runtime --timestamp)
  fi
  if (( $# > 0 )); then
    cmd+=("$@")
  fi
  cmd+=("$target")
  "${cmd[@]}"
}

# 1. Sign nested frameworks inside-out (Sparkle 2 XPC services, Updater.app, Autoupdate, framework).
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
if [[ -d "$SPARKLE" ]]; then
  VERSION_DIR="$SPARKLE/Versions/B"
  [[ -d "$VERSION_DIR" ]] || VERSION_DIR="$SPARKLE/Versions/Current"
  if [[ -d "$VERSION_DIR/XPCServices" ]]; then
    for xpc in "$VERSION_DIR/XPCServices"/*.xpc; do
      [[ -e "$xpc" ]] || continue
      sign_item "$xpc" --preserve-metadata=entitlements
    done
  fi
  if [[ -d "$VERSION_DIR/Updater.app" ]]; then
    sign_item "$VERSION_DIR/Updater.app"
  fi
  if [[ -f "$VERSION_DIR/Autoupdate" ]]; then
    sign_item "$VERSION_DIR/Autoupdate"
  fi
  sign_item "$SPARKLE"
fi

# 2. Sign any standalone dylibs (e.g., Debug preview dylibs in Contents/MacOS or Contents/Frameworks).
for dir in "$APP/Contents/Frameworks" "$APP/Contents/MacOS"; do
  [[ -d "$dir" ]] || continue
  while IFS= read -r -d '' dylib; do
    sign_item "$dylib"
  done < <(find "$dir" -maxdepth 1 -type f -name '*.dylib' -print0)
done

# 3. Sign embedded command-line helper.
CLI="$APP/Contents/Helpers/tessera"
if [[ -f "$CLI" ]]; then
  sign_item "$CLI"
fi

# 4. Sign the outer app bundle last.
sign_item "$APP"
