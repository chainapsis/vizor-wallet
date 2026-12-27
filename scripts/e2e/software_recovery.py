"""Start an ephemeral NU9 chain, run the real Flutter demo, then restore the recipient."""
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
FIXTURE = ROOT / "rust/target/debug/recovery-fixture"
POOLS = ("Sapling", "Orchard", "Ironwood")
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
            raise RuntimeError(f"{method}: {reply['error']}")
        return reply["result"]

    def configure(self, directory):
        faucet = subprocess.check_output([os.environ["RECOVERY_FUNDER"]], text=True, timeout=30).strip()
        address = subprocess.check_output([FIXTURE, "miner", faucet], text=True, timeout=30).strip()
        template = (ROOT / "scripts/hw-demo/recovery.toml").read_text()
        config = template.replace("PORT", str(self.port)).replace("ADDRESS", address)
        (directory / "node.toml").write_text(config)

    def fund(self):
        for count in (25, 25, 25, 25, 3):
            self.rpc("generate", count)
        reward = self.rpc("getblock", "2", 0)
        _, raw = subprocess.check_output(
            [os.environ["RECOVERY_FUNDER"], reward], text=True, timeout=180
        ).strip().split()
        funding = self.rpc("sendrawtransaction", raw)
        self.rpc("generate", 1)
        if funding not in self.rpc("getblock", "104", 1)["tx"]:
            raise RuntimeError("Sapling and Orchard funding was not mined")
        # The unified miner starts receiving Ironwood rewards at 110.
        self.rpc("generate", 18)

    def mine(self, pool, txid):
        if len(self.mined) >= 3 or pool != POOLS[len(self.mined)]:
            raise ValueError("Wrong recovery order")
        if not re.fullmatch("[0-9a-f]{64}", txid) or txid not in self.rpc("getrawmempool"):
            raise ValueError(f"Missing {pool} submission in the mempool")
        height = 123 + len(self.mined)
        self.rpc("generate", 1)
        if txid not in self.rpc("getblock", str(height), 1)["tx"]:
            raise RuntimeError(f"Missing {pool} recovery in block {height}")
        raw = self.rpc("getrawtransaction", txid, 0)
        self.mined.append((txid, raw))
        return height


def indexed(port, height):
    subprocess.run([
        "grpcurl", "-plaintext", "-max-time", "10", "-d", json.dumps({"height": height}),
        f"127.0.0.1:{port}", "ztreamer.recovery.Recovery/GetRecoveryTreeState",
    ], check=True, timeout=15, capture_output=True)
    return True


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
            if os.environ.get("VIZOR_RECOVERY_HEADLESS") == "1":
                library = FIXTURE.parent / "librust_lib_zcash_wallet.dylib"
                target = [
                    "test/software_recovery_live.dart",
                    f"--dart-define=VIZOR_RECOVERY_LIBRARY={library}",
                ]
            else:
                target = ["-d", "macos", "integration_test/regtest_software_recovery_test.dart"]
            subprocess.run([
                "fvm", "flutter", "test", *target,
                "--dart-define=ZCASH_DEFAULT_NETWORK=regtest",
                f"--dart-define=VIZOR_RECOVERY_PORT={port}",
                f"--dart-define=ZCASH_E2E_DRIVER_URL=http://127.0.0.1:{server.server_port}",
                "--dart-define=VIZOR_E2E_HIDDEN_WINDOW=" + os.getenv("VIZOR_E2E_HIDDEN_WINDOW", "true"),
            ], cwd=ROOT, env=dict(os.environ, VIZOR_RUST_FEATURES="recovery-demo"),
                timeout=3000, check=True)
        finally:
            server.shutdown()
            thread.join()


def main():
    chain = Chain()
    with tempfile.TemporaryDirectory(prefix="vizor-recovery-") as temp:
        directory = Path(temp)
        chain.configure(directory)
        with service(directory, os.environ["ZAKURAD"], "--config", "node.toml", "start") as node:
            wait_until_ready(node, lambda: chain.rpc("getblockcount") == 0)
            chain.fund()
            port = free_port()
            with service(directory, os.environ["ZTREAMERD"], "--remote-rpc", chain.rpc_url,
                         "--grpc-listen", f"127.0.0.1:{port}", "--metrics-listen", "127.0.0.1:0",
                         "--index-dir", "index") as indexer:
                wait_until_ready(indexer, lambda: indexed(port, 122))
                run_flutter(chain, indexer, port)
                if len(chain.mined) != len(POOLS):
                    raise RuntimeError("Expected three mined UI submissions")
                subprocess.run([FIXTURE, "verify", str(port)], text=True, check=True,
                               input=json.dumps(chain.mined), timeout=180)


if __name__ == "__main__":
    main()
