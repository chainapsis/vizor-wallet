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
import tempfile
import threading
import uuid
import time
import tomllib
from urllib.request import Request, urlopen

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent
_COPY_CONFIGS = sys.platform == "darwin"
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
        self._expiry: tuple[str, int] | None = None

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

    def _submit_unmined(self, address: str, amount_zec: str) -> str:
        source = self._next_mature_source()
        raw = build_raw_funding_tx(self.port, self.funder, source, address, zec_to_zatoshi(amount_zec))
        return rpc(self.port, "sendrawtransaction", raw)

    def fund_unmined(self, address: str, amount_zec: str) -> str:
        with self._lock:
            return self._submit_unmined(address, amount_zec)

    def fund_expiring(self, address: str, amount_zec: str) -> tuple[str, int]:
        with self._lock:
            txid = self._submit_unmined(address, amount_zec)
            expiry = int(rpc(self.port, "getrawtransaction", txid, 1)["expiryheight"])
            if not 0 < expiry - rpc(self.port, "getblockcount") <= 100:
                raise ValueError("Expected a short-lived regtest funding transaction")
            self._expiry = (txid, expiry)
            return self._expiry

    def mine_to_expiry(self, txid: str, expiry: int) -> None:
        with self._lock:
            if self._expiry != (txid, expiry) or txid not in rpc(self.port, "getrawmempool"):
                raise ValueError("Expected the pending transaction issued by this driver")
            tip = rpc(self.port, "getblockcount")
            self._empty_branch(tip, expiry + 1)
            wait_for(lambda: txid not in rpc(self.port, "getrawmempool"), "mempool expiry")
            self._expiry = None

    def replace_claim_branch(self, fork: int, txids: list[str]) -> None:
        with self._lock:
            tip = rpc(self.port, "getblockcount")
            if tip - fork != 5 or not txids or not all(
                re.fullmatch("[0-9a-fA-F]{64}", txid) for txid in txids
            ):
                raise ValueError("Expected claims at five confirmations")
            mined = rpc(self.port, "getblock", str(fork + 1), 1)["tx"][1:]
            if set(txids) != set(mined):
                raise ValueError("Claim transaction IDs do not match the replaced block")
            raw = {t: rpc(self.port, "getrawtransaction", t, 0) for t in mined}
            self._empty_branch(fork, tip + 1)
            restore_pending(self.port, raw)

    def _empty_branch(self, fork: int, target: int) -> None:
        mine_empty_branch(BACKENDS[self.backend], self.port, self.lwd_port, fork, target)

    def mine(self, blocks: int = 1) -> None:
        with self._lock:
            rpc(self.port, "generate", int(blocks))
            wait_synced(self.port, self.lwd_port)


def mine_empty_branch(backend, rpc_port, lwd_port, fork: int, target: int, *,
                      ironwood_schedule=None) -> None:
    """Mine on an isolated node with the same block prefix and no mempool."""
    if not 0 < target - fork <= 101:
        raise ValueError("Invalid empty branch length")

    def copy_block(source, destination, height):
        data = rpc(source, "getblock", str(height), 0)
        error = rpc(destination, "submitblock", data)
        if error is not None:
            raise RuntimeError(f"Block {height} rejected: {error}")

    with tempfile.TemporaryDirectory(dir=ROOT / ".regtest-logs") as directory:
        with chain(backend, Path(directory),
                   project=f"vizor-{uuid.uuid4().hex}-1", miner_only=True,
                   ironwood_schedule=ironwood_schedule) as miner:
            port = miner["VIZOR_E2E_RPC_PORT"]
            for height in range(1, fork + 1):
                copy_block(rpc_port, port, height)
            if rpc(port, "getbestblockhash") != rpc(rpc_port, "getblockhash", fork):
                raise RuntimeError("Miner did not reproduce the fork point")
            # A pending claim leaves the old tip empty. A different coinbase
            # recipient guarantees a distinct block even at the same timestamp.
            if backend is Zebra:
                hashes = rpc(port, "generatetoaddress", target - fork, MINER_ADDRESS)
            else:
                hashes = rpc(port, "generate", target - fork)
            for height in range(fork + 1, target + 1):
                if len(rpc(port, "getblock", str(height), 1)["tx"]) != 1:
                    raise RuntimeError("Expected a coinbase-only block")
                copy_block(port, rpc_port, height)
            if rpc(rpc_port, "getbestblockhash") != hashes[-1]:
                raise RuntimeError("Node did not adopt the empty branch")
    wait_synced(rpc_port, lwd_port)


def restore_pending(port, raw):
    # Nodes may drop transactions on reorg. Only replay their original bytes.
    for txid, data in raw.items():
        if txid not in rpc(port, "getrawmempool"):
            try:
                submitted = rpc(port, "sendrawtransaction", data)
            except RuntimeError:
                if txid not in rpc(port, "getrawmempool"):
                    raise
            else:
                if submitted != txid:
                    raise RuntimeError("Unexpected resubmitted claim ID")
    wait_for(lambda: set(raw) <= set(rpc(port, "getrawmempool")), "pending claims")


def reorg_pending_claim(backend, schedule, port, lwd_port, fork, txids):
    """Replace the empty tip while holding an unmined Rust Gift Card claim."""
    if fork != rpc(port, "getblockcount") - 1 or not txids:
        raise ValueError("Expected a one-block fork with a pending claim")
    if not set(txids) <= set(rpc(port, "getrawmempool")):
        raise ValueError("Claim is not pending before the reorg")
    old_hash = rpc(port, "getbestblockhash")
    raw = {txid: rpc(port, "getrawtransaction", txid, 0) for txid in txids}
    mine_empty_branch(backend, port, lwd_port, fork, fork + 2, ironwood_schedule=schedule)
    if rpc(port, "getblockhash", fork + 1) == old_hash:
        raise RuntimeError("The previous tip was not replaced")
    restore_pending(port, raw)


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

    def validate_backend(self, backend: str, *, ironwood=False):
        # Neither pinned node fixture nor its funder enables Bonsai.
        if self.nu8 != INACTIVE:
            raise ValueError(f"{backend} does not support NU8/PQ in this fixture")
        if ironwood:
            if self.nu63 != 500 or not self.nu63 < self.nu7 < INACTIVE:
                raise ValueError("Orchard signer requires NU6.3 at 500 and NU7 above 500")
            return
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
    def start(start_services, env, directory, *, miner_only=False, schedule=None):
        # Never inherit another run's mount, including for the common suite.
        env.pop("ZAKURA_REGTEST_CONFIG", None)
        env.pop("ZAKURA_REGTEST_LIGHTWALLETD_PORT", None)
        if schedule is not None:
            template = Zakura.compose_file.with_name("zakura.toml").read_text()
            config = template.replace('"NU6.3" = 2\n',
                                      f'"NU6.3" = {schedule.nu63}\nNU7 = {schedule.nu7}\n')
            if miner_only:
                # Zakura has no generatetoaddress. Give the fork a distinct coinbase.
                config = config.replace(MINER_ADDRESS, "t27eWDgjFYJGVXmzrXeVjnb5J3uXDM9xH9v")
            path = directory / "zakura.toml"
            path.write_text(config)
            if ActivationSchedule.from_node(path) != schedule:
                raise ValueError("Generated Zakura activation heights differ from the requested schedule")
            env["ZAKURA_REGTEST_CONFIG"] = str(path.resolve())
        start_services("zakura")

    @staticmethod
    def bootstrap(start_services, port):
        # Block 1 anchors wallet scans. Block 2 pays the Ironwood funding input.
        rpc(port, "generate", Zakura.schedule.nu63 + 100)
        start_services("lightwalletd")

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
    def start(start_services, env, directory, *, miner_only=False, schedule=None):
        schedule = schedule or Zebra.schedule
        env.update(
            NU7_REGTEST_RUN_DIR=str(directory),
            NU7_REGTEST_ZEBRA_CONFIG=str(directory / "zebrad.toml"),
            NU7_REGTEST_NU63_HEIGHT=str(schedule.nu63),
            NU7_REGTEST_NU7_HEIGHT=str(schedule.nu7),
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
        if ActivationSchedule.from_node(directory / "zebrad.toml") != schedule:
            raise ValueError("Generated Zebra activation heights differ from the requested schedule")
        services = ["zebra"] if miner_only else ["zebra", "lightwalletd"]
        start_services(*services)

    @staticmethod
    def bootstrap(start_services, port):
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


@dataclass(frozen=True)
class SaplingZebra:
    """Zebra 8 fixture for pre-NU8 Sapling funding, isolated from NU7 signers."""

    name = "zebra"
    lwd_service = "zebra"
    compose_file = ROOT / "docker/regtest/compose.sapling.yml"
    nu8: int
    freeze: int | None

    @classmethod
    def from_env(cls, *, frozen: bool):
        nu8 = int(os.getenv("SAPLING_REGTEST_NU8_HEIGHT") or 40)
        freeze = int(os.getenv("SAPLING_REGTEST_FREEZE_HEIGHT") or 60) if frozen else None
        return cls(nu8, freeze)

    @property
    def schedule(self):
        # The wallet configures NU8 and PQ together for this test.
        return ActivationSchedule(2, 3, self.nu8, self.nu8)

    def start(self, start_services, env, directory, *, miner_only=False, schedule=None):
        if miner_only or schedule is not None:
            raise ValueError("Sapling migration requires its own full Zebra chain")
        # The Rust test mines 25 Sapling coinbases after block 2.
        if not 27 < self.nu8 < INACTIVE or (
            self.freeze is not None and not self.nu8 + 5 < self.freeze < INACTIVE
        ):
            raise ValueError("Expected NU8 after block 27 and at least six blocks before a Sapling freeze")
        config = (directory / "zebrad.toml").resolve()
        env.update(
            SAPLING_REGTEST_ZEBRA_CONFIG=str(config),
            SAPLING_REGTEST_NU8_HEIGHT=str(self.nu8),
            SAPLING_REGTEST_FREEZE_HEIGHT="" if self.freeze is None else str(self.freeze),
            SAPLING_REGTEST_RPC_PORT="0",
            SAPLING_REGTEST_LIGHTWALLETD_PORT="0",
        )
        subprocess.run(
            ["bash", "-c", 'source "$1"; write_sapling_config "$2"', "regtest",
             ROOT / "scripts/sapling-regtest/lib.sh", config],
            env=env, check=True,
        )
        start_services("zebra", "lightwalletd")

    def bootstrap(self, start_services, port):
        info = rpc(port, "getblockchaininfo")
        heights = {item["name"]: item["activationheight"] for item in info["upgrades"].values()}
        freeze = ((info.get("shieldedPoolFreezes") or {}).get("sapling") or {}).get("height")
        if (heights.get("NU6.3"), heights.get("NU7"), heights.get("NU8"), freeze) != (
            self.schedule.nu63, self.schedule.nu7, self.nu8, self.freeze
        ):
            raise RuntimeError(f"Unexpected Sapling schedule: {heights}, freeze={freeze}")
        # Leave all subsequent mining to the Rust test, including the 25 coinbases.
        rpc(port, "generate", 2)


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


def _capture_start_failure(directory, project, env, since):
    """Collect only this project's lifecycle metadata while resources still exist."""
    label = f"label=com.docker.compose.project={project}"
    commands = {
        "containers": ["container", "ls", "--all", "--filter", label,
                       "--format", "{{.Names}} {{.State}} {{.Status}}"],
        "events": ["events", "--since", str(since), "--until", str(int(time.time())),
                   "--filter", "type=container", "--filter", label,
                   "--format", "{{.TimeNano}} {{.Actor.Attributes.name}} {{.Action}}"],
    }
    for kind, command in commands.items():
        try:
            data = subprocess.check_output(["docker", *command], env=env, text=True,
                                           stderr=subprocess.DEVNULL, timeout=3)
            (directory / f"compose-{kind}.log").write_text(data)
        except (OSError, subprocess.SubprocessError, UnicodeError) as exc:
            print(f"Compose {kind} unavailable for {project}: {type(exc).__name__}", file=sys.stderr)


def _prepare_config_copies(model, services, directory):
    """Remove only the selected services' read-only config binds from Compose."""
    targets = {
        "zakura": "/config/zakurad.toml",
        "zebra": "/etc/zebrad/zebrad.toml",
        "lightwalletd": "/etc/zcash/lightwalletd-zcash.conf",
    }
    copies = []
    for service in services:
        volumes = model["services"][service]["volumes"]
        target = Path(targets[service])
        mount = next((v for v in volumes if v["target"] == str(target)), None)
        if not mount or mount["type"] != "bind" or not mount.get("read_only"):
            raise ValueError(f"Expected read-only config bind for {service} at {target}")
        volumes.remove(mount)
        copies.append((service, Path(mount["source"]), target))
    path = directory / "compose.json"
    path.write_text(json.dumps(model, indent=2))
    return path, copies


def _copy_config(compose, service, source, target):
    # The image may lack the config directory. Copy just that directory,
    # never the host directory containing the config and other case files.
    with tempfile.TemporaryDirectory() as temp:
        folder = Path(temp) / target.parent.name
        folder.mkdir()
        config = folder / target.name
        config.write_bytes(source.read_bytes())
        config.chmod(0o444)
        # Compose preserves the directory mode. A non-root node must be able
        # to traverse it even with umask 077. The temporary parent stays private.
        folder.chmod(0o755)
        compose("cp", str(folder), f"{service}:{target.parent.parent}")


@contextmanager
def chain(backend, directory, *, project: str, timings: dict[str, float] | None = None,
          miner_only: bool = False, ironwood_schedule: ActivationSchedule | None = None,
          on_stage=None, on_failure=None):
    schedule = ironwood_schedule or backend.schedule
    if not isinstance(backend, SaplingZebra):
        schedule.validate_backend(backend.name, ironwood=ironwood_schedule is not None)
    env = os.environ.copy()
    t = timings if timings is not None else {}

    up_attempted = False
    compose_file = backend.compose_file

    def stage(name, **details):
        if on_stage is not None:
            on_stage(name, **details)

    def compose(*args, stdout=subprocess.PIPE):
        return subprocess.run(
            ["docker", "compose", "-p", project, "-f", compose_file, *args],
            stdout=stdout, env=env, check=True, text=True, timeout=180,
        ).stdout

    def start_services(*services):
        nonlocal up_attempted, compose_file
        copies = []
        if not up_attempted:
            _require_unused_project(project, env)
            if _COPY_CONFIGS:
                # Docker Desktop can stall forwarding a bind-mounted start
                # to the VM. Resolve per-case paths after activation pinning.
                model = json.loads(compose("config", "--format", "json"))
                compose_file, copies = _prepare_config_copies(model, services, directory)
            # Even a failed create can own a network, volumes or containers.
            up_attempted = True

        since = int(time.time())
        try:
            if not copies:
                stage("compose_up", services=list(services))
                compose("up", "-d", *services)
                return
            stage("compose_create", services=list(services))
            compose("create", *services)
            for service, source, target in copies:
                stage("compose_copy", service=service)
                _copy_config(compose, service, source, target)
            stage("compose_start", services=list(services))
            compose("start", *services)
        except (subprocess.SubprocessError, OSError):
            _capture_start_failure(directory, project, env, since)
            raise

    def published(service, port):
        # Compose can report "invalid IP" just after start. Re-read only
        # this project's mapping, never guess a host or reuse an old port.
        for attempt in range(5):
            if attempt:
                time.sleep(0.1)
            binding = compose("port", service, str(port)).strip()
            match = re.fullmatch(r"127\.0\.0\.1:([0-9]{1,5})", binding)
            if match and 0 < int(match[1]) <= 65535:
                return str(int(match[1]))
            if not re.fullmatch(r"invalid IP:[0-9]{1,5}|127\.0\.0\.1:0", binding):
                raise RuntimeError(f"unexpected bind address for {service}:{port}: {binding!r}")
            if attempt == 0:
                print(f"[{project}] waiting for {service}:{port} mapping ({binding})", file=sys.stderr)
        raise RuntimeError(f"unresolved port for {service}:{port}: {binding!r}")

    try:
        stage("chain_config")
        t0 = time.monotonic()
        backend.start(start_services, env, directory, miner_only=miner_only, schedule=ironwood_schedule)
        t["compose_up_s"] = round(time.monotonic() - t0, 3)

        stage("node_ready")
        t1 = time.monotonic()
        port = published(backend.name, 18232)
        wait_for(lambda: rpc(port, "getblockcount") is not None, backend.name)
        t["node_ready_s"] = round(time.monotonic() - t1, 3)

        if miner_only:
            yield {"VIZOR_E2E_RPC_PORT": port}
            return

        stage("chain_bootstrap")
        t2 = time.monotonic()
        if ironwood_schedule is not None:
            upgrades = rpc(port, "getblockchaininfo")["upgrades"]
            heights = {item["name"]: item["activationheight"] for item in upgrades.values()}
            if (heights.get("NU6.3"), heights.get("NU7")) != (schedule.nu63, schedule.nu7):
                raise RuntimeError(f"{backend.name} reported unexpected activation heights: {heights}")
            # Anchor birthday 2 before the offline signer creates Orchard notes.
            rpc(port, "generate", 2)
            if backend is Zakura:
                start_services("lightwalletd")
        else:
            backend.bootstrap(start_services, port)
        t["chain_bootstrap_s"] = round(time.monotonic() - t2, 3)

        stage("lwd_sync")
        t3 = time.monotonic()
        lwd = published(backend.lwd_service, 9067)
        wait_synced(port, lwd)
        t["lwd_sync_s"] = round(time.monotonic() - t3, 3)

        yield dict(
            VIZOR_E2E_BACKEND=backend.name,
            VIZOR_E2E_RPC_PORT=port,
            VIZOR_E2E_LWD_PORT=lwd,
            **schedule.environment(),
        )
    except BaseException as exc:
        if on_failure is not None:
            on_failure(exc)
        raise
    finally:
        if up_attempted:
            original_error = sys.exc_info()[1]
            t_down = time.monotonic()
            try:
                try:
                    if original_error is None:
                        stage("teardown")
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
        case ["reorg-pending", fork, *txids]:
            schedule = ActivationSchedule(int(os.environ["VIZOR_E2E_NU63"]),
                                          int(os.environ["VIZOR_E2E_NU7"]))
            reorg_pending_claim(backend, schedule, port, os.environ["VIZOR_E2E_LWD_PORT"],
                                int(fork), txids)
        case ["fund-exact", address, amount]:
            driver_port = int(os.environ["VIZOR_E2E_FUNDING_PORT"])
            req = Request(
                f"http://127.0.0.1:{driver_port}/fund-confirmed",
                json.dumps({"address": address, "amount": amount}).encode(),
                {"Content-Type": "application/json"},
            )
            with urlopen(req, timeout=180) as response:
                print(json.load(response)["txid"])
        case ["mine", count]:
            rpc(port, "generate", int(count))
        case _:
            raise SystemExit("expected fund ADDRESS ZATOSHI, fund-exact ADDRESS ZEC, reorg-pending FORK TXID... or mine COUNT")
    wait_synced(port, os.environ["VIZOR_E2E_LWD_PORT"])
