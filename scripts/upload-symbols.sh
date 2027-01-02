#!/usr/bin/env bash
# Send a Release build's dSYMs to Sentry and record the release, so crash reports show function names and line numbers.
# Does nothing without SENTRY_AUTH_TOKEN, an organisation token, which also says which organisation to use.
#
#   scripts/upload-symbols.sh /path/to/Tessera.app [dSYM folder]
set -euo pipefail
APP="${1:?Usage: upload-symbols.sh /path/to/Tessera.app [dSYM folder]}"
SYMBOLS="${2:-$(dirname "$APP")}"
if [[ -z "${SENTRY_AUTH_TOKEN:-}" ]]; then
  echo "::notice::No SENTRY_AUTH_TOKEN, so this release's symbols weren't sent. Its crash reports will show addresses only."
  exit 0
fi
export SENTRY_PROJECT=tessera
VERSION=3.8.4
SHA256=b13d1efc827ba06b202e539c44e3ba3633b9b3f028e415de3392f320225ed91b

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
CLI="$WORK/sentry-cli"
curl --fail --silent --show-error --location --retry 3 --output "$CLI" \
  "https://github.com/getsentry/sentry-cli/releases/download/$VERSION/sentry-cli-Darwin-universal"
echo "$SHA256  $CLI" | shasum -a 256 --check --quiet
chmod +x "$CLI"

"$CLI" debug-files upload --wait-for 120 "$SYMBOLS/Tessera.app.dSYM" "$SYMBOLS/tessera.dSYM"
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Contents/Info.plist"; }
# The name the app reports itself as.
RELEASE="$(plist CFBundleIdentifier)@$(plist CFBundleShortVersionString)+$(plist CFBundleVersion)"
"$CLI" releases new "$RELEASE"
"$CLI" releases finalize "$RELEASE"
echo "Sent symbols for $RELEASE"
