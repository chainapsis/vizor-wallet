#!/usr/bin/env python3
"""HTTP driver for one NU8 boundary chain lane.

App scenarios reach the chain only through this API, so one scenario runs on the
Linux desktop, the Android emulator (through `adb reverse`) and the iOS simulator.
Endpoint names follow Adam's bonsai driver where they overlap (/health, /profile,
/status, /mine, /record).

  scripts/nu8-regtest/driver.py --port 23088 [--app-lightwalletd-url URL] [--results DIR]

The lane comes from NU8_REGTEST_LANE and the heights from the lane's pinned file.

GET  /health                      {ok}
GET  /profile                     {name, lane, nu63, nu7, nu8, lightwalletdUrl, appLightwalletdUrl}
GET  /status                      status.sh output: tip, node branch, GetLightdInfo fields
GET  /records                     {records}: every record this driver wrote
POST /mine      {blocks}          {height}
POST /mine-to   {height}          {height}
POST /fund-coinbase {address, blocks, maturity}   {message, height}   works before and after NU8
POST /fund      {address, zatoshi, confirmations} {txid, height}      PQ or transparent, after NU8
POST /record    {property, status, evidence}      appends to results.jsonl
"""

import argparse
import json
import os
import subprocess
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPTS = ROOT / "scripts" / "nu8-regtest"
LOCK = threading.Lock()


def run(script, *args):
    result = subprocess.run(
        [str(SCRIPTS / script), *map(str, args)],
        cwd=ROOT,
        capture_output=True,
        text=True,
        timeout=900,
    )
    if result.returncode != 0:
        raise RuntimeError(f"{script} failed: {result.stderr.strip() or result.stdout.strip()}")
    return result.stdout.strip()


def lane():
    return int(os.environ.get("NU8_REGTEST_LANE", "0"))


def lane_dir():
    return Path(os.environ.get("NU8_REGTEST_DIR", ROOT / ".nu8-regtest" / f"lane-{lane()}"))


def pinned_heights():
    nu63, nu7, nu8 = (lane_dir() / "activation-heights").read_text().split()
    return int(nu63), int(nu7), int(nu8)


def lightwalletd_port():
    """The port up.sh pinned for this lane, else the lib.sh default."""
    if "NU8_REGTEST_LIGHTWALLETD_PORT" in os.environ:
        return int(os.environ["NU8_REGTEST_LIGHTWALLETD_PORT"])
    try:
        for line in (lane_dir() / "ports").read_text().splitlines():
            key, _, value = line.partition("=")
            if key == "NU8_REGTEST_LIGHTWALLETD_PORT":
                return int(value)
    except FileNotFoundError:
        pass
    return 23067 + 100 * lane()


class Handler(BaseHTTPRequestHandler):
    server_version = "nu8-driver/1"

    def log_message(self, fmt, *args):
        print(f"{time.strftime('%H:%M:%S')} {self.command} {self.path} {fmt % args}", flush=True)

    def reply(self, code, body):
        data = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def body(self):
        if "chunked" in (self.headers.get("transfer-encoding") or "").lower():
            data = b""
            while True:
                size = int(self.rfile.readline().strip().split(b";")[0], 16)
                if size == 0:
                    self.rfile.readline()
                    break
                data += self.rfile.read(size)
                self.rfile.readline()
        else:
            data = self.rfile.read(int(self.headers.get("content-length") or 0))
        return json.loads(data or b"{}")

    def handle_route(self, routes):
        path = self.path.split("?", 1)[0]
        handler = routes.get(path)
        if handler is None:
            return self.reply(404, {"error": f"no route {path}"})
        try:
            self.reply(200, handler())
        except Exception as error:  # report every failure to the scenario
            self.reply(500, {"error": str(error)})

    def do_GET(self):
        self.handle_route({
            "/health": lambda: {"ok": True},
            "/profile": self.profile,
            "/status": lambda: json.loads(run("status.sh")),
            "/records": self.records,
        })

    def do_POST(self):
        body = self.body()
        self.handle_route({
            "/mine": lambda: self.mutate("mine.sh", int(body.get("blocks", 1))),
            "/mine-to": lambda: self.mutate("mine-to.sh", int(body["height"])),
            "/fund-coinbase": lambda: self.fund_coinbase(body),
            "/fund": lambda: self.fund(body),
            "/record": lambda: self.record(body),
        })

    def profile(self):
        nu63, nu7, nu8 = pinned_heights()
        url = f"http://127.0.0.1:{lightwalletd_port()}"
        return {
            "name": "nu8-boundary",
            "lane": lane(),
            "nu63": nu63,
            "nu7": nu7,
            "nu8": nu8,
            "lightwalletdUrl": url,
            "appLightwalletdUrl": self.server.app_lightwalletd_url or url,
        }

    def mutate(self, script, arg):
        with LOCK:
            return {"height": int(run(script, arg))}

    def fund_coinbase(self, body):
        with LOCK:
            message = run("fund-coinbase.sh", body["address"], int(body.get("blocks", 1)),
                          int(body.get("maturity", 100)))
            return {"message": message, "height": int(run("mine.sh", 0))}

    def fund(self, body):
        with LOCK:
            txid = run("fund.sh", body["address"], int(body["zatoshi"]),
                       int(body.get("confirmations", 1)))
            return {"txid": txid, "height": int(run("mine.sh", 0))}

    def records(self):
        """Every record this driver wrote, so a later phase can compare with an earlier one."""
        with LOCK:
            if not self.server.results.exists():
                return {"records": []}
            lines = self.server.results.read_text().splitlines()
        return {"records": [json.loads(line) for line in lines if line.strip()]}

    def record(self, body):
        record = {"time": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), "lane": lane(), **body}
        with LOCK:
            self.server.results.parent.mkdir(parents=True, exist_ok=True)
            with self.server.results.open("a") as out:
                out.write(json.dumps(record) + "\n")
        return {"ok": True}


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--port", type=int, default=23088 + 100 * lane())
    parser.add_argument("--app-lightwalletd-url", help="URL the app should use, if not the host's")
    parser.add_argument("--results", type=Path, default=ROOT / ".e2e-lanes" / "results")
    args = parser.parse_args()
    server = ThreadingHTTPServer(("127.0.0.1", args.port), Handler)
    server.app_lightwalletd_url = args.app_lightwalletd_url
    server.results = args.results / "results.jsonl"
    print(f"nu8 driver for lane {lane()} on http://127.0.0.1:{args.port}", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
