#!/usr/bin/env bash
# Render production Ring layers without Accessibility or desktop window changes.
# verify-ring-rendering.sh [new png] [existing folder for sample preview pictures]
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/core-objects.sh
SCRATCH="${TESSERA_RING_SCRATCH:-$CORE_SCRATCH}"
OUTPUT="${1:-/tmp/tessera-ring-$(date +%Y%m%d-%H%M%S).png}"
if [[ -e "$OUTPUT" ]]; then
  echo "Output already exists; choose a new filename: $OUTPUT" >&2
  exit 1
fi
build_core "$SCRATCH"
xcrun swiftc -parse-as-library -swift-version 6 -I "$MODULES" \
  Tessera/Overlay/HexColor.swift Tessera/Overlay/RingLayer.swift Tessera/Overlay/RingLayer+Paths.swift \
  Tessera/Overlay/RingGeometry.swift Tessera/Overlay/RingHubLayer.swift Tessera/Overlay/RingMotion.swift \
  Tessera/UI/RingDiagram.swift \
  Tessera/Overlay/OverlayController.swift Tessera/Overlay/OverlayController+Grid.swift Tessera/Overlay/VoiceOverAnnouncement.swift \
  Tessera/Overlay/RingCaptionLayer.swift Tessera/Overlay/PreviewLayer.swift scripts/verify-ring-rendering.swift scripts/verify-preview-rendering.swift scripts/verify-drag-rendering.swift \
  "${CORE_OBJECTS[@]}" -o "$SCRATCH/verify-ring-rendering"
"$SCRATCH/verify-ring-rendering" "$OUTPUT" "${@:2}"
