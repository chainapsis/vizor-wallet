#!/usr/bin/env python3
"""Loopback-only driver for the disposable Bonsai native-app acceptance test."""
import argparse
import json
from pathlib import Path
import re
import subprocess
import time
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT = Path(__file__).resolve().parents[2]
WORK = ROOT / "build/bonsai-local"
EVIDENCE = WORK / "evidence"
EVIDENCE.mkdir(parents=True, exist_ok=True)


def rpc(method, params=()):
    body = json.dumps({"jsonrpc": "2.0", "id": "local-qa", "method": method, "params": list(params)}).encode()
    request = urllib.request.Request("http://127.0.0.1:19232", body, {"Content-Type": "application/json"})
    with urllib.request.urlopen(request, timeout=30) as response:
        result = json.load(response)
    if result.get("error"):
        raise RuntimeError(str(result["error"]))
    return result["result"]


def wait_index(height):
    for _ in range(60):
        result = subprocess.run(["grpcurl", "-plaintext", "-max-time", "2", "127.0.0.1:19067",
                                 "cash.z.wallet.sdk.rpc.CompactTxStreamer/GetLatestBlock"],
                                capture_output=True, text=True, check=False)
        if result.returncode == 0 and int(json.loads(result.stdout).get("height", 0)) >= height:
            return
        time.sleep(0.25)
    raise RuntimeError("local index did not catch up")


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        try:
            size = int(self.headers.get("Content-Length", "0"))
            if not 0 <= size <= 20_000_000:
                raise ValueError("request too large")
            body = self.rfile.read(size)
            if self.path.startswith("/capture/"):
                name = self.path.removeprefix("/capture/")
                if not re.fullmatch(r"[a-z0-9-]+", name) or not body.startswith(b"\x89PNG"):
                    raise ValueError("invalid screenshot")
                (EVIDENCE / (name + ".png")).write_bytes(body)
                answer = {"saved": name}
            else:
                data = json.loads(body or b"{}")
                if self.path == "/fund":
                    result = subprocess.run([str(ROOT / "rust/target/debug/examples/bonsai_cross_pool_funder"),
                                             data["address"], str(int(data["amount"]))],
                                            capture_output=True, text=True, timeout=45, check=False)
                    if result.returncode:
                        raise RuntimeError(result.stderr[-2000:])
                    answer = json.loads(result.stdout)
                elif self.path == "/mine":
                    count = int(data["blocks"])
                    if not 1 <= count <= 110:
                        raise ValueError("invalid block count")
                    rpc("generate", [count])
                    height = rpc("getblockcount")
                    wait_index(height)
                    answer = {"height": height}
                elif self.path == "/report":
                    (EVIDENCE / "report.json").write_text(json.dumps(data, indent=2) + "\n")
                    answer = {"saved": True}
                elif self.path == "/status":
                    info = rpc("getblockchaininfo")
                    answer = {"height": info["blocks"], "hash": info["bestblockhash"],
                              "mempool": rpc("getrawmempool")}
                else:
                    raise ValueError("unknown local test action")
            self.reply(200, answer)
        except Exception as error:
            self.reply(500, {"error": str(error)})

    def reply(self, status, payload):
        body = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, message, *args):
        print(message % args, flush=True)


if __name__ == "__main__":
    assert rpc("getblockhash", [0]) == "029f11d80ef9765602235e1bc9727e3eb6ba20839319f761fee920d63401e327"
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=19333)
    args = parser.parse_args()
    ThreadingHTTPServer(("127.0.0.1", args.port), Handler).serve_forever()
