#!/usr/bin/env bash
# Run the actual Coordinator with fixed displays, captured placement and no drawing or event tap.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/core-objects.sh
PRODUCTS_DIR="$(cd "$(dirname "${1:?Pass the isolated Tessera.app from an Xcode build}")" && pwd -P)"
FRAMEWORKS="$PRODUCTS_DIR"
if [[ ! -f "$FRAMEWORKS/Sparkle.framework/Modules/module.modulemap" ]]; then
  FRAMEWORKS="$PRODUCTS_DIR/PackageFrameworks"
fi
[[ -f "$FRAMEWORKS/Sparkle.framework/Modules/module.modulemap" ]]
build_core "${TESSERA_RING_SCRATCH:-$CORE_SCRATCH}" --jobs "${TESSERA_BUILD_JOBS:-2}"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/tessera-ring-coordinator.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
# Substitute I/O boundaries only. Missing seams fail the fixture rather than running real I/O.
python3 - "$WORK/Coordinator.swift" <<'PY'
from pathlib import Path
import sys

source = Path("Tessera/App/Coordinator.swift").read_text()
for old, new in [
    ("let overlay = OverlayController()", "let overlay = RingCoordinatorOverlay()"),
    ("let shortcutReceipt = ShortcutReceipt()", "let shortcutReceipt = RingCoordinatorReceipt()"),
    ("let topology = WindowTopology.system()", "let topology = RingCoordinatorFixture.topology"),
    ("initialTopology: topology)\n        self.displays", "displays: [RingCoordinatorFixture.display], initialTopology: topology)\n        self.displays"),
    ("WindowService(mutationContext:", "WindowService(windowRows: { RingCoordinatorFixture.rows.withLockUnchecked { $0 } }, mutationContext:"),
    ("WindowMutationContext(initialTopology: topology)", "WindowMutationContext(topology: { topology }, workspaces: { [topology.displays[0].key: 1] }, initialTopology: topology)"),
    ("inputGeneration == generation, Permissions.isAccessibilityTrusted", "inputGeneration == generation"),
    ("let frontPID = front?.processIdentifier", "let frontPID: pid_t? = nil"),
    ("[weak self, windows] () -> FrontWindowLookup", "[weak self] () -> FrontWindowLookup"),
    ("let window = await windows.frontmostWindow()", "let window: WindowRef? = RingCoordinatorFixture.window"),
    ("let frame = await windows.frame(of: window)", "let frame: CGRect? = RingCoordinatorFixture.windowFrame"),
    ("await executor.place(target, current: resolved.current, goal: frame, source: .ring)", "RingCoordinatorFixture.place(frame)"),
    ("await run(.tileWindows(display: .cursor), source: .ring)", "await RingCoordinatorFixture.tile()"),
]:
    assert source.count(old) == 1, old
    source = source.replace(old, new)
Path(sys.argv[1]).write_text(source + "\n" + Path("scripts/verify-ring-coordinator.swift").read_text())
PY
files=()
while IFS= read -r file; do
  # Diagnostics needs Sentry, and a check must never send a report.
  case "$file" in */TesseraApp.swift|*/App/Coordinator.swift|Tessera/Diagnostics/*) ;; *) files+=("$file");; esac
done < <(find Tessera -type f -name '*.swift')
xcrun swiftc -parse-as-library -swift-version 6 -whole-module-optimization -j "${TESSERA_BUILD_JOBS:-2}" -I "$MODULES" \
  -F "$FRAMEWORKS" -framework Sparkle -Xlinker -rpath -Xlinker "$FRAMEWORKS" \
  "${files[@]}" "$WORK/Coordinator.swift" "${CORE_OBJECTS[@]}" -o "$WORK/verify-ring-coordinator"
"$WORK/verify-ring-coordinator" "$WORK" "${2:-all}"
