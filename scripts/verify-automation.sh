#!/usr/bin/env bash
# Exercise the production CLI socket with an isolated executor; never move desktop windows.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/core-objects.sh
SCRATCH="${TESSERA_AUTOMATION_SCRATCH:-$CORE_SCRATCH}"
build_core "$SCRATCH" --jobs 2
xcrun swift build --product tessera --jobs 2 --package-path Packages/TesseraCore --scratch-path "$SCRATCH"
xcrun swiftc -parse-as-library -swift-version 6 -I "$MODULES" \
  Tessera/App/CommandBridge.swift Tessera/App/CommandCommit.swift \
  Tessera/Automation/{SocketServer,SocketEndpoint,SocketConnections,CLIInstaller}.swift \
  scripts/verify-automation{,-limits,-cli}.swift "${CORE_OBJECTS[@]}" \
  -o "$SCRATCH/verify-automation"
# TESSERA_PREVIOUS_CLI: a CLI from an earlier release, to check that it still works with this server.
"$SCRATCH/verify-automation" "$PRODUCTS/tessera" ${TESSERA_PREVIOUS_CLI:+"$TESSERA_PREVIOUS_CLI"}
