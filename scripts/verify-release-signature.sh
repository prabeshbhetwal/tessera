#!/usr/bin/env bash
# Verify the pinned release identity and both architectures' runtime flags and entitlements.
set -euo pipefail
MODE=release
if [[ "${1:-}" == --ad-hoc ]]; then MODE=ad-hoc; shift; fi
APP="${1:?Usage: verify-release-signature.sh [--ad-hoc] /path/to/Tessera.app}"
source "$(dirname "$0")/signing-policy.sh"
REQUIREMENT="identifier \"com.prabeshbhetwal.Tessera\" and certificate leaf = H\"$TESSERA_RELEASE_LEAF\""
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
main = app / "Contents/MacOS/Tessera"
leaf = requirement.split(" and ", 1)[1]
targets = []
for path in sorted(app.rglob("*")):
    if path.is_symlink() or not path.is_file():
        continue
    kind = subprocess.check_output(["/usr/bin/file", "-b", str(path)], text=True)
    if kind.startswith("Mach-O"):
        targets.append(path)
if main not in targets or app / "Contents/Helpers/tessera" not in targets:
    sys.exit("Missing app or CLI executable")

for target in targets:
    expected = {"com.apple.security.cs.disable-library-validation": True} if target == main else {}
    for arch in ("arm64", "x86_64"):
        args = ["/usr/bin/codesign", "-d", "--arch", arch]
        info = subprocess.check_output(args + ["-vv", "-r-", str(target)], stderr=subprocess.STDOUT).decode()
        flags = re.search(r"(?m)^CodeDirectory [^\n]*\bflags=0x([0-9a-f]+)\(", info)
        if not flags or not int(flags[1], 16) & 0x10000:
            sys.exit(f"{target.name} ({arch}) lacks Hardened Runtime")
        adhoc = bool(int(flags[1], 16) & 0x2)
        if adhoc != (mode == "ad-hoc"):
            sys.exit(f"{target.name} ({arch}) has the wrong signing mode for {mode}")
        if mode == "release":
            subprocess.run(["/usr/bin/codesign", "--verify", "--strict", "--arch", arch, "-R", "=" + leaf, str(target)],
                           check=True)
            if target == main and "designated => " + requirement not in info.splitlines():
                sys.exit(f"{target.name} ({arch}) designated requirement changed")
        data = subprocess.run(args + ["--entitlements", "-", "--xml", str(target)],
                              check=True, capture_output=True).stdout
        entitlements = plistlib.loads(data) if data else {}
        if entitlements.keys() != expected.keys() or any(entitlements[key] is not True for key in expected):
            sys.exit(f"{target.name} ({arch}) has unexpected entitlements: {entitlements!r}")
print(f"PASS: {mode} signature, Hardened Runtime and entitlement policy on {len(targets)} Mach-O files (arm64 and x86_64)")
PY
