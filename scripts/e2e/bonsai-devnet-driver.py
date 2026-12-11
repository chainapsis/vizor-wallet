#!/usr/bin/env python3
"""HTTP driver that lets a running Flutter E2E fund, mine and inspect a Bonsai chain.

A network profile names the endpoints, activation heights, funding source and block
production of one chain. Scenarios code against the HTTP API below, so only the
profile changes when a scenario moves from the local Regtest stack to the shared
devnet or to Testnet. See scripts/e2e/README.md for the API.

Every run gets fresh wallets from the app and claims its own coins. Funding spends a
distinct mature output of the anyone-can-spend coinbase address, chosen under a local
file lock, so concurrent runs on one machine never pick the same coin. A run that
loses a coin to another machine retries with the next one.
"""
import argparse
import fcntl
import json
import os
import random
import socket
import subprocess
import threading
import time
import uuid
from dataclasses import asdict, dataclass, field
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Dict, List, Optional
from urllib import request as urlrequest
from urllib.parse import parse_qs, urlparse

# The anyone-can-spend P2SH address that pqnet coinbases pay (redeem script OP_TRUE).
OP_TRUE_ADDRESS = "t2SRyAR26tXTnZHfpa3jPqeyYmxCbAZxUnh"
REGTEST_GENESIS = "029f11d80ef9765602235e1bc9727e3eb6ba20839319f761fee920d63401e327"
COINBASE_MATURITY = 100
# The draft NU8 consensus branch ID, under which PQ transparent outputs activate.
NU8_BRANCH_ID = "42e13092"
LIGHTD_INFO = "cash.z.wallet.sdk.rpc.CompactTxStreamer/GetLightdInfo"


@dataclass(frozen=True)
class Profile:
    """One chain that scenarios run against. See README "Network profiles"."""

    name: str
    # host:port of the plaintext lightwalletd-protocol gRPC service, or "" for a chain
    # with none, where only chain properties run and nothing waits for an indexer.
    lightwalletd: str
    # Node JSON-RPC URL.
    rpc_url: str
    # GetLightdInfo.chainName the wallet requires.
    chain_name: str
    # Consensus branch ID the node and indexer must report at the tip.
    branch_id: str
    # App activation-height defines: NU6.3 (Ironwood), NU7, and NU8 with PQ.
    ironwood_height: int
    nu7_height: int
    bonsai_height: int
    # "op-true": spend the anyone-can-spend coinbase. "funded-key": a funded test key.
    funding: str
    # "generate": mine with the node's generate RPC. "wait": wait for real blocks.
    blocks: str
    # Largest generate call a test may make, so no run turns into a mining loop.
    max_generate: int
    # Whether the node's genesis must be Regtest's.
    regtest: bool = True
    # Whether the lightwalletd-protocol service is behind TLS rather than plaintext.
    lightwalletd_tls: bool = False

    @property
    def lightwalletd_url(self) -> str:
        return f"http://{self.lightwalletd}"


def _profiles() -> Dict[str, Profile]:
    env = os.environ.get
    local_rpc_port = env("BONSAI_LOCAL_RPC_PORT", "38232")
    local_lwd_port = env("BONSAI_LOCAL_LIGHTWALLETD_PORT", "39067")
    return {
        # The shared devnet. It also mines a block every 25 s on a timer, and other
        # teams use it, so never reset it and keep generate calls small.
        "devnet": Profile(
            name="devnet",
            lightwalletd=env("BONSAI_DEVNET_LIGHTWALLETD", "68.183.126.12:9067"),
            rpc_url=env("BONSAI_DEVNET_RPC", "http://68.183.126.12:18232"),
            chain_name="regtest",
            branch_id=NU8_BRANCH_ID,
            ironwood_height=2,
            nu7_height=2,
            bonsai_height=2,
            funding="op-true",
            # BONSAI_DEVNET_BLOCKS=wait leaves the devnet's mining to its own timer.
            blocks=env("BONSAI_DEVNET_BLOCKS", "generate"),
            max_generate=12,
        ),
        # scripts/bonsai-regtest: zakurad and ztreamerd on this machine, mirroring the devnet.
        "local": Profile(
            name="local",
            lightwalletd=f"127.0.0.1:{local_lwd_port}",
            rpc_url=f"http://127.0.0.1:{local_rpc_port}",
            chain_name="regtest",
            branch_id=NU8_BRANCH_ID,
            ironwood_height=2,
            nu7_height=2,
            bonsai_height=2,
            funding="op-true",
            blocks="generate",
            max_generate=200,
        ),
        # The NU8 fork of public Testnet (Zakura's deploy/nu8-fork): Testnet state from its
        # fork point, NU8 a few blocks later, a block every 25 s from the fork's own timer and
        # an anyone-can-spend coinbase. Its public RPC has no generate, so tests wait.
        "nu8fork": Profile(
            name="nu8fork",
            lightwalletd=env("BONSAI_NU8FORK_LIGHTWALLETD", "nu8.valargroup.dev:443"),
            rpc_url=env("BONSAI_NU8FORK_RPC", "http://nu8.valargroup.dev:18232"),
            chain_name="test",
            branch_id=NU8_BRANCH_ID,
            ironwood_height=int(env("BONSAI_NU8FORK_IRONWOOD_HEIGHT", "4134000")),
            nu7_height=int(env("BONSAI_NU8FORK_NU7_HEIGHT", "4465026")),
            bonsai_height=int(env("BONSAI_NU8FORK_BONSAI_HEIGHT", "4710889")),
            funding="op-true",
            blocks="wait",
            max_generate=0,
            regtest=False,
            lightwalletd_tls=True,
        ),
        # Public Testnet, where NU8 activated at 4,726,000. Its coinbases pay miners, so
        # funding spends TAZ someone sent to the anyone-can-spend address. Zakura's fleet
        # node serves the RPC, and no public lightwalletd follows NU8 yet, so only chain
        # properties run here.
        "testnet": Profile(
            name="testnet",
            lightwalletd=env("BONSAI_TESTNET_LIGHTWALLETD", ""),
            rpc_url=env("BONSAI_TESTNET_RPC", "http://167.99.103.111:18232"),
            chain_name="test",
            branch_id=NU8_BRANCH_ID,
            ironwood_height=int(env("BONSAI_TESTNET_IRONWOOD_HEIGHT", "4134000")),
            nu7_height=int(env("BONSAI_TESTNET_NU7_HEIGHT", "4465026")),
            bonsai_height=int(env("BONSAI_TESTNET_BONSAI_HEIGHT", "4726000")),
            funding="op-true",
            blocks="wait",
            max_generate=0,
            regtest=False,
        ),
    }


PROFILES = _profiles()


class DriverError(RuntimeError):
    pass


def run_command(args: List[str], timeout: int) -> str:
    result = subprocess.run(args, text=True, capture_output=True, timeout=timeout, check=False)
    if result.returncode != 0:
        raise DriverError(
            f"{' '.join(args)} failed with {result.returncode}\n"
            f"stdout:\n{result.stdout}\nstderr:\n{result.stderr}"
        )
    return result.stdout.strip()


@dataclass
class Chain:
    """Node and indexer access for one profile."""

    profile: Profile
    funder: Optional[Path]
    state_dir: Path
    run_id: str = field(default_factory=lambda: uuid.uuid4().hex[:12])

    def rpc(self, method: str, params: Optional[list] = None, timeout: int = 120) -> object:
        body = json.dumps(
            {"jsonrpc": "1.0", "id": "bonsai-e2e", "method": method, "params": params or []}
        ).encode()
        req = urlrequest.Request(
            self.profile.rpc_url, data=body, headers={"content-type": "text/plain"}
        )
        try:
            with urlrequest.urlopen(req, timeout=timeout) as response:
                reply = json.load(response)
        except urlrequest.HTTPError as exc:
            reply = json.load(exc)
        if reply.get("error"):
            raise DriverError(f"{method}: {reply['error']}")
        return reply["result"]

    def lightd_info(self) -> dict:
        output = run_command(
            [
                "grpcurl",
                *([] if self.profile.lightwalletd_tls else ["-plaintext"]),
                "-max-time",
                "15",
                self.profile.lightwalletd,
                LIGHTD_INFO,
            ],
            timeout=30,
        )
        return json.loads(output)

    # --- identity -------------------------------------------------------------

    def check_identity(self) -> dict:
        """Fails unless the node and indexer are the chain the profile names."""
        p = self.profile
        problems = []
        info = self.lightd_info() if p.lightwalletd else {}
        if p.lightwalletd and info.get("chainName") != p.chain_name:
            problems.append(
                f"lightwalletd chainName is {info.get('chainName')!r}, expected {p.chain_name!r}"
                " (some builds report Regtest as 'test'; that needs a server-side fix)"
            )
        if p.lightwalletd and not info.get("pqTransparentSupport"):
            problems.append("lightwalletd does not report pqTransparentSupport")
        if p.lightwalletd and info.get("consensusBranchId") != p.branch_id:
            problems.append(
                f"lightwalletd consensusBranchId is {info.get('consensusBranchId')}, "
                f"expected {p.branch_id}"
            )
        chain = self.rpc("getblockchaininfo")
        tip_branch = chain["consensus"]["chaintip"]
        if tip_branch != p.branch_id:
            problems.append(f"node tip branch is {tip_branch}, expected {p.branch_id}")
        upgrades = {u["name"]: u["activationheight"] for u in chain["upgrades"].values()}
        expected = {"NU6.3": p.ironwood_height, "NU7": p.nu7_height, "NU8": p.bonsai_height}
        for name, height in expected.items():
            if upgrades.get(name) != height:
                problems.append(
                    f"node activates {name} at {upgrades.get(name)}, the app is built for {height}"
                )
        if p.regtest:
            genesis = self.rpc("getblockhash", [0])
            if genesis != REGTEST_GENESIS:
                problems.append(f"node genesis is {genesis}, not Regtest's")
        lwd_height = int(info.get("blockHeight", 0))
        if p.lightwalletd and abs(lwd_height - chain["blocks"]) > 3:
            problems.append(
                f"lightwalletd is at {lwd_height} but the node is at {chain['blocks']}: "
                "they may not serve the same chain"
            )
        if problems:
            raise DriverError(
                f"{p.name} identity check failed:\n- " + "\n- ".join(problems)
            )
        return {
            "profile": p.name,
            "chainName": info.get("chainName", chain["chain"]),
            "consensusBranchId": info.get("consensusBranchId", tip_branch),
            "lightwalletdHeight": lwd_height,
            "nodeHeight": chain["blocks"],
            "lightwalletdVersion": f"{info.get('vendor')} {info.get('version')}" if info else None,
            "nodeBuild": info.get("zcashdBuild") or self.rpc("getinfo")["build"],
        }

    def status(self) -> dict:
        chain = self.rpc("getblockchaininfo")
        info = self.lightd_info()
        return {
            "height": chain["blocks"],
            "branchId": chain["consensus"]["chaintip"],
            "lightwalletdHeight": int(info.get("blockHeight", 0)),
            "lightwalletdBranchId": info.get("consensusBranchId"),
        }

    # --- blocks ---------------------------------------------------------------

    def height(self) -> int:
        return int(self.rpc("getblockcount"))

    def wait_lightwalletd(self, height: int, timeout: float = 120) -> None:
        if not self.profile.lightwalletd:
            return
        deadline = time.monotonic() + timeout
        while True:
            lwd = int(self.lightd_info().get("blockHeight", 0))
            if lwd >= height:
                return
            if time.monotonic() > deadline:
                raise DriverError(f"lightwalletd stayed at {lwd}, below {height}")
            time.sleep(0.5)

    def mine(self, blocks: int) -> int:
        """Advances the chain by at least `blocks` blocks and waits for the indexer."""
        if type(blocks) is not int or blocks < 1:
            raise DriverError("blocks must be a positive integer")
        start = self.height()
        if self.profile.blocks == "generate":
            if blocks > self.profile.max_generate:
                raise DriverError(
                    f"{self.profile.name} allows at most {self.profile.max_generate} blocks "
                    f"per request, asked for {blocks}"
                )
            self.rpc("generate", [blocks], timeout=600)
        else:
            self.wait_height(start + blocks, timeout=blocks * 600)
        height = self.height()
        self.wait_lightwalletd(height)
        return height

    def wait_height(self, height: int, timeout: float) -> int:
        deadline = time.monotonic() + timeout
        while (current := self.height()) < height:
            if time.monotonic() > deadline:
                raise DriverError(f"chain stayed at {current}, below {height}")
            time.sleep(5)
        return current

    def tx(self, txid: str) -> dict:
        try:
            raw = self.rpc("getrawtransaction", [txid, 1])
        except DriverError as exc:
            return {"txid": txid, "known": False, "error": str(exc)}
        height = raw.get("height")
        confirmations = int(raw.get("confirmations") or 0)
        if height is None or height < 0:
            confirmations = 0
        return {
            "txid": txid,
            "known": True,
            "height": height if confirmations else None,
            "confirmations": confirmations,
            "version": raw.get("version"),
            # Legacy and PQ inputs and outputs, so a scenario can tell which pools paid.
            "legacyInputs": len(raw.get("vin") or []),
            "pqInputs": len(raw.get("pqvin") or []),
            "legacyOutputs": len(raw.get("vout") or []),
            "pqOutputs": len(raw.get("pqvout") or []),
        }

    def confirm(self, txid: str, confirmations: int) -> dict:
        """Mines (or waits) just enough blocks for `txid` to reach `confirmations`."""
        if type(confirmations) is not int or confirmations < 1:
            raise DriverError("confirmations must be a positive integer")
        deadline = time.monotonic() + 3600
        while True:
            state = self.tx(txid)
            if not state["known"]:
                raise DriverError(f"the node does not know transaction {txid}")
            have = state["confirmations"]
            if have >= confirmations:
                self.wait_lightwalletd(self.height())
                return {**state, "tipHeight": self.height()}
            if time.monotonic() > deadline:
                raise DriverError(f"{txid} has {have} of {confirmations} confirmations")
            # A mempool transaction needs one block to be mined, then one per extra
            # confirmation. Another miner (the devnet timer) may add blocks meanwhile,
            # so recheck after each step instead of mining the whole gap at once.
            need = confirmations - have
            self.mine(min(need, max(self.profile.max_generate, 1)))

    def address(self, address: str) -> dict:
        query = [{"addresses": [address]}]
        return {
            "address": address,
            "balance": self.rpc("getaddressbalance", query),
            "utxos": self.rpc("getaddressutxos", query),
        }

    # --- funding --------------------------------------------------------------

    def fund(self, address: str, zatoshi: int, count: int = 1) -> dict:
        """Pays `count` coins of `zatoshi` to `address` in one unmined transaction."""
        if type(zatoshi) is not int or zatoshi < 1:
            raise DriverError("zatoshi must be a positive integer")
        if type(count) is not int or not 1 <= count <= 50:
            raise DriverError("count must be an integer from 1 to 50")
        if self.profile.funding != "op-true":
            raise DriverError(
                f"{self.profile.name} funds from a funded key, which this driver does not "
                "implement yet: add a funded-key funder and keep the /fund contract"
            )
        if self.funder is None:
            raise DriverError("pass --funder (Zakura's pqnet-smoke built with --to support)")
        with CoinLedger(self.state_dir, self.chain_key()) as ledger:
            last_error = None
            for _ in range(8):
                coin = self.pick_coin(ledger, zatoshi * count)
                ledger.claim(coin, self.run_id, address)
                try:
                    output = run_command(
                        [
                            str(self.funder),
                            "--rpc",
                            self.profile.rpc_url,
                            "--to",
                            address,
                            "--value",
                            str(zatoshi),
                            "--outpoint",
                            coin,
                            *(["--count", str(count)] if count > 1 else []),
                        ],
                        timeout=180,
                    )
                except DriverError as exc:
                    # Another machine or tester spent the coin first. Keep it claimed so
                    # no later run tries it, and take the next one.
                    if _lost_coin(str(exc)):
                        last_error = exc
                        continue
                    raise
                result = json.loads(output.splitlines()[-1])
                ledger.record_txid(coin, result["txid"])
                return {
                    "txid": result["txid"],
                    "outpoint": result["outpoint"],
                    "outpoints": result.get("outpoints", [result["outpoint"]]),
                    "fundedOutpoint": result["funded_outpoint"],
                    "zatoshi": result["value"],
                    "fee": result["fee"],
                }
        raise DriverError(f"no coin could be claimed after 8 tries: {last_error}")

    def claimed_coins(self) -> set:
        """The outpoints runs on this machine have claimed on this chain."""
        with CoinLedger(self.state_dir, self.chain_key()) as ledger:
            return set(ledger.claims)

    def chain_key(self) -> str:
        # Block 1 changes when the chain is reset, which retires the old claims.
        return f"{self.profile.name}-{self.rpc('getblockhash', [1])[:16]}"

    def pick_coin(self, ledger: "CoinLedger", zatoshi: int) -> str:
        tip = self.height()
        # Leave room for the fee and change.
        need = zatoshi + 100_000
        utxos = self.rpc("getaddressutxos", [{"addresses": [OP_TRUE_ADDRESS]}])
        eligible = [
            f"{u['txid']}:{u['outputIndex']}"
            for u in utxos
            if u["height"] + COINBASE_MATURITY <= tip
            and u["satoshis"] >= need
            and not ledger.is_claimed(f"{u['txid']}:{u['outputIndex']}")
        ]
        if not eligible:
            raise DriverError(
                f"no mature unclaimed anyone-can-spend output worth {need} zats at tip {tip}"
            )
        # Random choice keeps runs on different machines from racing for the same coin.
        return random.choice(eligible)


def _lost_coin(message: str) -> bool:
    markers = (
        "already spends the output",
        "spent or does not exist",
        "is not mature",
        "missing inputs",
        "already spent",
        "conflict",
    )
    lowered = message.lower()
    return any(marker.lower() in lowered for marker in markers)


class CoinLedger:
    """Claimed coins per chain, guarded by an exclusive file lock across processes."""

    RETENTION_SECONDS = 3 * 24 * 3600

    def __init__(self, state_dir: Path, chain_key: str):
        state_dir.mkdir(parents=True, exist_ok=True)
        self.lock_path = state_dir / f"{chain_key}.lock"
        self.path = state_dir / f"{chain_key}-claims.json"

    def __enter__(self) -> "CoinLedger":
        self.lock_file = open(self.lock_path, "w")
        fcntl.flock(self.lock_file, fcntl.LOCK_EX)
        self.claims = json.loads(self.path.read_text()) if self.path.exists() else {}
        now = time.time()
        self.claims = {
            coin: claim
            for coin, claim in self.claims.items()
            if now - claim["time"] < self.RETENTION_SECONDS
        }
        return self

    def __exit__(self, *exc: object) -> None:
        pending = self.path.with_suffix(".tmp")
        pending.write_text(json.dumps(self.claims, indent=1, sort_keys=True))
        pending.replace(self.path)
        fcntl.flock(self.lock_file, fcntl.LOCK_UN)
        self.lock_file.close()

    def is_claimed(self, coin: str) -> bool:
        return coin in self.claims

    def claim(self, coin: str, run_id: str, address: str) -> None:
        self.claims[coin] = {"run": run_id, "to": address, "time": time.time()}

    def record_txid(self, coin: str, txid: str) -> None:
        self.claims[coin]["txid"] = txid


def start_lightwalletd_relay(target: str) -> str:
    """Forwards a loopback port to a remote plaintext lightwalletd and returns the
    app-facing URL. The app accepts `http://` endpoints only on localhost."""
    host, port = target.rsplit(":", 1)
    listener = socket.create_server(("127.0.0.1", 0))

    def pump(src: socket.socket, dst: socket.socket) -> None:
        try:
            while data := src.recv(65536):
                dst.sendall(data)
        except OSError:
            pass
        finally:
            for sock in (src, dst):
                try:
                    sock.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass

    def accept() -> None:
        while True:
            client, _ = listener.accept()
            try:
                upstream = socket.create_connection((host, int(port)), timeout=15)
                upstream.settimeout(None)
            except OSError as exc:
                print(f"[bonsai-driver] relay to {target} failed: {exc}", flush=True)
                client.close()
                continue
            for src, dst in ((client, upstream), (upstream, client)):
                threading.Thread(target=pump, args=(src, dst), daemon=True).start()

    threading.Thread(target=accept, daemon=True).start()
    return f"http://127.0.0.1:{listener.getsockname()[1]}"


class ResultLog:
    """Appends property result records (README "Properties and report") as JSON
    lines, one writer at a time."""

    STATUSES = ("pass", "fail", "skip")

    def __init__(
        self, path: Optional[Path], profile: str, run_id: str, scenario: str, log: str
    ):
        self.path = path
        self.profile = profile
        self.run_id = run_id
        self.scenario = scenario
        self.log = log
        self.lock = threading.Lock()

    def record(self, payload: dict) -> dict:
        if self.path is None:
            raise DriverError("this driver was started without --results")
        prop = payload.get("property")
        status = payload.get("status")
        if not isinstance(prop, str) or not prop:
            raise DriverError("a record needs a property ID")
        if status not in self.STATUSES:
            raise DriverError(f"status must be one of {self.STATUSES}, got {status!r}")
        record = {
            "property": prop,
            "status": status,
            "profile": self.profile,
            "layer": "wallet",
            "scenario": self.scenario,
            "evidence": payload.get("evidence") or {},
            "log": self.log,
            "run": self.run_id,
            "time": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        }
        with self.lock, open(self.path, "a") as out:
            out.write(json.dumps(record, sort_keys=True) + "\n")
        return record


class DriverHandler(BaseHTTPRequestHandler):
    chain: Chain
    results: ResultLog
    # The lightwalletd URL the app should use: the profile's own, or a relay to it.
    app_lightwalletd_url: str
    # One chain mutation at a time, so each waits for the indexer's own tip.
    chain_operation_lock = threading.Lock()
    # Values one test file leaves for the next in a multi-file scenario.
    stash: Dict[str, object] = {}

    def do_GET(self) -> None:
        url = urlparse(self.path)
        query = {k: v[-1] for k, v in parse_qs(url.query).items()}
        try:
            if url.path == "/health":
                self.respond(200, {"ok": True})
            elif url.path == "/profile":
                self.respond(
                    200,
                    {
                        **profile_json(self.chain.profile),
                        "appLightwalletdUrl": self.app_lightwalletd_url,
                    },
                )
            elif url.path == "/status":
                self.respond(200, self.chain.status())
            elif url.path == "/identity":
                self.respond(200, self.chain.check_identity())
            elif url.path == "/address":
                self.respond(200, self.chain.address(query["address"]))
            elif url.path == "/tx":
                self.respond(200, self.chain.tx(query["txid"]))
            elif url.path == "/stash":
                key = query["key"]
                if key not in self.stash:
                    raise DriverError(f"nothing stashed under {key!r}")
                self.respond(200, {"key": key, "value": self.stash[key]})
            else:
                self.respond(404, {"error": "not found"})
        except Exception as exc:
            self.respond(500, {"error": str(exc)})

    def do_POST(self) -> None:
        try:
            payload = self.read_json()
            if self.path == "/record":
                self.respond(200, self.results.record(payload))
                return
            if self.path == "/stash":
                self.stash[payload["key"]] = payload["value"]
                self.respond(200, {"key": payload["key"]})
                return
            if self.path == "/fund":
                result = self.chain.fund(payload["address"], payload["zatoshi"])
                self.respond(200, result)
                return
            with self.chain_operation_lock:
                if self.path == "/mine":
                    self.respond(200, {"height": self.chain.mine(payload.get("blocks", 1))})
                elif self.path == "/confirm":
                    self.respond(
                        200, self.chain.confirm(payload["txid"], payload.get("confirmations", 1))
                    )
                else:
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
        print(f"[bonsai-driver] {self.address_string()} - {format % args}", flush=True)


def profile_json(profile: Profile) -> dict:
    return {**asdict(profile), "lightwalletdUrl": profile.lightwalletd_url}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=["serve", "check", "profile", "fund", "mine"])
    parser.add_argument("--profile", choices=sorted(PROFILES), required=True)
    parser.add_argument("--funder", type=Path, default=os.environ.get("BONSAI_FUNDER"))
    parser.add_argument(
        "--state-dir",
        type=Path,
        default=Path(os.environ.get("XDG_CACHE_HOME", Path.home() / ".cache"))
        / "vizor-bonsai-e2e",
    )
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument("--port-file", type=Path)
    parser.add_argument(
        "--results", type=Path, help="serve: append POST /record result records here"
    )
    parser.add_argument("--scenario", default="", help="serve: scenario name for records")
    parser.add_argument("--log", default="", help="serve: the run's log path for records")
    parser.add_argument("--to", help="fund: the address to pay")
    parser.add_argument("--zatoshi", type=int, help="fund: the amount")
    parser.add_argument("--blocks", type=int, default=1, help="mine: the block count")
    args = parser.parse_args()

    profile = PROFILES[args.profile]
    if args.command == "profile":
        print(json.dumps(profile_json(profile)))
        return
    chain = Chain(profile=profile, funder=args.funder, state_dir=args.state_dir)
    if args.command == "check":
        print(json.dumps(chain.check_identity(), indent=1))
        return
    if args.command == "fund":
        print(json.dumps(chain.fund(args.to, args.zatoshi)))
        return
    if args.command == "mine":
        print(json.dumps({"height": chain.mine(args.blocks)}))
        return

    # A run must not start against the wrong chain.
    print(f"[bonsai-driver] identity: {json.dumps(chain.check_identity())}", flush=True)
    DriverHandler.chain = chain
    DriverHandler.results = ResultLog(
        args.results, profile.name, chain.run_id, args.scenario, args.log
    )
    lwd_host = profile.lightwalletd.rsplit(":", 1)[0]
    DriverHandler.app_lightwalletd_url = (
        profile.lightwalletd_url
        if lwd_host in ("127.0.0.1", "localhost")
        else start_lightwalletd_relay(profile.lightwalletd)
    )
    server = ThreadingHTTPServer((args.host, args.port), DriverHandler)
    if args.port_file:
        # Publish the port only after this process has bound its listening socket.
        pending = args.port_file.with_suffix(".tmp")
        pending.write_text(f"{server.server_port}\n")
        pending.replace(args.port_file)
    print(
        f"[bonsai-driver] {profile.name} run {chain.run_id} listening on "
        f"http://{args.host}:{server.server_port}",
        flush=True,
    )
    server.serve_forever()


if __name__ == "__main__":
    try:
        main()
    except DriverError as exc:
        raise SystemExit(f"[bonsai-driver] {exc}")
