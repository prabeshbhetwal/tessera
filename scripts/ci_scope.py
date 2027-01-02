#!/usr/bin/env python3
"""Decide which macOS jobs a CI run needs, from the files it changes. Prints GitHub Actions outputs.

  native=true|false    core tests, native checks and the Debug app
  release=true|false   the universal Release build

Documentation and the appcast can't change the app, so they need neither. Everything else needs `native`. A pull request
adds `release` only when it touches how the app is built, packaged or released; main, a release branch and a manual run
always build it with `native`. Anything uncertain runs everything: a wrong guess may cost minutes, never a check.

  scripts/ci_scope.py --event push --ref refs/heads/main --base <sha>
  scripts/ci_scope.py --self-test
"""
import argparse
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

NOT_BUILT = re.compile(r"(.*\.md|docs/.*|appcast\.xml)")
BUILD_INPUTS = re.compile(
    r"(\.github/.*|project\.yml|Packages/TesseraCore/Package\.swift|Tessera/Info\.plist|"
    r"scripts/(build-app|sign-app|release|install-xcodegen|upload-symbols|verify-app-packaging|verify-release-(signature|symbols))\.sh|"
    r"scripts/(ci_scope|release_ci|verify-release-launch)\.py|scripts/Tessera\.release\.entitlements|THIRD-PARTY-NOTICES\.md)")


def changed_files(event, base, repo="."):
    """Paths changed since `base`, or None when that can't be known (a new branch, a rewritten history)."""
    if not base or set(base) == {"0"}:
        return None
    # A pull request is compared from where it branched off. Renames count as both of their paths.
    span = f"{base}...HEAD" if event == "pull_request" else f"{base}..HEAD"
    result = subprocess.run(["git", "-C", str(repo), "diff", "--name-only", "--no-renames", "-z", span],
                            capture_output=True)
    if result.returncode != 0:
        print(f"ci_scope: can't compare with {base}; running everything", file=sys.stderr)
        return None
    try:
        return [path for path in result.stdout.decode("utf-8").split("\0") if path]
    except UnicodeDecodeError:  # Git stores a path as bytes, which needn't be text.
        print("ci_scope: a changed path isn't UTF-8; running everything", file=sys.stderr)
        return None


def scope(event, ref, files):
    # A release branch usually points at a commit main has already tested, so it may change nothing at all.
    if event == "workflow_dispatch" or ref.startswith("refs/heads/release/v") or not files:
        return True, True
    native = any(path == "THIRD-PARTY-NOTICES.md" or not NOT_BUILT.fullmatch(path) for path in files)
    if event == "pull_request":
        return native, any(BUILD_INPUTS.fullmatch(path) for path in files)
    return native, native


def self_test():
    main, pull, release = "refs/heads/main", "refs/pull/1/merge", "refs/heads/release/v1.0.0"
    cases = [
        ("pull_request", pull, ["appcast.xml"], (False, False)),
        ("pull_request", pull, ["README.md", "docs/a.png"], (False, False)),
        ("pull_request", pull, ["THIRD-PARTY-NOTICES.md"], (True, True)),
        ("pull_request", pull, ["docs/DESIGN.md", "Tessera/App/AppDelegate.swift"], (True, False)),
        ("pull_request", pull, ["appcast.xml", "scripts/build-app.sh"], (True, True)),
        ("pull_request", pull, ["project.yml"], (True, True)),
        ("pull_request", pull, ["scripts/Tessera.release.entitlements"], (True, True)),
        ("pull_request", pull, ["scripts/release_ci.py", "scripts/verify-release-launch.py"], (True, True)),
        ("pull_request", pull, [".github/workflows/ci.yml"], (True, True)),
        ("pull_request", pull, ["LICENSE"], (True, False)),  # ships in the bundle
        ("pull_request", pull, None, (True, True)),
        ("push", main, ["appcast.xml"], (False, False)),
        ("push", main, ["THIRD-PARTY-NOTICES.md"], (True, True)),
        ("push", main, ["Tessera/App/AppDelegate.swift"], (True, True)),
        ("push", main, None, (True, True)),
        ("push", release, [], (True, True)),
        ("push", release, ["appcast.xml"], (True, True)),
        ("push", release, None, (True, True)),
        ("workflow_dispatch", main, None, (True, True)),
    ]
    for event, ref, files, expected in cases:
        assert scope(event, ref, files) == expected, (event, ref, files, scope(event, ref, files))

    with tempfile.TemporaryDirectory() as folder:
        def git(*arguments):
            return subprocess.run(["git", "-C", folder, "-c", "user.name=t", "-c", "user.email=t@example.invalid",
                                   "-c", "commit.gpgsign=false", *arguments],
                                  check=True, capture_output=True, text=True).stdout.strip()

        def commit(files):
            for name, text in files.items():
                path = Path(folder, name)
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(text)
            git("add", "-A")
            git("commit", "-qm", "x")
            return git("rev-parse", "HEAD")

        git("init", "-q")
        first = commit({"Tessera/a.swift": "let a = 1\n" * 20, "docs/x.md": "x"})
        second = commit({"docs/naïve file.md": "y", "appcast.xml": "<a/>"})
        assert sorted(changed_files("push", first, folder)) == ["appcast.xml", "docs/naïve file.md"]
        assert changed_files("push", second, folder) == []  # a release branch pushed at main's own commit
        assert changed_files("push", "0" * 40, folder) is None and changed_files("push", "", folder) is None
        assert changed_files("push", "1" * 40, folder) is None
        git("mv", "Tessera/a.swift", "docs/a.md")
        git("commit", "-qm", "x")
        assert "Tessera/a.swift" in changed_files("push", second, folder), "a rename hid the source it removed"
        # Main moved on after the pull request branched: its own changes are still the only ones that count.
        git("checkout", "-qb", "topic", first)
        commit({"docs/z.md": "z"})
        assert changed_files("pull_request", second, folder) == ["docs/z.md"]
        # Straight into the index: macOS can't create this file, but Git on Linux can hand it to us.
        blob = git("rev-parse", "HEAD:docs/z.md")
        subprocess.run([b"git", b"-C", os.fsencode(folder), b"update-index", b"--add", b"--cacheinfo",
                        b"100644," + blob.encode() + b",docs/\xff.md"], check=True)
        before = git("rev-parse", "HEAD")
        git("commit", "-qm", "x")
        assert changed_files("push", before, folder) is None, "an undecodable path was classified"
    print("ci_scope self-test passed")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--self-test", action="store_true")
    parser.add_argument("--event", default="")
    parser.add_argument("--ref", default="")
    parser.add_argument("--base", default="")
    options = parser.parse_args()
    if options.self_test:
        return self_test()
    native, release = scope(options.event, options.ref, changed_files(options.event, options.base))
    print(f"native={str(native).lower()}\nrelease={str(release).lower()}")


if __name__ == "__main__":
    main()
