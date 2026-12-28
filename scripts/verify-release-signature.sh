#!/usr/bin/env bash
# Verify the pinned release identity and both architectures' runtime flags and entitlements.
set -euo pipefail
MODE=release
if [[ "${1:-}" == --ad-hoc ]]; then MODE=ad-hoc; shift; fi
APP="${1:?Usage: verify-release-signature.sh [--ad-hoc] /path/to/Tessera.app}"
REQUIREMENT='identifier "com.prabeshbhetwal.Tessera" and certificate leaf = H"b43488046b7b4372b6dff39afd2712f6dd665dbd"'
if [[ "$MODE" == release ]]; then
  /usr/bin/codesign --verify --deep --strict -R "=$REQUIREMENT" "$APP"
else
  /usr/bin/codesign --verify --deep --strict "$APP"
fi

python3 - "$APP" "$MODE" "$REQUIREMENT" <<'PY'
import plistlib
import re
import subprocess
import sys
from pathlib import Path

app = Path(sys.argv[1])
mode, requirement = sys.argv[2:]
sparkle = app / "Contents/Frameworks/Sparkle.framework"
helpers = sparkle / "Versions/B"
targets = [app, app / "Contents/Helpers/tessera", sparkle,
           helpers / "Autoupdate", helpers / "Updater.app",
           helpers / "XPCServices/Downloader.xpc", helpers / "XPCServices/Installer.xpc"]

for target in targets:
    expected = {"com.apple.security.cs.disable-library-validation": True} if target == app else {}
    for arch in ("arm64", "x86_64"):
        args = ["/usr/bin/codesign", "-d", "--arch", arch]
        info = subprocess.check_output(args + ["-vv", "-r-", str(target)], stderr=subprocess.STDOUT).decode()
        flags = re.search(r"\bflags=0x([0-9a-f]+)\(", info)
        if not flags or not int(flags[1], 16) & 0x10000:
            sys.exit(f"{target.name} ({arch}) lacks Hardened Runtime")
        if mode == "ad-hoc" and "Signature=adhoc" not in info.splitlines():
            sys.exit(f"{target.name} ({arch}) is not ad-hoc signed")
        if mode == "release" and target == app and "designated => " + requirement not in info.splitlines():
            sys.exit(f"{target.name} ({arch}) designated requirement changed")
        data = subprocess.run(args + ["--entitlements", "-", "--xml", str(target)],
                              check=True, capture_output=True).stdout
        entitlements = plistlib.loads(data) if data else {}
        if entitlements.keys() != expected.keys() or any(entitlements[key] is not True for key in expected):
            sys.exit(f"{target.name} ({arch}) has unexpected entitlements: {entitlements!r}")
print(f"PASS: {mode} signature, Hardened Runtime and exact entitlement allowlist (arm64 and x86_64)")
PY
