#!/usr/bin/env python3
"""Launch and quit a hardened Release copy in its own macOS app domain and home."""
import argparse
from contextlib import suppress
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import time
import uuid


LSREGISTER = ("/System/Library/Frameworks/CoreServices.framework/Frameworks/"
              "LaunchServices.framework/Support/lsregister")
QUIT = r"""
ObjC.import("AppKit");
function tempPath(path) { return String(path).replace(/^\/private\/tmp\//, "/tmp/"); }
function run(argv) {
    const app = $.NSRunningApplication.runningApplicationWithProcessIdentifier(Number(argv[0]));
    const id = ObjC.unwrap(app.bundleIdentifier);
    const path = ObjC.unwrap(app.bundleURL.URLByResolvingSymlinksInPath.path);
    if (id !== argv[1] || tempPath(path) !== tempPath(argv[2])) {
        throw Error("PID identifies " + id + " at " + path + ", expected the Release fixture");
    }
    if (!app.terminate) throw Error("The Release fixture refused the quit request");
}
"""


def cleanup_fixture(app, identifier):
    for command in ([LSREGISTER, "-u", app], ["/usr/bin/defaults", "delete", identifier]):
        with suppress(OSError, subprocess.SubprocessError):
            subprocess.run(command, check=False, timeout=5)
    # cfprefsd can leave an empty plist after deleting the domain.
    with suppress(OSError, RuntimeError):
        (Path.home() / "Library/Preferences" / f"{identifier}.plist").unlink(missing_ok=True)


def smoke(source, fixture):
    app = fixture / "Tessera Release Smoke.app"
    subprocess.run(["/usr/bin/ditto", source, app], check=True, timeout=30)
    info = app / "Contents/Info.plist"
    plist = plistlib.loads(info.read_bytes())
    identifier = f"local.tessera.release-smoke.{uuid.uuid4().hex}"
    plist.update(CFBundleIdentifier=identifier, CFBundleName="Tessera Release Smoke",
                 CFBundleDisplayName="Tessera Release Smoke", SUEnableAutomaticChecks=False,
                 SUFeedURL="https://127.0.0.1:1/appcast.xml")
    plist.pop("CFBundleURLTypes", None)
    info.write_bytes(plistlib.dumps(plist))
    # The copy must not advertise the installed app's Shortcuts actions or tessera:// scheme.
    intents = app / "Contents/Resources/Metadata.appintents"
    if intents.is_dir():
        shutil.rmtree(intents)
    subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-", "--identifier", identifier, "--options", "runtime",
                    "--timestamp=none", "--preserve-metadata=entitlements", app], check=True, timeout=30)
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", app], check=True, timeout=15)

    home = fixture / "home"
    support = home / "Library/Application Support/Tessera"
    support.mkdir(parents=True)
    (support / "settings.json").write_text(json.dumps({
        "schemaVersion": 2, "help": {}, "updates": {
            "checkAutomatically": False, "installAutomatically": False, "interval": "weekly", "includeBetas": False,
        },
    }))
    env = {**os.environ, "HOME": str(home), "CFFIXED_USER_HOME": str(home)}
    paths = subprocess.check_output(["xcrun", "swift", "-e", """
        import Foundation
        print(FileManager.default.homeDirectoryForCurrentUser.path)
        print(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!.path)
        """], env=env, text=True, timeout=45).splitlines()
    if [Path(path).resolve() for path in paths] != [home, support.parent]:
        raise RuntimeError("Foundation did not resolve the isolated home and Application Support folder")

    socket = support / "tessera.sock"
    cli = app / "Contents/Helpers/tessera"
    log = fixture / "app.log"
    try:
        with log.open("w") as output:
            process = subprocess.Popen([app / "Contents/MacOS/Tessera"], cwd=home, env=env,
                                       stdin=subprocess.DEVNULL, stdout=output, stderr=subprocess.STDOUT)
            try:
                until = time.monotonic() + 20
                while time.monotonic() < until and process.poll() is None:
                    if socket.is_socket():
                        try:
                            result = subprocess.run([cli, "displays", "--json"], cwd=home, env=env,
                                                    capture_output=True, check=False, timeout=2)
                            if result.returncode == 0 and json.loads(result.stdout)["ok"]:
                                break
                        except subprocess.TimeoutExpired:
                            pass
                    time.sleep(0.2)
                else:
                    raise RuntimeError(f"Release fixture did not answer at its isolated socket (status {process.poll()})")

                mapped = subprocess.check_output(["/usr/sbin/lsof", "-a", "-p", str(process.pid), "-d", "txt", "-Fn"],
                                                 text=True, timeout=5)
                sparkle = app / "Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle"
                libraries = [Path(line[1:]).resolve() for line in mapped.splitlines()
                             if line.startswith("n/") and line.endswith("/Sparkle")]
                if sparkle not in libraries:
                    raise RuntimeError("The running Release fixture didn't map its bundled Sparkle")
                subprocess.run(["/usr/bin/osascript", "-l", "JavaScript", "-e", QUIT,
                                str(process.pid), identifier, str(app)], check=True, timeout=10)
                if process.wait(timeout=10) != 0 or socket.exists():
                    raise RuntimeError("Release fixture failed to exit cleanly and remove its socket")
            finally:
                if process.poll() is None:
                    process.kill()
                    process.wait(timeout=5)
    except Exception:
        print(log.read_text()[-8000:], end="", flush=True)
        raise
    finally:
        cleanup_fixture(app, identifier)
    print("PASS: Hardened Release launched, answered its embedded CLI, mapped Sparkle and quit cleanly")


if __name__ == "__main__":
    if any(os.environ.get(key) != value for key, value in {
        "GITHUB_ACTIONS": "true", "CI": "true", "RUNNER_ENVIRONMENT": "github-hosted",
    }.items()):
        raise SystemExit("Run only on a disposable GitHub-hosted macOS runner.")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    args = parser.parse_args()
    # The Unix socket path needs to fit sockaddr_un (104 bytes on macOS).
    with tempfile.TemporaryDirectory(prefix="tsr-", dir="/private/tmp") as directory:
        smoke(args.app.resolve(strict=True), Path(directory))
