#!/usr/bin/env python3
"""HTTP driver that lets a running Flutter E2E mine and inspect the NU7 regtest chain."""
import argparse
import json
from decimal import Decimal
import subprocess
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import List


def run_command(repo_root: Path, args: List[str], timeout: int, env=None) -> str:
    result = subprocess.run(
        args,
        cwd=repo_root,
        env=env,
        text=True,
        capture_output=True,
        timeout=timeout,
        check=False,
    )
    if result.returncode != 0:
        raise RuntimeError(
            f"{' '.join(args)} failed with {result.returncode}\n"
            f"stdout:\n{result.stdout}\n"
            f"stderr:\n{result.stderr}"
        )
    return result.stdout.strip()


class DriverHandler(BaseHTTPRequestHandler):
    repo_root: Path
    env = None
    activate_through = "NU7"
    gift_funder_db = None
    gift_funder_binary = None
    lightwalletd_url = None

    def run_tool(self, args, timeout):
        return run_command(self.repo_root, args, timeout=timeout, env=self.env)

    # One chain mutation at a time, so each waits for lightwalletd's own tip.
    chain_operation_lock = threading.Lock()

    def rpc(self, method: str, params: str = "[]") -> object:
        output = self.run_tool(["scripts/nu7-regtest/rpc.sh", method, params], timeout=120)
        return json.loads(output)

    def do_GET(self) -> None:
        try:
            if self.path == "/health":
                self.respond(200, {"ok": True})
                return
            if self.path == "/status":
                info = self.rpc("getblockchaininfo")
                upgrades = {
                    upgrade["name"]: upgrade["activationheight"]
                    for upgrade in info.get("upgrades", {}).values()
                }
                height = info["blocks"]
                nu7 = upgrades["NU7"]
                # Keep the height field consumed by the Dart integration helpers.
                self.respond(
                    200,
                    {
                        "zcashdHeight": height,
                        "nu63ActivationHeight": upgrades["NU6.3"],
                        "nu7ActivationHeight": nu7,
                        "ironwoodActive": height >= upgrades["NU6.3"],
                        "nu7Active": height >= nu7,
                        "consensusBranchId": info["consensus"]["chaintip"],
                    },
                )
                return
            if self.path == "/mempool":
                txids = self.rpc("getrawmempool")
                self.respond(200, {"size": len(txids), "txids": txids})
                return
            self.respond(404, {"error": "not found"})
        except Exception as exc:
            self.respond(500, {"error": str(exc)})

    def do_POST(self) -> None:
        try:
            payload = self.read_json()
            if self.path == "/mine":
                blocks = payload.get("blocks", 1)
                if type(blocks) is not int or blocks < 1:
                    raise ValueError("blocks must be a positive integer")
                with self.chain_operation_lock:
                    height = self.run_tool(
                        ["scripts/nu7-regtest/mine.sh", str(blocks)],
                        timeout=240,
                    )
                self.respond(200, {"height": int(height)})
                return
            if self.path == "/activate":
                with self.chain_operation_lock:
                    info = self.rpc("getblockchaininfo")
                    target = next(upgrade["activationheight"]
                                  for upgrade in info["upgrades"].values()
                                  if upgrade["name"] == self.activate_through)
                    if info["blocks"] < target:
                        self.run_tool(["scripts/nu7-regtest/mine.sh", str(target - info["blocks"])],
                                     timeout=600)
                    if self.rpc("getblockcount") != target:
                        raise RuntimeError(f"Expected {self.activate_through} at height {target}")
                self.respond(200, {"ok": True})
                return
            if self.path in ("/lightwalletd/start", "/lightwalletd/stop") and self.env:
                action = self.path.rsplit("/", 1)[1]
                backend = self.env["VIZOR_E2E_BACKEND"]
                command = [action]
                if backend == "zakura" and action == "start":
                    # Docker assigns a new ephemeral port on start. Recreate just
                    # lightwalletd with its original host port and data volume.
                    command = ["up", "-d", "--no-deps", "--force-recreate"]
                with self.chain_operation_lock:
                    self.run_tool(["docker", "compose", "-p", self.env["COMPOSE_PROJECT_NAME"],
                                   "-f", f"docker/regtest/compose.{backend}.yml",
                                   *command, "lightwalletd"], timeout=240)
                    if action == "start":
                        self.run_tool(["bash", "-c",
                                      "source scripts/nu7-regtest/lib.sh; wait_for_lightwalletd_tip"],
                                     timeout=240)
                self.respond(200, {"ok": True})
                return
            if self.path == "/fund-confirmed":
                if not (self.gift_funder_db and self.gift_funder_binary and self.lightwalletd_url):
                    raise ValueError("Gift funding is not configured")
                amount = Decimal(str(payload["amount"])) * 100_000_000
                confirmations = payload["confirmations"]
                if not amount.is_finite() or amount <= 0 or amount != amount.to_integral_value():
                    raise ValueError("Gift amount must be positive with at most 8 decimal places")
                if type(confirmations) is not int or confirmations < 1:
                    raise ValueError("confirmations must be a positive integer")
                with self.chain_operation_lock:
                    output = self.run_tool(
                        [self.gift_funder_binary, "fund", self.gift_funder_db,
                         self.lightwalletd_url,
                         str(payload["address"]), str(int(amount))], timeout=600)
                    txids = json.loads(output)["txids"]
                    if not isinstance(txids, str) or not txids:
                        raise ValueError("Gift funder returned no transaction IDs")
                    self.run_tool(["scripts/nu7-regtest/mine.sh", str(confirmations)], timeout=300)
                self.respond(200, {"txid": txids})
                return
            self.respond(404, {"error": "not found"})
        except Exception as exc:
            self.respond(500, {"error": str(exc)})

    def read_json(self) -> dict:
        length = int(self.headers.get("content-length", "0"))
        raw = self.rfile.read(length) if length else b"{}"
        return json.loads(raw.decode("utf-8"))

    def respond(self, status: int, payload: dict) -> None:
        body = json.dumps(payload).encode("utf-8")
        self.send_response(status)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, format: str, *args: object) -> None:
        print(f"[nu7-driver] {self.address_string()} - {format % args}")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--repo-root", required=True)
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, required=True)
    parser.add_argument("--port-file", type=Path)
    args = parser.parse_args()

    DriverHandler.repo_root = Path(args.repo_root).resolve()
    server = ThreadingHTTPServer((args.host, args.port), DriverHandler)
    if args.port_file:
        # Publish the port only after this process has bound its listening socket.
        pending = args.port_file.with_suffix(".tmp")
        pending.write_text(f"{server.server_port}\n")
        pending.replace(args.port_file)
    print(f"[nu7-driver] listening on http://{args.host}:{server.server_port}")
    server.serve_forever()


if __name__ == "__main__":
    main()
