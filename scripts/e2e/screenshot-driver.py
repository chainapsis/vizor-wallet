#!/usr/bin/env python3
"""Host-side capture endpoint for the mobile screenshot tour.

The in-app tour test POSTs {"name": "..."} to /screenshot and this
driver runs `xcrun simctl io <udid> screenshot` into the output dir.
"""
import argparse
import json
import os
import re
import signal
import subprocess
import threading
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

from e2e_fast_runner import build_funder, dedicated_ios_simulator, _quiet_prefix, _base_env
from e2e_scenarios import FIRST_ACCOUNT_UA
from regtest_chain import BACKENDS, ROOT, DualBackendFunder, chain

TOURS = {
    "screenshot-tour": ("regtest_mobile_screenshot_tour_test.dart", "screens"),
    "send-screenshots": ("regtest_mobile_send_screenshot_test.dart", "send-screens"),
}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):  # noqa: N802
        print(f"[screenshot-driver] {fmt % args}", flush=True)

    def _respond(self, status, payload):
        body = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):  # noqa: N802
        if self.path == "/health":
            self._respond(200, {"ok": True})
            return
        self._respond(404, {"error": "not found"})

    def do_POST(self):  # noqa: N802
        if self.path != "/screenshot":
            self._respond(404, {"error": "not found"})
            return
        length = int(self.headers.get("Content-Length", "0"))
        try:
            payload = json.loads(self.rfile.read(length) or b"{}")
            name = re.sub(r"[^a-zA-Z0-9_-]", "_", str(payload.get("name", "")))
            if not name:
                raise ValueError("missing name")
            out = self.server.out_dir / f"{name}.png"
            subprocess.run(
                ["xcrun", "simctl", "io", self.server.udid, "screenshot", str(out)],
                check=True,
                capture_output=True,
                timeout=30,
            )
            print(f"[screenshot-driver] captured {out}", flush=True)
            self._respond(200, {"ok": True, "path": str(out)})
        except Exception as e:  # noqa: BLE001
            self._respond(500, {"error": str(e)})


def capture(args, backend, udid, funder, out_dir):
    test, _ = TOURS[args.tour]
    project = f"vizor-{uuid.uuid4().hex}-1"
    log_dir = ROOT / ".regtest-logs" / project
    log_dir.mkdir(parents=True)
    out_dir.mkdir(parents=True, exist_ok=True)
    with chain(backend, log_dir, project=project) as ep:
        driver = DualBackendFunder(ep, funder)
        driver.fund_confirmed_zatoshi(FIRST_ACCOUNT_UA, 125_000_000, args.confirmations)
        with ThreadingHTTPServer(("127.0.0.1", args.port), Handler) as server:
            server.udid = udid
            server.out_dir = out_dir
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                subprocess.run([
                    *_quiet_prefix(args.quiet), "fvm", "flutter", "test",
                    f"integration_test/{test}", "-d", udid,
                    "--dart-define=VIZOR_FORM_FACTOR=mobile",
                    "--dart-define=ZCASH_DEFAULT_NETWORK=regtest",
                    f"--dart-define=ZCASH_E2E_LIGHTWALLETD_URL=http://127.0.0.1:{driver.lwd_port}",
                    f"--dart-define=ZCASH_REGTEST_IRONWOOD_ACTIVATION_HEIGHT={ep['VIZOR_E2E_NU63']}",
                    f"--dart-define=ZCASH_REGTEST_NU7_ACTIVATION_HEIGHT={ep['VIZOR_E2E_NU7']}",
                    f"--dart-define=ZCASH_E2E_SCREENSHOT_DRIVER_URL=http://127.0.0.1:{server.server_port}",
                ], cwd=ROOT, env=_base_env(args.quiet), check=True)
            finally:
                server.shutdown()
                thread.join()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("tour", choices=TOURS)
    parser.add_argument("--udid", "--ios-udid", default=os.getenv("SIMULATOR_UDID"))
    parser.add_argument("--out-dir", type=Path, default=os.getenv("E2E_SCREENSHOT_DIR"))
    parser.add_argument("--port", type=int, default=os.getenv("E2E_SCREENSHOT_PORT", "39070"))
    parser.add_argument("--confirmations", type=int, default=os.getenv("E2E_CONFIRMING_BLOCKS", "10"))
    parser.add_argument("--backends", default=os.getenv("E2E_BACKENDS", "zakura"))
    parser.add_argument("--quiet", action="store_true", default=os.getenv("VIZOR_E2E_QUIET") == "1")
    args = parser.parse_args()
    names = list(dict.fromkeys(b.strip() for b in args.backends.split(",")))
    if not all(name in BACKENDS for name in names) or args.confirmations < 1:
        parser.error("expected zakura and/or zebra and positive confirmations")
    out = args.out_dir or ROOT / ".regtest-logs" / TOURS[args.tour][1]
    funder, _ = build_funder(quiet=args.quiet)
    with dedicated_ios_simulator(lane=0, explicit_udid=args.udid) as udid:
        for name in names:
            capture(args, BACKENDS[name], udid, funder, out / name if len(names) > 1 else out)


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, signal.default_int_handler)
    main()
