#!/usr/bin/env bash
# CI only: unpack the pinned XcodeGen and print its bin folder. The download is checked against its published digest
# every time, so a cached copy is trusted no more than a fresh one. Locally, `brew install xcodegen` is fine.
#
#   scripts/install-xcodegen.sh <download folder> <install folder>
set -euo pipefail
VERSION=2.49.1
SHA256=85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b
DOWNLOAD="${1:?usage: install-xcodegen.sh <download folder> <install folder>}"
INSTALL="${2:?usage: install-xcodegen.sh <download folder> <install folder>}"
ZIP="$DOWNLOAD/xcodegen-$VERSION.zip"
matches() { [[ -f "$ZIP" ]] && echo "$SHA256  $ZIP" | shasum -a 256 --check --status; }

if ! matches; then
  mkdir -p "$DOWNLOAD"
  curl --fail --silent --show-error --location --retry 3 --max-time 120 --output "$ZIP" \
    "https://github.com/yonaskolb/XcodeGen/releases/download/$VERSION/xcodegen.zip"
  matches || { echo "XcodeGen $VERSION does not match its pinned digest" >&2; exit 1; }
fi
mkdir -p "$INSTALL"
ditto -x -k "$ZIP" "$INSTALL"
BIN="$INSTALL/xcodegen/bin"
[[ "$("$BIN/xcodegen" --version)" == "Version: $VERSION" ]] || { echo "Unexpected XcodeGen in $ZIP" >&2; exit 1; }
echo "$BIN"
