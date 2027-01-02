#!/usr/bin/env python3
"""Run the reporting fixture against a local server and check every byte it sends. Used by verify-diagnostics.sh."""
import getpass
import gzip
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import platform
import subprocess
import sys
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
    """Each (type, payload) in an envelope: a JSON header line, then an item header line and its payload."""
    _, rest = body.split(b"\n", 1)
    while rest.strip():
        line, rest = rest.split(b"\n", 1)
        header = json.loads(line)
        size = header.get("length")
        payload, rest = (rest[:size], rest[size:].lstrip(b"\n")) if size is not None else rest.partition(b"\n")[::2]
        yield header["type"], json.loads(payload)


def expect(condition, message):
    if not condition:
        raise SystemExit(f"FAIL: {message}")


def main():
    fixture, work = sys.argv[1], Path(sys.argv[2])
    server = ThreadingHTTPServer(("127.0.0.1", 0), Collector)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    dsn = f"http://public@127.0.0.1:{server.server_port}/1"

    def run(step, folder, crashes=False, dsn=dsn):
        received.clear()
        result = subprocess.run([fixture, step, dsn, str(work / folder)], capture_output=True, text=True, timeout=120)
        expect((result.returncode < 0) == crashes, f"{step} ended with {result.returncode}\n{result.stderr[-3000:]}")
        time.sleep(0.5)
        bodies = list(received)
        for body in bodies:
            text = body.decode()
            # Paths count wherever they appear. The account name alone could be part of an ordinary word.
            for private in ("CANARY", str(Path.home()), f"/Users/{getpass.getuser()}", platform.node(), str(work)):
                expect(private not in text, f"{step} sent {private!r}:\n{text[:4000]}")
        sent = [item for body in bodies for item in items(body)]
        for kind, payload in sent:
            if kind in ("event", "transaction", "feedback"):
                expect(payload["user"].get("geo") == {"region": "Not collected"}, f"{step} let Sentry look up where a {kind} came from")
        return sent, bodies

    sent, _ = run("off", "off")
    expect(not sent and not (work / "off").exists(), "reports were sent or stored while turned off")

    sent, bodies = run("report", "main")
    kinds = {kind for kind, _ in sent}
    wanted = {"event", "transaction", "session", "feedback", "log", "trace_metric"}
    expect(wanted <= kinds, f"missing {sorted(wanted - kinds)}; got {sorted(kinds)}")
    expect(all(b'"infer_ip":"auto"' not in body for body in bodies), "asked Sentry to store the IP address")
    events = [payload for kind, payload in sent if kind == "event"]
    saves = [e for e in events if e.get("tags", {}).get("problem") == "settings_save_failed"]
    expect(len(saves) == 1, f"a repeated problem sent {len(saves)} reports")
    expect(saves[0]["tags"]["error_code"] == "513" and saves[0]["tags"]["data_loss"] == "true", "the error's code is missing")
    expect(saves[0]["release"] == "local.tessera.diagnostics-check@0.0.1+1", f"wrong release {saves[0]['release']}")
    planted = [e for e in events if "PLANTED" in json.dumps(e)]
    expect(len(planted) == 1 and planted[0]["contexts"]["device"]["arch"] == "kept", f"expected one planted report: {planted}")
    expect(planted[0]["user"] == {"id": "kept", "geo": {"region": "Not collected"}}, f"wrong user {planted[0]['user']}")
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

    # Logs and metrics wait a few seconds before they go, so these were still here when reports were turned off.
    sent, _ = run("withdraw", "withdraw")
    late = {kind for kind, _ in sent} & {"log", "trace_metric"}
    late |= {"session end" for kind, payload in sent if kind == "session" and payload.get("status") == "exited"}
    expect(not late, f"turning reports off sent {sorted(late)}")

    # Nothing listens here, so every report is still waiting when reports are turned off.
    run("forget", "forget", dsn="http://public@127.0.0.1:9/1")
    left = [str(path) for path in (work / "forget").rglob("*") if path.is_file()]
    expect(not left, f"turning reports off left {left}")
    print("PASS: Reports stay off until allowed, carry crashes, traces, logs, metrics, feedback and release health, "
          "leave out every planted private value and are cleared when turned off.")


main()
