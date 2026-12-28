#!/usr/bin/env python3
"""Check the Sparkle appcast with the app's public key and OpenSSL on Linux CI."""
import base64
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile


def main():
    root = Path(__file__).resolve().parent.parent
    public_key = plistlib.loads((root / "Tessera/Info.plist").read_bytes())["SUPublicEDKey"]
    project_key = re.search(r"(?m)^\s+SUPublicEDKey: (\S+)$", (root / "project.yml").read_text())
    if not project_key or project_key[1] != public_key:
        raise ValueError("SUPublicEDKey differs between project.yml and Tessera/Info.plist")

    # Sparkle 2.10.1's sign_update appends this trailer to the signed bytes.
    payload, marker, trailer = (root / "appcast.xml").read_bytes().rpartition(b"<!-- sparkle-signatures:\n")
    fields = re.fullmatch(rb"edSignature: ([A-Za-z0-9+/=]+)\nlength: ([0-9]+)\n-->\n", trailer)
    if not marker or not fields or not payload or int(fields[2]) != len(payload):
        raise ValueError("missing or invalid Sparkle appcast signature trailer")
    key = base64.b64decode(public_key, validate=True)
    signature = base64.b64decode(fields[1], validate=True)
    if len(key) != 32 or len(signature) != 64:
        raise ValueError("invalid Ed25519 public key or signature size")

    with tempfile.TemporaryDirectory() as folder:
        public, sig, data = (Path(folder) / name for name in ("key.der", "signature", "payload"))
        # RFC 8410 SubjectPublicKeyInfo for an Ed25519 key.
        public.write_bytes(bytes.fromhex("302a300506032b6570032100") + key)
        sig.write_bytes(signature)
        command = ["openssl", "pkeyutl", "-verify", "-pubin", "-keyform", "DER", "-inkey", public,
                   "-rawin", "-in", data, "-sigfile", sig]
        data.write_bytes(payload)
        subprocess.run(command, check=True)
        data.write_bytes(bytes([payload[0] ^ 1]) + payload[1:])
        if subprocess.run(command, capture_output=True).returncode != 1:
            raise ValueError("one-byte appcast change did not fail signature verification")
    print("PASS: Sparkle appcast signature verified; a one-byte change was rejected")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, KeyError, OSError, subprocess.CalledProcessError) as error:
        raise SystemExit(f"Appcast signature: {error}") from error
