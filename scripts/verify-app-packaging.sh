#!/usr/bin/env bash
# Verify a built app without launching Tessera or querying a running app's socket.
# Pass --universal to assert both arm64 and x86_64 slices in the app and embedded CLI.
set -euo pipefail
REQUIRE_UNIVERSAL=0
if [[ "${1:-}" == "--universal" ]]; then
  REQUIRE_UNIVERSAL=1
  shift
fi
APP="${1:?Usage: bash scripts/verify-app-packaging.sh [--universal] /path/to/Tessera.app}"
CONTENTS="$APP/Contents"
INFO="$CONTENTS/Info.plist"
CLI="$CONTENTS/Helpers/tessera"
fail() { echo "FAIL: $*" >&2; exit 1; }

# Public builds carry no telemetry: no reporting service, no key for one and no address to send to.
if LC_ALL=C /usr/bin/grep -rqaiE 'sentry\.io|SentrySDK|SentryCrash' "$APP"; then FOUND=0; else FOUND=$?; fi
# grep answers 1 only when it read everything and found nothing.
case "$FOUND" in
  0) fail "Telemetry found: this is a private build" ;;
  1) ;;
  *) fail "Couldn't read the whole app to check it for telemetry" ;;
esac
[[ -x "$CONTENTS/MacOS/Tessera" && -x "$CLI" ]] || fail "App or embedded CLI missing"
[[ -d "$CONTENTS/Frameworks/Sparkle.framework" ]] || fail "Sparkle.framework missing from bundle"
[[ -s "$CONTENTS/Resources/Tessera.sdef" && -s "$CONTENTS/Resources/Assets.car" ]] || fail "Bundle resources missing"
[[ -d "$CONTENTS/Resources/Metadata.appintents" ]] || fail "App Intents metadata missing from bundle"
[[ -s "$CONTENTS/Resources/LICENSE" && -s "$CONTENTS/Resources/THIRD-PARTY-NOTICES.md" ]] || fail "Licence files missing from bundle"
/usr/bin/plutil -lint "$INFO"
[[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$INFO")" == com.prabeshbhetwal.Tessera ]] || fail "Wrong bundle identity"
[[ "$(/usr/libexec/PlistBuddy -c 'Print LSUIElement' "$INFO")" == true ]] || fail "Menu bar app flag missing"
[[ "$(/usr/libexec/PlistBuddy -c 'Print LSApplicationCategoryType' "$INFO")" == public.app-category.* ]] || fail "App category missing"
[[ "$(/usr/libexec/PlistBuddy -c 'Print NSAppleScriptEnabled' "$INFO")" == true ]] || fail "AppleScript flag missing"
[[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleURLTypes:0:CFBundleURLSchemes:0' "$INFO")" == tessera ]] || fail "URL scheme missing"
FEED_URL="$(/usr/libexec/PlistBuddy -c 'Print SUFeedURL' "$INFO")"
[[ "$FEED_URL" == https://* ]] || fail "Sparkle feed URL must use HTTPS ($FEED_URL)"
[[ -n "$(/usr/libexec/PlistBuddy -c 'Print SUPublicEDKey' "$INFO")" ]] || fail "Sparkle EdDSA public key missing"
[[ "$(/usr/libexec/PlistBuddy -c 'Print SURequireSignedFeed' "$INFO")" == true &&
   "$(/usr/libexec/PlistBuddy -c 'Print SUVerifyUpdateBeforeExtraction' "$INFO")" == true ]] \
  || fail "Sparkle signed feed and archive pre-verification must both be enabled"

APP_ARCHS="$(/usr/bin/lipo -archs "$CONTENTS/MacOS/Tessera" | tr ' ' '\n' | sort | xargs)"
CLI_ARCHS="$(/usr/bin/lipo -archs "$CLI" | tr ' ' '\n' | sort | xargs)"
[[ "$APP_ARCHS" == "$CLI_ARCHS" ]] || fail "Architecture mismatch between app ($APP_ARCHS) and CLI ($CLI_ARCHS)"
if (( REQUIRE_UNIVERSAL )); then
  [[ "$APP_ARCHS" == "arm64 x86_64" ]] || fail "Release build must be universal (arm64 x86_64), got: $APP_ARCHS"
fi

/usr/bin/codesign --verify --deep --strict "$APP"

HELP="$("$CLI" --help)"
[[ "$HELP" == usage:* ]] || fail "CLI help missing"
VER="$("$CLI" --version)"
EXPECTED="tessera $(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$INFO")"
[[ "$VER" == "$EXPECTED" ]] || fail "CLI --version printed '$VER', expected '$EXPECTED'"
# Installed, the CLI runs through a symlink found on PATH, where argv[0] is only "tessera".
LINKS="$(mktemp -d "${TMPDIR:-/tmp}/tessera-cli-link.XXXXXX")"
trap 'rm -rf "$LINKS"' EXIT
ln -s "$(cd "$(dirname "$CLI")" && pwd -P)/tessera" "$LINKS/tessera"
VER="$(cd / && PATH="$LINKS" tessera --version)"
[[ "$VER" == "$EXPECTED" ]] || fail "CLI --version through a PATH symlink printed '$VER', expected '$EXPECTED'"
if OUTPUT="$("$CLI" 2>&1)"; then fail "Empty CLI invocation succeeded"; else STATUS=$?; fi
[[ "$STATUS" -eq 2 && "$OUTPUT" == usage:* ]] || fail "Empty invocation must return usage exit 2"
if OUTPUT="$("$CLI" not-a-command 2>&1)"; then fail "Unknown CLI command succeeded"; else STATUS=$?; fi
[[ "$STATUS" -eq 2 && "$OUTPUT" == *"unknown command"* ]] || fail "Unknown command must return usage exit 2"
echo "PASS: Built app signature, architectures ($APP_ARCHS), Sparkle metadata, resources and embedded CLI smoke."
