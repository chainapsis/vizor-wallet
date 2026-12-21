"""One private Compose project per case with dual-backend (Zakura + Zebra) support.

Supports per-phase timing instrumentation so chain startup, bootstrap mining,
lightwalletd catch-up, funding, and teardown costs can be profiled cleanly.
"""

from __future__ import annotations

import base64
from contextlib import contextmanager
import json
import os
from pathlib import Path
import subprocess
import sys
import time
from urllib.request import Request, urlopen

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent


def rpc(port, method, *params):
    body = json.dumps(dict(jsonrpc="2.0", id=1, method=method, params=params)).encode()
    req = Request(
        f"http://127.0.0.1:{int(port)}", body, {"Content-Type": "application/json"}
    )
    with urlopen(req, timeout=120) as response:
        reply = json.load(response)
    # A node can accept RPC requests before it commits the genesis block.
    if method == "getblockcount" and reply.get("error") == {
        "code": -1,
        "message": "No blocks in state",
    }:
        raise BlockingIOError("waiting for genesis")
    if reply.get("error"):
        raise RuntimeError(f"{method}: {reply['error']}")
    return reply["result"]


def wait_for(check, description):
    deadline = time.monotonic() + 120
    while True:
        try:
            if check():
                return
            reason = "not ready"
        except (OSError, subprocess.CalledProcessError) as error:
            reason = str(error)
        if time.monotonic() >= deadline:
            raise TimeoutError(f"{description}: {reason}")
        time.sleep(0.4)


def wait_synced(port, lwd):
    tip = rpc(port, "getbestblockhash")
    height = rpc(port, "getblockcount")

    def synced():
        result = subprocess.run(
            [
                "grpcurl",
                "-plaintext",
                "-import-path",
                str(ROOT / "protos"),
                "-proto",
                "service.proto",
                "-d",
                "{}",
                f"127.0.0.1:{int(lwd)}",
                "cash.z.wallet.sdk.rpc.CompactTxStreamer/GetLatestBlock",
            ],
            capture_output=True,
            check=True,
            timeout=10,
        )
        block = json.loads(result.stdout)
        raw = base64.b64decode(block.get("hash", ""))
        return int(block.get("height", 0)) == height and tip in (
            raw.hex(),
            raw[::-1].hex(),
        )

    wait_for(synced, f"lightwalletd at {height} ({tip})")


def fund_exact(port, funder, source, address, amount):
    """Spend one mature, post-NU6.3 miner output and confirm the payment."""
    height = rpc(port, "getblockcount")
    block = rpc(port, "getblock", rpc(port, "getblockhash", source), 2)
    raw = subprocess.check_output(
        [funder, address, str(amount), str(source), str(height + 1)],
        input=block["tx"][0]["hex"],
        text=True,
        timeout=120,
    )
    txid = rpc(port, "sendrawtransaction", raw.strip())
    blocks = rpc(port, "generate", 10)
    if txid not in rpc(port, "getblock", blocks[0], 1)["tx"]:
        raise RuntimeError("funding payment was not mined")
    return txid


def fund_payments(endpoints, funder, payments, *, timings: dict[str, float] | None = None):
    t0 = time.monotonic()
    port = endpoints["VIZOR_E2E_RPC_PORT"]
    height = rpc(port, "getblockcount")
    if endpoints["VIZOR_E2E_BACKEND"] == "zebra":
        # Zebra's filler blocks pay a different key. Mine to the same
        # public test key configured in zakura.toml, then mature the outputs.
        rpc(
            port,
            "generatetoaddress",
            len(payments),
            "tmLomwDqZSUb1Mvsfpjtmt4cLBA7c9tGssX",
        )
        rpc(port, "generate", 100)
        source = height + 1
    else:
        source = height - 100
    for index, (address, amount) in enumerate(payments):
        fund_exact(port, funder, source + index, address, amount)
    wait_synced(port, endpoints["VIZOR_E2E_LWD_PORT"])
    if timings is not None:
        timings["funding_s"] = round(time.monotonic() - t0, 3)


class Zakura:
    name = "zakura"
    compose_file = HERE / "compose.zakura.yml"
    activation = 2
    lwd_service = "lightwalletd"

    @staticmethod
    def start(compose, env, directory):
        compose("up", "-d", "zakura")

    @staticmethod
    def bootstrap(compose, port):
        # Block 1 anchors wallet scans. Block 2 pays the Ironwood funding input.
        rpc(port, "generate", Zakura.activation + 100)
        compose("up", "-d", "lightwalletd")

    @staticmethod
    def fund(port, address, minimum):
        source = rpc(port, "getblockcount") - 100
        txid = fund_exact(
            port, os.environ["VIZOR_E2E_FUNDER"], source, address, minimum
        )
        return [txid]


class Zebra:
    name = "zebra"
    compose_file = ROOT / "docker-compose.zcash-nu7-regtest.yml"
    activation = 500
    # Allow four successive funding rounds with 100-block coinbase maturity.
    nu7 = 1000
    lwd_service = "zebra"

    @staticmethod
    def start(compose, env, directory):
        env.update(
            NU7_REGTEST_RUN_DIR=str(directory),
            NU7_REGTEST_ZEBRA_CONFIG=str(directory / "zebrad.toml"),
            NU7_REGTEST_NU63_HEIGHT=str(Zebra.activation),
            NU7_REGTEST_NU7_HEIGHT=str(Zebra.nu7),
            NU7_REGTEST_RPC_PORT="0",
            NU7_REGTEST_LIGHTWALLETD_PORT="0",
        )
        subprocess.run(
            [
                "bash",
                "-c",
                'source "$1"; validate_heights; pin_heights',
                "regtest",
                ROOT / "scripts/nu7-regtest/lib.sh",
            ],
            env=env,
            check=True,
        )
        compose("up", "-d", "zebra", "lightwalletd")

    @staticmethod
    def bootstrap(compose, port):
        rpc(port, "generate", Zebra.activation)

    @staticmethod
    def fund(port, address, minimum):
        # Budget at least half a ZEC per coinbase before NU7 on this fixture.
        per_block = 50_000_000
        blocks = (minimum + per_block - 1) // per_block
        if rpc(port, "getblockcount") + blocks + 100 >= Zebra.nu7:
            raise ValueError("coinbase maturity would cross NU7")
        hashes = rpc(port, "generatetoaddress", blocks, address)
        rpc(port, "generate", 100)
        # Each block pays the wallet in a separate coinbase transaction.
        return [rpc(port, "getblock", block, 1)["tx"][0] for block in hashes]


BACKENDS = {backend.name: backend for backend in (Zakura, Zebra)}


@contextmanager
def chain(backend, directory, *, timings: dict[str, float] | None = None):
    env = os.environ.copy()
    t = timings if timings is not None else {}

    def compose(*args, stdout=subprocess.PIPE):
        return subprocess.run(
            [
                "docker",
                "compose",
                "-p",
                directory.name,
                "-f",
                backend.compose_file,
                *args,
            ],
            stdout=stdout,
            env=env,
            check=True,
            text=True,
            timeout=180,
        ).stdout

    def published(service, port):
        host, number = compose("port", service, str(port)).strip().split(":")
        if host != "127.0.0.1":
            raise RuntimeError(f"unexpected bind address: {host}")
        return str(int(number))

    try:
        t0 = time.monotonic()
        backend.start(compose, env, directory)
        t["compose_up_s"] = round(time.monotonic() - t0, 3)

        t1 = time.monotonic()
        port = published(backend.name, 18232)
        wait_for(lambda: rpc(port, "getblockcount") is not None, backend.name)
        t["node_ready_s"] = round(time.monotonic() - t1, 3)

        t2 = time.monotonic()
        backend.bootstrap(compose, port)
        t["chain_bootstrap_s"] = round(time.monotonic() - t2, 3)

        t3 = time.monotonic()
        lwd = published(backend.lwd_service, 9067)
        wait_synced(port, lwd)
        t["lwd_sync_s"] = round(time.monotonic() - t3, 3)

        yield dict(
            VIZOR_E2E_BACKEND=backend.name,
            VIZOR_E2E_RPC_PORT=port,
            VIZOR_E2E_LWD_PORT=lwd,
            VIZOR_E2E_NU63=str(backend.activation),
        )
    finally:
        t_down = time.monotonic()
        try:
            with (directory / "chain.log").open("w") as out:
                compose("logs", "--no-color", stdout=out)
        finally:
            compose("down", "--volumes")
            t["teardown_s"] = round(time.monotonic() - t_down, 3)


if __name__ == "__main__":
    port = os.environ["VIZOR_E2E_RPC_PORT"]
    backend = BACKENDS[os.environ["VIZOR_E2E_BACKEND"]]
    match sys.argv[1:]:
        case ["fund", address, amount]:
            for txid in backend.fund(port, address, int(amount)):
                print(txid)
        case ["mine", count]:
            rpc(port, "generate", int(count))
        case _:
            raise SystemExit("expected fund ADDRESS ZATOSHI or mine COUNT")
    wait_synced(port, os.environ["VIZOR_E2E_LWD_PORT"])
