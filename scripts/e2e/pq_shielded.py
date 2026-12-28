"""Fund a disposable NU9 chain for a manual session or the Flutter PQ shielded test."""
import argparse
import json
import os
import re
import socket
import subprocess
import tempfile
import threading
import time
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from urllib.error import URLError
from urllib.request import ProxyHandler, Request, build_opener

ROOT = Path(__file__).resolve().parents[2]
FIXTURE = ROOT / "rust/target/debug/pq-shielded-fixture"
POOLS = ("Sapling", "Orchard", "Ironwood", "Shield", "Unshield")
HTTP = build_opener(ProxyHandler({}))


def free_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


@contextmanager
def service(directory, *args):
    with subprocess.Popen(args, cwd=directory, stdin=subprocess.DEVNULL) as process:
        try:
            yield process
        finally:
            process.terminate()
            try:
                process.wait(timeout=10)
            except subprocess.TimeoutExpired:
                process.kill()


def wait_until_ready(process, probe):
    deadline = time.monotonic() + 180
    last_error = None
    while time.monotonic() < deadline:
        if process.poll() is not None:
            raise RuntimeError(f"{process.args[0]} stopped before it was ready")
        try:
            if probe():
                return
        except (URLError, subprocess.SubprocessError, TimeoutError) as error:
            last_error = error
        time.sleep(0.25)
    raise TimeoutError("Regtest service did not become ready") from last_error


class GenesisPending(Exception):
    """The RPC server started before the node committed block zero."""


class Chain:
    def __init__(self):
        self.port = free_port()
        self.rpc_url = f"http://127.0.0.1:{self.port}"
        self.mined = []

    def rpc(self, method, *params):
        data = json.dumps(dict(jsonrpc="2.0", id=1, method=method, params=params))
        request = Request(self.rpc_url, data.encode(), {"Content-Type": "application/json"})
        with HTTP.open(request, timeout=180) as response:
            reply = json.load(response)
        if reply.get("error"):
            error = reply["error"]
            if (method == "getblockcount" and error.get("code") == -1
                    and error.get("message") == "No blocks in state"):
                raise GenesisPending
            raise RuntimeError(f"{method}: {reply['error']}")
        return reply["result"]

    def ready(self):
        try:
            return self.rpc("getblockcount") == 0
        except GenesisPending:
            return False

    def configure(self, directory):
        faucet = subprocess.check_output([os.environ["PQ_SHIELDED_FUNDER"]], text=True, timeout=30).strip()
        address = subprocess.check_output([FIXTURE, "miner", faucet], text=True, timeout=30).strip()
        template = (ROOT / "scripts/hw-demo/pq-shielded.toml").read_text()
        config = template.replace("PORT", str(self.port)).replace("ADDRESS", address)
        (directory / "node.toml").write_text(config)

    def fund(self):
        for count in (25, 25, 25, 25, 3):
            self.rpc("generate", count)
        reward = self.rpc("getblock", "2", 0)
        _, raw = subprocess.check_output(
            [os.environ["PQ_SHIELDED_FUNDER"], reward], text=True, timeout=180
        ).strip().split()
        funding = self.rpc("sendrawtransaction", raw)
        self.rpc("generate", 1)
        if funding not in self.rpc("getblock", "104", 1)["tx"]:
            raise RuntimeError("Sapling and Orchard funding was not mined")
        # The unified miner starts receiving Ironwood rewards at 110.
        self.rpc("generate", 18)

    def mine(self, pool, txid):
        if len(self.mined) >= len(POOLS) or pool != POOLS[len(self.mined)]:
            raise ValueError("Unexpected transaction order")
        if not re.fullmatch("[0-9a-f]{64}", txid) or txid not in self.rpc("getrawmempool"):
            raise ValueError(f"Missing {pool} submission in the mempool")
        height = 123 + len(self.mined)
        self.rpc("generate", 1)
        if txid not in self.rpc("getblock", str(height), 1)["tx"]:
            raise RuntimeError(f"Missing {pool} transaction in block {height}")
        raw = self.rpc("getrawtransaction", txid, 0)
        self.mined.append((txid, raw))
        return height


def indexed(port, height):
    subprocess.run([
        "grpcurl", "-plaintext", "-max-time", "10", "-d", json.dumps({"height": height}),
        f"127.0.0.1:{port}", "ztreamer.recovery.Recovery/GetRecoveryTreeState",
    ], check=True, timeout=15, capture_output=True)
    return True


def serve(chain, node, indexer, port):
    print(f"PQ shielded Regtest ready on 127.0.0.1:{port}. Press Ctrl-C to stop.", flush=True)
    while node.poll() is None and indexer.poll() is None:
        if chain.rpc("getrawmempool"):
            chain.rpc("generate", 1)
            height = chain.rpc("getblockcount")
            wait_until_ready(indexer, lambda: indexed(port, height))
            print(f"Block {height} indexed. Click Refresh in Vizor.", flush=True)
        time.sleep(1)
    raise RuntimeError("A Regtest service exited")


def run_flutter(chain, indexer, port):
    class MineHandler(BaseHTTPRequestHandler):
        def do_POST(self):
            try:
                if self.path != "/mine":
                    self.send_error(404)
                    return
                data = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                height = chain.mine(data["pool"], data["id"])
                wait_until_ready(indexer, lambda: indexed(port, height))
            except Exception as error:
                self.send_error(500, str(error))
                return
            self.send_response(200)
            self.end_headers()
            self.wfile.write(json.dumps({"mined": data["id"]}).encode())

    with HTTPServer(("127.0.0.1", 0), MineHandler) as server:
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            if os.environ.get("VIZOR_PQ_SHIELDED_HEADLESS") == "1":
                library = FIXTURE.parent / "librust_lib_zcash_wallet.dylib"
                target = [
                    "test/pq_shielded_live.dart",
                    f"--dart-define=VIZOR_PQ_SHIELDED_LIBRARY={library}",
                ]
            else:
                target = ["-d", "macos", "integration_test/regtest_pq_shielded_test.dart"]
            subprocess.run([
                "fvm", "flutter", "test", *target,
                "--dart-define=ZCASH_DEFAULT_NETWORK=regtest",
                f"--dart-define=VIZOR_PQ_SHIELDED_PORT={port}",
                f"--dart-define=ZCASH_E2E_DRIVER_URL=http://127.0.0.1:{server.server_port}",
                "--dart-define=VIZOR_E2E_HIDDEN_WINDOW=" + os.getenv("VIZOR_E2E_HIDDEN_WINDOW", "true"),
            ], cwd=ROOT, env=dict(os.environ, VIZOR_RUST_FEATURES="pq-shielded-demo"),
                timeout=3000, check=True)
        finally:
            server.shutdown()
            thread.join()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--serve", type=int, metavar="PORT",
                        help="Wait for manual submissions on a loopback Ztreamer port")
    args = parser.parse_args()
    if args.serve is not None and not 1 <= args.serve <= 65535:
        parser.error("Port must be between 1 and 65535")
    chain = Chain()
    with tempfile.TemporaryDirectory(prefix="vizor-pq-shielded-") as temp:
        directory = Path(temp)
        chain.configure(directory)
        with service(directory, os.environ["ZAKURAD"], "--config", "node.toml", "start") as node:
            wait_until_ready(node, chain.ready)
            chain.fund()
            port = args.serve or free_port()
            with service(directory, os.environ["ZTREAMERD"], "--remote-rpc", chain.rpc_url,
                         "--grpc-listen", f"127.0.0.1:{port}", "--metrics-listen", "127.0.0.1:0",
                         "--index-dir", "index") as indexer:
                wait_until_ready(indexer, lambda: indexed(port, 122))
                if args.serve:
                    serve(chain, node, indexer, port)
                    return
                run_flutter(chain, indexer, port)
                if len(chain.mined) != len(POOLS):
                    raise RuntimeError("Expected all five mined UI submissions")
                subprocess.run([FIXTURE, "verify", str(port)], text=True, check=True,
                               input=json.dumps(chain.mined), timeout=180)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print("Stopped PQ shielded Regtest.")
