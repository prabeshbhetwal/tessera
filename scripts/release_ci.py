#!/usr/bin/env python3
"""Require the exact release-branch push, lint and both macOS jobs in one successful attempt."""
import argparse
import json
import subprocess
from unittest.mock import patch

REQUIRED_JOBS = ("lint", "test-and-build", "release-build")


def github(path):
    return json.loads(subprocess.check_output(["gh", "api", "--hostname", "github.com", path]))


def verified_attempt(repo, run_id, version, commit):
    path = f"repos/{repo}/actions/runs/{run_id}"
    run = github(path)
    expected = {
        "id": int(run_id), "path": ".github/workflows/ci.yml", "event": "push",
        "status": "completed", "conclusion": "success", "head_branch": f"release/v{version}",
        "head_sha": commit, "head_repository": repo,
    }
    actual = {key: run.get(key) for key in expected}
    actual["head_repository"] = (actual["head_repository"] or {}).get("full_name")
    attempt = run.get("run_attempt")
    if actual != expected or type(attempt) is not int or attempt < 1:
        raise ValueError("expected a successful CI push on release/v" + version + " at " + commit)

    listing = github(f"{path}/attempts/{attempt}/jobs?per_page=100")
    jobs = listing["jobs"]
    if listing["total_count"] != len(jobs):
        raise ValueError("incomplete CI job list")
    for name in REQUIRED_JOBS:
        matching = [job for job in jobs if job["name"] == name]
        if len(matching) != 1 or any(matching[0].get(key) != value for key, value in {
            "run_attempt": attempt, "status": "completed", "conclusion": "success",
        }.items()):
            raise ValueError(f"CI attempt {attempt} needs one successful {name} job")
    return attempt


def self_test():
    repo, run_id, version, commit = "owner/tessera", "1234", "0.2.0-beta.48", "f" * 40
    run = dict(id=1234, run_attempt=2, status="completed", conclusion="success", event="push",
               head_branch=f"release/v{version}", head_sha=commit, head_repository={"full_name": repo},
               path=".github/workflows/ci.yml")
    lint, native, release = [dict(name=name, run_attempt=2, status="completed", conclusion="success")
                             for name in REQUIRED_JOBS]

    def check(metadata=run, jobs=(lint, native, release), total=None, *, accepted=False):
        listing = dict(total_count=len(jobs) if total is None else total, jobs=jobs)
        with patch.object(subprocess, "check_output", side_effect=[json.dumps(metadata), json.dumps(listing)]) as gh:
            try:
                attempt = verified_attempt(repo, run_id, version, commit)
            except ValueError:
                assert not accepted
            else:
                assert accepted and attempt == 2
                assert gh.call_args.args[0][-1].endswith("/attempts/2/jobs?per_page=100")

    check(accepted=True)
    for key, wrong in dict(id=1235, head_sha="0" * 40, head_branch="main",
                           path=".github/workflows/main.yml", event="pull_request",
                           status="in_progress", conclusion="cancelled", run_attempt=None,
                           head_repository={"full_name": "fork/tessera"}).items():
        check(dict(run, **{key: wrong}))
    for conclusion in ("skipped", "cancelled", "failure", None):
        check(jobs=(dict(lint, conclusion=conclusion), native, release))
        check(jobs=(lint, dict(native, conclusion=conclusion), release))
        check(jobs=(lint, native, dict(release, conclusion=conclusion)))
    check(jobs=(native, release))
    check(jobs=(lint, native))
    check(jobs=(lint, native, native, release))
    check(jobs=(lint, native, dict(release, run_attempt=1)))
    check(total=4)
    print("PASS: CI gate rejects wrong provenance and skipped, cancelled, missing or stale required jobs")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--self-test", action="store_true")
    parser.add_argument("provenance", nargs="*", metavar="REPO RUN_ID VERSION COMMIT")
    args = parser.parse_args()
    if args.self_test:
        return self_test()
    if len(args.provenance) != 4:
        parser.error("expected REPO RUN_ID VERSION COMMIT")
    try:
        print(verified_attempt(*args.provenance))
    except (ValueError, TypeError, KeyError, AttributeError, OSError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"release CI: {error}\n")


if __name__ == "__main__":
    main()
