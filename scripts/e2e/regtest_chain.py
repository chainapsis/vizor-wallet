"""One private Compose project per case with dual-backend (Zakura + Zebra) support.

Supports per-phase timing instrumentation so chain startup, bootstrap mining,
lightwalletd catch-up, funding, and teardown costs can be profiled cleanly.
"""

from __future__ import annotations

import base64
from contextlib import contextmanager
from dataclasses import dataclass
from decimal import Decimal
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import threading
import time
import tomllib
from urllib.request import Request, urlopen

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent
MINER_ADDRESS = "tmLomwDqZSUb1Mvsfpjtmt4cLBA7c9tGssX"


def zec_to_zatoshi(amount: str | int | float) -> int:
    return int((Decimal(str(amount)) * Decimal("100000000")).to_integral_exact())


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


def build_raw_funding_tx(port, funder, source, address, amount):
    """Build a signed raw tx spending one mature, post-NU6.3 miner output."""
    height = rpc(port, "getblockcount")
    block = rpc(port, "getblock", rpc(port, "getblockhash", source), 2)
    raw = subprocess.check_output(
        [funder, address, str(amount), str(source), str(height + 1)],
        input=block["tx"][0]["hex"],
        text=True,
        timeout=120,
    )
    return raw.strip()


def fund_exact(port, funder, source, address, amount, *, confirmations: int = 10):
    """Spend one mature, post-NU6.3 miner output and confirm the payment."""
    raw = build_raw_funding_tx(port, funder, source, address, amount)
    txid = rpc(port, "sendrawtransaction", raw)
    blocks = rpc(port, "generate", int(confirmations))
    if txid not in rpc(port, "getblock", blocks[0], 1)["tx"]:
        raise RuntimeError("funding payment was not mined")
    return txid


class DualBackendFunder:
    """Thread-safe coinbase tracker for mid-test driver funding on Zakura & Zebra."""

    def __init__(self, endpoints: dict[str, str], funder: str) -> None:
        self.port = endpoints["VIZOR_E2E_RPC_PORT"]
        self.lwd_port = endpoints["VIZOR_E2E_LWD_PORT"]
        self.backend = endpoints["VIZOR_E2E_BACKEND"]
        self.funder = funder
        self._lock = threading.Lock()
        self._available_sources: list[int] = []
        self._spent_sources: set[int] = set()
        self._next_zakura_scan = 2

    def _next_mature_source(self) -> int:
        height = rpc(self.port, "getblockcount")
        max_mature = height - 100

        if self.backend == "zakura":
            while self._next_zakura_scan <= max_mature:
                candidate = self._next_zakura_scan
                self._next_zakura_scan += 1
                if candidate not in self._spent_sources:
                    self._spent_sources.add(candidate)
                    return candidate
            # Mine one more mature coinbase if we ran through the initial pool.
            rpc(self.port, "generate", 101)
            candidate = self._next_zakura_scan
            self._next_zakura_scan += 1
            self._spent_sources.add(candidate)
            return candidate

        # Zebra: mine a batch of 4 coinbases to MINER_ADDRESS and mature them once.
        for candidate in list(self._available_sources):
            if candidate <= max_mature and candidate not in self._spent_sources:
                self._available_sources.remove(candidate)
                self._spent_sources.add(candidate)
                return candidate

        batch = 4
        start_height = rpc(self.port, "getblockcount") + 1
        rpc(self.port, "generatetoaddress", batch, MINER_ADDRESS)
        rpc(self.port, "generate", 100)
        wait_synced(self.port, self.lwd_port)
        self._available_sources.extend(range(start_height, start_height + batch))
        candidate = self._available_sources.pop(0)
        self._spent_sources.add(candidate)
        return candidate

    def fund_confirmed_zatoshi(
        self, address: str, zatoshi: int, confirmations: int = 10
    ) -> str:
        with self._lock:
            source = self._next_mature_source()
            txid = fund_exact(
                self.port,
                self.funder,
                source,
                address,
                int(zatoshi),
                confirmations=confirmations,
            )
            wait_synced(self.port, self.lwd_port)
            return txid

    def fund_confirmed(self, address: str, amount_zec: str, confirmations: int = 10) -> str:
        return self.fund_confirmed_zatoshi(
            address, zec_to_zatoshi(amount_zec), confirmations=confirmations
        )

    def fund_unmined(self, address: str, amount_zec: str) -> str:
        with self._lock:
            zatoshi = zec_to_zatoshi(amount_zec)
            source = self._next_mature_source()
            raw = build_raw_funding_tx(self.port, self.funder, source, address, zatoshi)
            txid = rpc(self.port, "sendrawtransaction", raw)
            return txid

    def mine(self, blocks: int = 1) -> None:
        with self._lock:
            rpc(self.port, "generate", int(blocks))
            wait_synced(self.port, self.lwd_port)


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


INACTIVE = 0xFFFFFFFF


@dataclass(frozen=True)
class ActivationSchedule:
    nu63: int
    nu7: int = INACTIVE
    nu8: int = INACTIVE
    pq: int = INACTIVE

    def __post_init__(self):
        heights = (self.nu63, self.nu7, self.nu8, self.pq)
        if (any(type(h) is not int or not 1 < h <= INACTIVE for h in heights)
                or self.nu63 == INACTIVE or heights != tuple(sorted(heights))
                or (self.nu8 == INACTIVE) != (self.pq == INACTIVE)):
            raise ValueError(f"Expected NU6.3 <= NU7 <= NU8 <= PQ, got {heights}")

    @classmethod
    def from_node(cls, path: Path):
        with path.open("rb") as file:
            heights = tomllib.load(file)["network"]["testnet_parameters"]["activation_heights"]
        return cls(heights["NU6.3"], heights.get("NU7", INACTIVE),
                   heights.get("NU8", INACTIVE), heights.get("PQ", INACTIVE))

    def validate_backend(self, backend: str):
        # Neither pinned node fixture nor its funder enables Bonsai.
        if self.nu8 != INACTIVE:
            raise ValueError(f"{backend} does not support NU8/PQ in this fixture")
        if backend == "zakura" and (self.nu63 != 2 or self.nu7 != INACTIVE):
            raise ValueError("Zakura funding requires NU6.3 at 2 and no NU7")
        if backend == "zebra" and not (250 <= self.nu63 < self.nu7 < INACTIVE):
            raise ValueError("Zebra requires a NU7 height above NU6.3 (at least 250)")

    def environment(self) -> dict[str, str]:
        return {
            "VIZOR_E2E_NU63": str(self.nu63),
            "VIZOR_E2E_NU7": str(self.nu7),
            "VIZOR_E2E_NU8": str(self.nu8),
            "VIZOR_E2E_PQ": str(self.pq),
        }


class Zakura:
    name = "zakura"
    compose_file = ROOT / "docker/regtest/compose.zakura.yml"
    schedule = ActivationSchedule.from_node(compose_file.with_name("zakura.toml"))
    lwd_service = "lightwalletd"

    @staticmethod
    def start(compose, env, directory):
        compose("up", "-d", "zakura")

    @staticmethod
    def bootstrap(compose, port):
        # Block 1 anchors wallet scans. Block 2 pays the Ironwood funding input.
        rpc(port, "generate", Zakura.schedule.nu63 + 100)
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
    compose_file = ROOT / "docker/regtest/compose.zebra.yml"
    # Allow four successive funding rounds with 100-block coinbase maturity.
    schedule = ActivationSchedule(nu63=500, nu7=1000)
    lwd_service = "zebra"

    @staticmethod
    def start(compose, env, directory):
        env.update(
            NU7_REGTEST_RUN_DIR=str(directory),
            NU7_REGTEST_ZEBRA_CONFIG=str(directory / "zebrad.toml"),
            NU7_REGTEST_NU63_HEIGHT=str(Zebra.schedule.nu63),
            NU7_REGTEST_NU7_HEIGHT=str(Zebra.schedule.nu7),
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
        if ActivationSchedule.from_node(directory / "zebrad.toml") != Zebra.schedule:
            raise ValueError("Generated Zebra activation heights differ from the requested schedule")
        compose("up", "-d", "zebra", "lightwalletd")

    @staticmethod
    def bootstrap(compose, port):
        rpc(port, "generate", Zebra.schedule.nu63)

    @staticmethod
    def fund(port, address, minimum):
        # Budget at least half a ZEC per coinbase before NU7 on this fixture.
        per_block = 50_000_000
        blocks = (minimum + per_block - 1) // per_block
        if rpc(port, "getblockcount") + blocks + 100 >= Zebra.schedule.nu7:
            raise ValueError("coinbase maturity would cross NU7")
        hashes = rpc(port, "generatetoaddress", blocks, address)
        rpc(port, "generate", 100)
        # Each block pays the wallet in a separate coinbase transaction.
        return [rpc(port, "getblock", block, 1)["tx"][0] for block in hashes]


BACKENDS = {backend.name: backend for backend in (Zakura, Zebra)}


def _require_unused_project(project: str, env: dict[str, str]) -> None:
    """Never adopt resources from a different run, including stopped containers."""
    if not re.fullmatch(r"vizor-[0-9a-f]{32}-[1-9][0-9]*", project):
        raise ValueError(f"Invalid case project: {project}")
    label = f"label=com.docker.compose.project={project}"
    for kind in ("container", "network", "volume"):
        command = ["docker", kind, "ls", "--quiet", "--filter", label]
        if kind == "container":
            command.append("--all")
        if subprocess.check_output(command, env=env, text=True, timeout=30).strip():
            raise RuntimeError(f"Compose project {project} already owns {kind} resources")


@contextmanager
def chain(backend, directory, *, project: str, timings: dict[str, float] | None = None):
    backend.schedule.validate_backend(backend.name)
    env = os.environ.copy()
    t = timings if timings is not None else {}

    up_attempted = False

    def compose(*args, stdout=subprocess.PIPE):
        nonlocal up_attempted
        if args[0] == "up" and not up_attempted:
            _require_unused_project(project, env)
            # A failed up can already have created a network, volumes or containers.
            up_attempted = True
        return subprocess.run(
            [
                "docker",
                "compose",
                "-p",
                project,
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
            **backend.schedule.environment(),
        )
    finally:
        if up_attempted:
            original_error = sys.exc_info()[1]
            t_down = time.monotonic()
            try:
                try:
                    with (directory / "chain.log").open("w") as out:
                        compose("logs", "--no-color", stdout=out)
                finally:
                    compose("down", "--volumes")
            except Exception as exc:
                if original_error is None:
                    raise
                # Do not turn an interrupt into a recoverable case failure.
                print(f"Compose cleanup failed for {project}: {exc}", file=sys.stderr)
            finally:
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
