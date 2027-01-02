#!/usr/bin/env python3
"""Check every byte of a private build's reports, sent to a server on this Mac.

  verify-diagnostics.py <fixture> <folder>   the reporting code on its own, crashes included: see verify-diagnostics.sh
  verify-diagnostics.py --app <app>          the app itself, launched with a home folder of its own
"""
import getpass
import gzip
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import platform
import subprocess
import sys
import tempfile
import threading
import time

received = []


class Collector(BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        if self.headers.get("Content-Encoding") == "gzip":
            body = gzip.decompress(body)
        received.append(body)
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b"{}")

    def log_message(self, *_):
        pass


def items(body):
    """Each (type, payload) in an envelope: a JSON header line, then an item header line and its payload.

    The headers come too, as type "header", so that nothing sent goes unread."""
    first, rest = body.split(b"\n", 1)
    yield "header", json.loads(first)
    while rest.strip():
        line, rest = rest.split(b"\n", 1)
        header = json.loads(line)
        yield "header", header
        size = header.get("length")
        payload, rest = (rest[:size], rest[size:].lstrip(b"\n")) if size is not None else rest.partition(b"\n")[::2]
        yield header["type"], json.loads(payload)


def expect(condition, message):
    if not condition:
        raise SystemExit(f"FAIL: {message}")


def check_private(step, bodies, work):
    """Every (type, payload) in `bodies`, once none of them is found to hold anything private."""
    for body in bodies:
        # JSON can write "/" as "\/" and letters as codes, so read what the payloads mean as well as the raw bytes.
        text = "\n".join([body.decode().replace("\\/", "/"), *(json.dumps(payload, ensure_ascii=False) for _, payload in items(body))])
        # Paths count wherever they appear. The account name alone could be part of an ordinary word.
        for private in ("CANARY", str(Path.home()), f"/Users/{getpass.getuser()}", platform.node(), str(work)):
            expect(private not in text, f"{step} sent {private!r}:\n{text[:4000]}")
    sent = [item for body in bodies for item in items(body)]
    for kind, payload in sent:
        if kind in ("event", "transaction"):
            expect(payload["user"].get("geo") == {"region": "Not collected"}, f"{step} let Sentry look up where a {kind} came from")
    return sent


def check_app(app, dsn):
    """Proves the app starts reporting, which the fixture can't: it starts the reporting code itself."""
    name = "Tessera Diagnostics"
    with tempfile.TemporaryDirectory(prefix="tsd-", dir="/private/tmp") as home:
        support = Path(home, "Library/Application Support")
        support.mkdir(parents=True)
        env = {**os.environ, "HOME": home, "CFFIXED_USER_HOME": home, "TESSERA_DIAGNOSTICS_DSN": dsn}
        process = subprocess.Popen([app / "Contents/MacOS" / name], cwd=home, env=env, stdin=subprocess.DEVNULL)
        sent, launches = [], []
        try:
            until = time.monotonic() + 60
            while not launches and time.monotonic() < until and process.poll() is None:
                time.sleep(0.5)
                sent = check_private("the app", list(received), home)
                launches = [payload for kind, payload in sent if kind == "transaction" and payload["transaction"] == "launch"]
            expect(launches, f"the app didn't report its launch (status {process.poll()}); got {[kind for kind, _ in sent]}")
        finally:
            process.kill()
            process.wait(timeout=10)
        expect(launches[0]["release"].startswith("com.prabeshbhetwal.Tessera.Diagnostics@"), f"wrong app {launches[0]['release']}")
        expect(launches[0]["environment"] == "development", f"wrong environment {launches[0]['environment']}")
        expect((support / name).is_dir(), "the app didn't keep settings of its own")
        expect(not (support / "Tessera").exists(), "the app used the installed Tessera's settings folder")
    print("PASS: The private app reports its launch, holds nothing private and keeps to its own settings.")


def main():
    server = ThreadingHTTPServer(("127.0.0.1", 0), Collector)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    dsn = f"http://public@127.0.0.1:{server.server_port}/1"
    if sys.argv[1] == "--app":
        if os.environ.get("RUNNER_ENVIRONMENT") != "github-hosted":
            raise SystemExit("This opens the app's windows: run it only on a disposable GitHub-hosted runner.")
        return check_app(Path(sys.argv[2]), dsn)
    fixture, work = sys.argv[1], Path(sys.argv[2])

    def run(step, folder, crashes=False):
        received.clear()
        result = subprocess.run([fixture, step, dsn, str(work / folder)], capture_output=True, text=True, timeout=120)
        expect(result.returncode < 0 if crashes else result.returncode == 0, f"{step} ended with {result.returncode}\n{result.stderr[-3000:]}")
        time.sleep(0.5)
        bodies = list(received)
        return check_private(step, bodies, work), bodies

    sent, _ = run("off", "off")
    expect(not sent and not (work / "off").exists(), "reports were sent or stored without being started")

    sent, bodies = run("report", "main")
    kinds = {kind for kind, _ in sent}
    wanted = {"event", "transaction", "session", "log", "trace_metric"}
    expect(wanted <= kinds, f"missing {sorted(wanted - kinds)}; got {sorted(kinds)}")
    expect(all(b'"infer_ip":"auto"' not in body for body in bodies), "asked Sentry to store the IP address")
    events = [payload for kind, payload in sent if kind == "event"]
    saves = [e for e in events if e.get("tags", {}).get("problem") == "settings_save_failed"]
    expect(len(saves) == 1, f"a repeated problem sent {len(saves)} reports")
    expect(saves[0]["tags"]["error_code"] == "513" and saves[0]["tags"]["data_loss"] == "true", "the error's code is missing")
    expect(saves[0]["release"] == "local.tessera.diagnostics-check@0.0.1+1", f"wrong release {saves[0]['release']}")
    planted = [e for e in events if e["user"]["id"] == "kept"]
    expect(len(planted) == 1 and planted[0]["contexts"]["device"]["arch"] == "kept", f"expected one planted report: {planted}")
    expect(planted[0]["user"] == {"id": "kept", "geo": {"region": "Not collected"}}, f"wrong user {planted[0]['user']}")
    expect(planted[0]["exception"]["values"][0]["type"] == "Other", "an exception kept the name it was given")
    names = {payload["transaction"] for kind, payload in sent if kind == "transaction"}
    expect(names == {"launch", "command.apply_layout", "ring.snap"}, f"wrong traces {names}")
    for event in events + [payload for kind, payload in sent if kind == "transaction"]:
        expect("culture" not in event.get("contexts", {}), "sent the time zone or region")
        expect("locale" not in event.get("contexts", {}).get("device", {}), "sent the language")
    statuses = [payload.get("status") for kind, payload in sent if kind == "session"]
    expect("ok" in statuses and "exited" in statuses, f"the session didn't start and end: {statuses}")

    run("crash", "main", crashes=True)
    sent, _ = run("relaunch", "main")
    crashes = [payload for kind, payload in sent if kind == "event" and payload.get("level") == "fatal"]
    expect(len(crashes) == 1, f"expected one crash report, got {len(crashes)}")
    expect(crashes[0]["debug_meta"]["images"], "the crash report lists no images, so Sentry can't read it")
    expect(any(crumb.get("message") == "ring.snap" for crumb in crashes[0].get("breadcrumbs", [])),
           "the crash report doesn't say what ran before it")
    statuses = [payload.get("status") for kind, payload in sent if kind == "session"]
    expect("crashed" in statuses, f"the crash didn't count against release health: {statuses}")

    # An exception's name is free text too.
    run("exception", "exception", crashes=True)
    sent, _ = run("relaunch", "exception")
    types = [value["type"] for kind, payload in sent if kind == "event" for value in payload["exception"]["values"]]
    expect(types == ["Other"], f"expected one crash of an unnamed kind, got {types}")

    print("PASS: Reports carry crashes, traces, logs, metrics and release health, and leave out every planted private value.")


main()
