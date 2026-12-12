"""Chain-layer checks for scripts/e2e/bonsai-props.py.

Each chain property in integration_test/bonsai/properties.json names a pqnet-smoke case
(`test.case`), or several (`test.cases`) that must each meet its `expect`, and a check
(`test.check`). Zakura's pqnet-smoke builds the case's
transactions offline (`--case NAME`); these checks fund the case's coins with claimed
coinbase coins, submit the transactions with `sendrawtransaction`, and compare the node's
answer with the property's `expect`.

Checks run in phases so a batch mines as little as it can: every case is funded first,
one block confirms all the funding, then every case submits, and one more block confirms
every accepted spend.
"""
import json
import os
import random
import subprocess
import time
import urllib.error
import urllib.request
from pathlib import Path
from typing import Callable, Dict, List, Optional

OP_TRUE_ADDRESS = "t2SRyAR26tXTnZHfpa3jPqeyYmxCbAZxUnh"
COINBASE_MATURITY = 100
# The v7 version group ID, 0x8787A320, and the draft placeholder 0xFFFFFFF7 it replaced, as
# serialized: little-endian, after the 4-byte header.
V7_GROUP_ID = bytes.fromhex("20a38787")
DRAFT_V7_GROUP_ID = bytes.fromhex("f7ffffff")


class CheckError(RuntimeError):
    pass


def now() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


class ChainContext:
    """What a chain check gets: the driver's Chain, the funder and a log."""

    def __init__(self, chain, funder: Path, log_path: Path):
        self.chain = chain
        self.funder = funder
        self.log_path = log_path
        # One key seed range per run, so runs never share case addresses.
        self.seed = random.randrange(1 << 40, 1 << 60)

    def log(self, message: str) -> None:
        with open(self.log_path, "a") as out:
            out.write(f"{now()} {message}\n")

    def rpc(self, method: str, params: Optional[list] = None, timeout: int = 120):
        return self.chain.rpc(method, params or [], timeout=timeout)

    def smoke(self, *args: str) -> dict:
        """Runs pqnet-smoke and returns the JSON object on its last stdout line."""
        command = [str(self.funder), "--rpc", self.chain.profile.rpc_url, *args]
        # pqnet-smoke reads an online run's network from the node and takes `--testnet`
        # only beside `--case` or `--address-only`.
        if not self.chain.profile.regtest and ("--case" in args or "--address-only" in args):
            command.append("--testnet")
        self.log("$ " + " ".join(command))
        result = subprocess.run(command, text=True, capture_output=True, timeout=600)
        if result.returncode != 0:
            self.log(f"exit {result.returncode}\n{result.stderr}")
            raise CheckError(
                f"pqnet-smoke {' '.join(args[:2])} failed ({result.returncode}): "
                f"{(result.stderr or result.stdout).strip()[-600:]}"
            )
        reply = json.loads(result.stdout.strip().splitlines()[-1])
        # Raw transactions are large; log their shape, not their bytes.
        self.log(json.dumps(_without_raw(reply))[:2000])
        return reply

    def submit(self, raw_hex: str) -> dict:
        """Sends a raw transaction. Returns {accepted, txid} or {accepted, error}.

        A PQ input whose coin is not in the best chain parks for up to 60 s before the
        node answers, so the timeout is longer than that."""
        started = time.monotonic()
        try:
            txid = self.rpc("sendrawtransaction", [raw_hex], timeout=150)
            result = {"accepted": True, "txid": txid}
        except Exception as exc:  # the driver raises DriverError carrying the RPC error
            result = {"accepted": False, "error": str(exc)}
        result["seconds"] = round(time.monotonic() - started, 1)
        self.log(f"sendrawtransaction -> {json.dumps(result)[:1200]}")
        return result


def _without_raw(value):
    if isinstance(value, dict):
        return {k: ("<hex>" if k == "raw" else _without_raw(v)) for k, v in value.items()}
    if isinstance(value, list):
        return [_without_raw(v) for v in value]
    return value


def check_expectation(prop: dict, submitted: dict) -> None:
    """Raises CheckError unless `submitted` matches the property's expected outcome."""
    expect = prop["expect"]
    if expect["outcome"] == "accepted":
        if not submitted["accepted"]:
            raise CheckError(f"expected acceptance, got: {submitted['error']}")
        return
    if submitted["accepted"]:
        raise CheckError("expected a rejection, but the node accepted the transaction")
    wanted = expect.get("error_contains")
    if wanted and wanted.lower() not in submitted["error"].lower():
        raise CheckError(f"rejected, but with {submitted['error']!r}; expected {wanted!r}")


class Run:
    """One chain property's state across the phases."""

    def __init__(self, prop: dict, case: str, seed: int):
        self.prop = prop
        self.case = case
        self.check = prop["test"]["check"]
        self.seed = seed
        self.evidence: dict = {"case": self.case, "seed": seed}
        self.coins: List[str] = []
        self.funding_txid: Optional[str] = None
        # Accepted spends, as txid -> the raw transaction pqnet-smoke built.
        self.accepted: Dict[str, str] = {}
        self.status: Optional[str] = None

    def fail(self, message: str) -> None:
        self.evidence["error"] = message
        self.status = "fail"

    def accept(self, submitted: dict, tx: dict) -> None:
        """Records an accepted spend, which must be the transaction pqnet-smoke built."""
        if submitted["txid"] != tx["txid"]:
            raise CheckError(f"the node accepted {submitted['txid']}, not the built {tx['txid']}")
        self.accepted[tx["txid"]] = tx["raw"]


# Checks that fund the case's coins and confirm them before building.
FUNDED = {
    "submit",
    "nsm-accounting",
    "double-spend-mempool",
    "double-spend-mined",
    "group-id",
    "mixed-inputs",
    "witness-retry",
    "lock-boundary",
}


def cases_of(prop: dict) -> List[str]:
    """The pqnet-smoke cases a property runs: `test.cases`, or its one `test.case`."""
    return prop["test"].get("cases") or [prop["test"]["case"]]


def _merge(runs: List[Run]) -> Run:
    """One property's result from its cases' runs: a pass only if every case passed."""
    if len(runs) == 1:
        return runs[0]
    merged = Run(runs[0].prop, "+".join(r.case for r in runs), runs[0].seed)
    merged.evidence = {"cases": {r.case: r.evidence for r in runs}}
    failed = [r for r in runs if r.status != "pass"]
    if failed:
        merged.fail("; ".join(f"{r.case}: {r.evidence.get('error')}" for r in failed))
    else:
        merged.status = "pass"
    return merged


def run_chain_checks(ctx: ChainContext, props: List[dict]) -> List[Run]:
    """Runs every property's cases in phases and returns one merged run per property."""
    runs = []
    for prop in props:
        for case in cases_of(prop):
            runs.append(Run(prop, case, ctx.seed + 100 * len(runs)))
    _fund_all(ctx, [r for r in runs if r.check in FUNDED])
    _confirm(ctx, [r.funding_txid for r in runs if r.check in FUNDED and r.funding_txid])
    for run in runs:
        if run.status:
            continue
        ctx.log(f"--- {run.prop['id']} {run.case} ({run.check})")
        try:
            CHECKS[run.check](ctx, run)
        except CheckError as exc:
            run.fail(str(exc))
        except Exception as exc:  # a harness error is a failure with its message
            run.fail(f"{type(exc).__name__}: {exc}")
    # Accepted spends must also be valid in a block, byte for byte as built.
    _confirm(ctx, [txid for r in runs if not r.status for txid in r.accepted])
    for run in runs:
        if run.status:
            continue
        heights = {}
        for txid, raw in run.accepted.items():
            state = ctx.chain.tx(txid)
            if not state.get("confirmations"):
                run.fail(f"accepted {txid} was not mined in the next block")
                break
            if ctx.rpc("getrawtransaction", [txid, 0]) != raw:
                run.fail(f"mined {txid} differs from the transaction pqnet-smoke built")
                break
            heights[txid] = state["height"]
        if run.status:
            continue
        if heights:
            run.evidence["minedHeights"] = heights
        run.status = "pass"
    by_prop: Dict[str, List[Run]] = {}
    for run in runs:
        by_prop.setdefault(run.prop["id"], []).append(run)
    return [_merge(group) for group in by_prop.values()]


def _mature_unclaimed_coins(ctx: ChainContext) -> int:
    tip = ctx.chain.height()
    utxos = ctx.rpc("getaddressutxos", [{"addresses": [OP_TRUE_ADDRESS]}])
    from_ledger = ctx.chain.claimed_coins()
    return sum(
        1
        for u in utxos
        if u["height"] + COINBASE_MATURITY <= tip
        and f"{u['txid']}:{u['outputIndex']}" not in from_ledger
    )


def _fund_all(ctx: ChainContext, runs: List[Run]) -> None:
    # A private chain mines enough blocks to mature a coin per case. The shared devnet
    # already has hundreds, and mining there is kept to what a check needs.
    if ctx.chain.profile.name == "local":
        short = len(runs) + 2 - _mature_unclaimed_coins(ctx)
        if short > 0:
            ctx.log(f"mining {short} blocks to mature a coin per case")
            ctx.chain.mine(short)
    for run in runs:
        try:
            info = ctx.smoke("--case", run.case, "--address-only", "--seed", str(run.seed))
            if not info["address"]:
                raise CheckError(f"case {run.case} has no PQ address to fund")
            funded = ctx.chain.fund(info["address"], info["value"], info["coins"])
            run.funding_txid = funded["txid"]
            run.coins = [f"{outpoint}:{info['value']}" for outpoint in funded["outpoints"]]
            run.evidence["fundingTxid"] = funded["txid"]
        except Exception as exc:
            run.fail(f"funding failed: {exc}")


def _confirm(ctx: ChainContext, txids: List[str]) -> None:
    """Mines until every listed transaction has a confirmation; usually one block."""
    for txid in txids:
        ctx.chain.confirm(txid, 1)


def _build(ctx: ChainContext, run: Run, coins: List[str], *extra: str) -> List[dict]:
    reply = ctx.smoke(
        "--case", run.case, "--seed", str(run.seed), *[a for c in coins for a in ("--coins", c)], *extra
    )
    txs = reply["txs"]
    run.evidence["txs"] = [
        {k: tx[k] for k in ("label", "txid", "bytes", "pq_input_script_bytes", "pq_output_values")}
        for tx in txs
    ]
    # The property's `test.tx` pins what the case must build, so a node answer is evidence
    # about that exact transaction: its size, PQ input script sizes or PQ output values.
    for key, wanted in run.prop["test"].get("tx", {}).items():
        built = [tx[key] for tx in txs]
        if any(value != wanted for value in built):
            raise CheckError(f"pqnet-smoke built {key} {built}, expected {wanted}")
    return txs


def check_submit(ctx: ChainContext, run: Run) -> None:
    """Submits the case's one transaction and compares the answer with `expect`."""
    tx = _build(ctx, run, run.coins)[0]
    submitted = ctx.submit(tx["raw"])
    run.evidence["submitted"] = submitted
    check_expectation(run.prop, submitted)
    if submitted["accepted"]:
        run.accept(submitted, tx)


def check_group_id(ctx: ChainContext, run: Run) -> None:
    """The case's spend carries the final v7 version group ID. The same bytes with the draft
    ID are rejected (compared with `expect`), and the spend as built is accepted."""
    tx = _build(ctx, run, run.coins)[0]
    raw = bytes.fromhex(tx["raw"])
    run.evidence["groupId"] = raw[4:8][::-1].hex()
    if raw[4:8] != V7_GROUP_ID:
        raise CheckError(f"pqnet-smoke built version group ID 0x{raw[4:8][::-1].hex()}, not 0x8787a320")
    draft = ctx.submit((raw[:4] + DRAFT_V7_GROUP_ID + raw[8:]).hex())
    run.evidence["draftIdSubmitted"] = draft
    check_expectation(run.prop, draft)
    submitted = ctx.submit(tx["raw"])
    run.evidence["submitted"] = submitted
    if not submitted["accepted"]:
        raise CheckError(f"the spend with the final ID was rejected: {submitted['error']}")
    run.accept(submitted, tx)


def check_double_spend_mempool(ctx: ChainContext, run: Run) -> None:
    """The first spend enters the mempool; a different second spend of the coin does not."""
    first, second = _build(ctx, run, run.coins)
    one = ctx.submit(first["raw"])
    if not one["accepted"]:
        raise CheckError(f"the first spend was rejected: {one['error']}")
    run.accept(one, first)
    two = ctx.submit(second["raw"])
    run.evidence["submitted"] = {"first": one, "second": two}
    check_expectation(run.prop, two)


def check_double_spend_mined(ctx: ChainContext, run: Run) -> None:
    """After the first spend is mined, a second spend of the coin is rejected."""
    first, second = _build(ctx, run, run.coins)
    one = ctx.submit(first["raw"])
    if not one["accepted"]:
        raise CheckError(f"the first spend was rejected: {one['error']}")
    run.accept(one, first)
    ctx.chain.confirm(one["txid"], 1)
    two = ctx.submit(second["raw"])
    run.evidence["submitted"] = {"first": one, "second": two}
    run.evidence["firstHeight"] = ctx.chain.tx(one["txid"])["height"]
    check_expectation(run.prop, two)


def check_chained_spend(ctx: ChainContext, run: Run) -> None:
    """Spends a PQ coin whose funding is still in the mempool, then sends the identical
    spend again once the funding is mined, which must be accepted.

    It funds its coin here, after the batch's funding block, so the funding stays unmined."""
    _fund_all(ctx, [run])
    if run.status:
        raise CheckError(run.evidence["error"])
    if ctx.chain.tx(run.funding_txid).get("confirmations"):
        raise CheckError("the funding was mined before the spend was sent")
    tx = _build(ctx, run, run.coins)[0]
    submitted = ctx.submit(tx["raw"])
    run.evidence["submitted"] = submitted
    # Mine the funding afterwards, so the chain does not keep an unmined claimed coin.
    ctx.chain.confirm(run.funding_txid, 1)
    check_expectation(run.prop, submitted)
    if submitted["accepted"]:
        run.accept(submitted, tx)
        return
    # The rejection was about the unmined funding, not the spend: the same bytes now pass.
    retried = ctx.submit(tx["raw"])
    # The node resends every sent transaction on each new tip for a few blocks, so it may
    # have admitted the identical spend before this resend. The mined bytes are checked later.
    if not retried["accepted"] and tx["txid"] in ctx.rpc("getrawmempool"):
        retried = {**retried, "accepted": True, "txid": tx["txid"], "admittedByNodeResend": True}
    run.evidence["retriedAfterFunding"] = retried
    if not retried["accepted"]:
        raise CheckError(f"the identical spend was rejected after its funding was mined: {retried['error']}")
    run.accept(retried, tx)


def check_mixed_inputs(ctx: ChainContext, run: Run) -> None:
    """Spends the case's PQ coin together with its funding transaction's legacy change,
    output 0 to the OP_TRUE address, in one transaction."""
    change = ctx.rpc("getrawtransaction", [run.funding_txid, 1])["vout"][0]
    if OP_TRUE_ADDRESS not in (change.get("scriptPubKey", {}).get("addresses") or []):
        raise CheckError(f"output 0 of funding {run.funding_txid} does not pay the OP_TRUE address")
    tx = _build(ctx, run, run.coins + [f"{run.funding_txid}:0:{change['valueZat']}"])[0]
    submitted = ctx.submit(tx["raw"])
    run.evidence["submitted"] = submitted
    check_expectation(run.prop, submitted)
    if submitted["accepted"]:
        run.accept(submitted, tx)


def check_witness_retry(ctx: ChainContext, run: Run) -> None:
    """Submits a spend with a corrupted signature, then the correct spend with the same
    transaction ID, which must be compared with `expect`."""
    bad, good = _build(ctx, run, run.coins)
    if bad["txid"] != good["txid"]:
        raise CheckError(f"the two spends have different IDs: {bad['txid']} and {good['txid']}")
    first = ctx.submit(bad["raw"])
    if first["accepted"]:
        raise CheckError("the spend with the corrupted signature was accepted")
    second = ctx.submit(good["raw"])
    run.evidence["submitted"] = {"bad": first, "good": second}
    check_expectation(run.prop, second)
    if second["accepted"]:
        run.accept(second, good)


def check_lock_boundary(ctx: ChainContext, run: Run) -> None:
    """With a non-final sequence, lock height tip+1 (the next block's height) is rejected and
    lock height tip is compared with `expect`. A block found between reading the tip and
    submitting moves the boundary, so the pair is retried once."""
    for _ in range(2):
        tip = ctx.chain.height()
        early = _build(ctx, run, run.coins, "--lock-height", str(tip + 1))[0]
        locked = ctx.submit(early["raw"])
        moved = ctx.chain.height() != tip
        if not moved:
            break
    run.evidence["tip"] = tip
    run.evidence["atNextHeight"] = locked
    if locked["accepted"] or "is locked until" not in locked["error"]:
        raise CheckError(f"lock height {tip + 1} at tip {tip} expected a lock time rejection, got {locked}")
    tx = _build(ctx, run, run.coins, "--lock-height", str(tip))[0]
    submitted = ctx.submit(tx["raw"])
    run.evidence["submitted"] = submitted
    check_expectation(run.prop, submitted)
    if submitted["accepted"]:
        run.accept(submitted, tx)


def _coinbase_op_true_output(ctx: ChainContext, height: int) -> dict:
    """The OP_TRUE output of the coinbase at `height`, as {outpoint, value}."""
    block = ctx.rpc("getblock", [ctx.rpc("getblockhash", [height]), 1])
    coinbase = ctx.rpc("getrawtransaction", [block["tx"][0], 1])
    for vout in coinbase["vout"]:
        addresses = vout.get("scriptPubKey", {}).get("addresses") or []
        if OP_TRUE_ADDRESS in addresses:
            return {"outpoint": f"{coinbase['txid']}:{vout['n']}", "value": vout["valueZat"]}
    raise CheckError(f"the coinbase at {height} pays no OP_TRUE output")


def check_coinbase_immature(ctx: ChainContext, run: Run) -> None:
    """Spends a coinbase output 50 blocks before it matures."""
    tip = ctx.chain.height()
    height = tip - (COINBASE_MATURITY - 50)
    coin = _coinbase_op_true_output(ctx, height)
    run.evidence.update({"coinbaseHeight": height, "tip": tip, "coin": coin["outpoint"]})
    tx = _build(ctx, run, [f"{coin['outpoint']}:{coin['value']}"])[0]
    submitted = ctx.submit(tx["raw"])
    run.evidence["submitted"] = submitted
    check_expectation(run.prop, submitted)


def check_coinbase_boundary(ctx: ChainContext, run: Run) -> None:
    """A coinbase output from height C is rejected at tip C+98 and accepted at C+99.

    It needs a chain nobody else mines: `local`, or the devnet with its miner timer stopped."""
    tip = ctx.chain.height()
    height = tip - (COINBASE_MATURITY - 2)
    coin = _coinbase_op_true_output(ctx, height)
    tx = _build(ctx, run, [f"{coin['outpoint']}:{coin['value']}"])[0]
    early = ctx.submit(tx["raw"])
    ctx.chain.mine(1)
    late = ctx.submit(tx["raw"])
    run.evidence.update(
        {"coinbaseHeight": height, "coin": coin["outpoint"], "atTip": {str(tip): early, str(tip + 1): late}}
    )
    if early["accepted"] or "immature" not in early["error"]:
        raise CheckError(f"at tip C+98 expected an immature-spend rejection, got {early}")
    check_expectation(run.prop, late)
    run.accept(late, tx)


# `valuePoolDeltas` bundle types in verbose v7 transactions (ZIP 248).
COINBASE_BUNDLE = 1
FEE_BUNDLE = 5
NSM_BUNDLE = 6
# The FDLDF lockbox's ID in a v7 coinbase's deposits (ZIP 1018).
FDLDF_LOCKBOX = 1


def _block_accounting(ctx: ChainContext, height: int, url: Optional[str] = None) -> dict:
    """Checks block `height`'s NSM and supply accounting against its transactions.

    The NSM balance grows by every removal the block's transactions and coinbase state,
    plus ZIP 235's 60% of the block's fees, which the coinbase's fee delta totals. The
    chain supply grows by the subsidy less that. Returns what it compared."""
    def rpc(method, params):
        return _rpc_at(url, method, params) if url else ctx.rpc(method, params)

    block = rpc("getblock", [str(height), 1])
    prev = rpc("getblock", [str(height - 1), 1])
    removed = fees = 0
    subsidy = None
    deposits = {}
    for txid in block["tx"]:
        tx = rpc("getrawtransaction", [txid, 1])
        for delta in tx.get("valuePoolDeltas", []):
            if delta["bundleType"] == NSM_BUNDLE:
                removed -= delta["valueZat"]
        if tx.get("coinbase"):
            subsidy = tx["coinbase"]["blockSubsidyZat"]
            fees = sum(d["valueZat"] for d in tx["valuePoolDeltas"] if d["bundleType"] == FEE_BUNDLE)
            deposits = {d["lockboxId"]: d["valueZat"] for d in tx["coinbase"].get("lockboxDeposits", [])}
    pools = {p["id"]: p.get("valueDeltaZat") for p in block["valuePools"]}
    nsm_delta = block["nsmValueBalance"]["valueDeltaZat"]
    supply_delta = block["chainSupply"]["chainValueZat"] - prev["chainSupply"]["chainValueZat"]
    found = {
        "height": height, "removed": removed, "fees": fees, "subsidy": subsidy,
        "nsmDelta": nsm_delta, "supplyDelta": supply_delta, "deposits": deposits,
        "fdldfDelta": pools.get("fdldf"), "lockboxDelta": pools.get("lockbox"),
    }
    if subsidy is None:
        raise CheckError(f"block {height} has no v7 coinbase: {found}")
    if nsm_delta != removed + fees * 6 // 10:
        raise CheckError(f"NSM grew {nsm_delta}, expected removals plus 60% of fees: {found}")
    if supply_delta != subsidy - nsm_delta:
        raise CheckError(f"chain supply grew {supply_delta}, expected subsidy less NSM: {found}")
    if pools.get("fdldf") != deposits.get(FDLDF_LOCKBOX, 0):
        raise CheckError(f"the fdldf pool moved {pools.get('fdldf')}, not the FDLDF deposit: {found}")
    return found


def check_nsm_accounting(ctx: ChainContext, run: Run) -> None:
    """Submits the case's transaction, which removes value with its NSM delta, mines it,
    and checks its block's NSM and supply accounting."""
    tx = _build(ctx, run, run.coins)[0]
    submitted = ctx.submit(tx["raw"])
    run.evidence["submitted"] = submitted
    check_expectation(run.prop, submitted)
    if not submitted["accepted"]:
        return
    ctx.chain.confirm(tx["txid"], 1)
    height = ctx.chain.tx(tx["txid"])["height"]
    deltas = ctx.rpc("getrawtransaction", [tx["txid"], 1]).get("valuePoolDeltas", [])
    stated = -sum(d["valueZat"] for d in deltas if d["bundleType"] == NSM_BUNDLE)
    wanted = run.prop["test"].get("removal")
    if wanted is not None and stated != wanted:
        raise CheckError(f"the transaction states a {stated}-zat removal, expected {wanted}")
    run.evidence["accounting"] = _block_accounting(ctx, height)
    run.accept(submitted, tx)


def check_coinbase_block(ctx: ChainContext, run: Run) -> None:
    """Mines one block whose coinbase pqnet-smoke edits (`test.coinbase` gives its
    arguments), then checks the block was accepted and its accounting. With `test.pq`, the
    coinbase pays a PQ output to the case's address, and the block's coinbase must hold it."""
    args = list(run.prop["test"].get("coinbase", []))
    if run.prop["test"].get("pq"):
        info = ctx.smoke("--case", run.case, "--address-only", "--seed", str(run.seed))
        args += ["--coinbase-to", info["address"]]
    mined = ctx.smoke("--coinbase-block", *args)
    run.evidence["block"] = mined
    # On a Testnet fork other miners may extend the chain while the block is solved, so
    # it lands at the height pqnet-smoke reports, not necessarily one above the old tip.
    height = mined["height"]
    if mined.get("submitblock") is not None or ctx.chain.height() < height:
        raise CheckError(f"the block was not accepted: {mined}")
    if ctx.rpc("getblockhash", [height]) != mined["hash"]:
        raise CheckError(f"the chain at {height} is not the submitted block {mined['hash']}")
    accounting = _block_accounting(ctx, height)
    run.evidence["accounting"] = accounting
    removal = run.prop["test"].get("removal", 0)
    if accounting["removed"] != removal:
        raise CheckError(f"the block removed {accounting['removed']}, expected {removal}")
    if run.prop["test"].get("fdldf") and not accounting["deposits"].get(FDLDF_LOCKBOX):
        raise CheckError(f"the coinbase made no FDLDF deposit: {accounting}")
    if run.prop["test"].get("pq"):
        coinbase = ctx.rpc("getrawtransaction", [mined["coinbase"]["txid"], 1])
        if not mined["coinbase"]["pq_outputs"] or coinbase.get("vout"):
            raise CheckError(f"the coinbase does not pay only a PQ output: {mined['coinbase']}")
        run.evidence["pqCoinbase"] = {k: coinbase[k] for k in ("txid", "pqvout") if k in coinbase}
    run.status = "pass"


def check_pq_coinbase_boundary(ctx: ChainContext, run: Run) -> None:
    """A coinbase pays the case's PQ address at height C. Its spend is rejected at tip C+98
    and accepted at C+99 (spendable in block C+100), as for a legacy coinbase coin.

    Where the test mines with `generate` it steps the tip itself, so no other miner may
    extend the chain (`local`, or the devnet with its miner timer stopped). Elsewhere it
    submits the moment each tip arrives (see `_submit_at_tip`)."""
    info = ctx.smoke("--case", run.case, "--address-only", "--seed", str(run.seed))
    mined = ctx.smoke("--coinbase-block", "--coinbase-to", info["address"])
    if mined.get("submitblock") is not None:
        raise CheckError(f"the PQ coinbase block was not accepted: {mined}")
    height = mined["height"]
    value = mined["coinbase"]["pq_outputs"][0]
    # A PQ coin's index follows the transaction's legacy outputs, and this coinbase has none.
    coin = f"{mined['coinbase']['txid']}:0:{value}"
    if ctx.chain.profile.blocks != "generate":
        tx = _build(ctx, run, [coin])[0]
        early = _submit_at_tip(ctx, height + COINBASE_MATURITY - 2, tx["raw"])
        late = _submit_at_tip(ctx, height + COINBASE_MATURITY - 1, tx["raw"])
        run.evidence.update({"coinbaseHeight": height, "coin": coin,
                             "atTip": {str(height + 98): early, str(height + 99): late}})
        if early["accepted"] or "immature" not in early["error"]:
            raise CheckError(f"at tip C+98 expected an immature-spend rejection, got {early}")
        check_expectation(run.prop, late)
        run.accept(late, tx)
        return
    while ctx.chain.height() < height + COINBASE_MATURITY - 2:
        ctx.chain.mine(1)
    if ctx.chain.height() != height + COINBASE_MATURITY - 2:
        raise CheckError(f"another miner moved the tip past C+98 ({ctx.chain.height()})")
    tx = _build(ctx, run, [coin])[0]
    early = ctx.submit(tx["raw"])
    ctx.chain.mine(1)
    late = ctx.submit(tx["raw"])
    run.evidence.update({"coinbaseHeight": height, "coin": coin,
                         "atTip": {str(height + 98): early, str(height + 99): late}})
    if early["accepted"] or "immature" not in early["error"]:
        raise CheckError(f"at tip C+98 expected an immature-spend rejection, got {early}")
    check_expectation(run.prop, late)
    run.accept(late, tx)


def _submit_at_tip(ctx: ChainContext, tip: int, raw: str) -> dict:
    """On a chain other miners extend, waits for the tip to reach `tip`, submits `raw` at
    once, and fails unless the tip was still `tip` after the answer."""
    deadline = time.monotonic() + 3600
    while (current := ctx.chain.height()) < tip:
        if time.monotonic() > deadline:
            raise CheckError(f"the chain stayed at {current}, below {tip}")
        time.sleep(0.5)
    if current != tip:
        raise CheckError(f"the tip passed {tip} before the submission ({current})")
    result = ctx.submit(raw)
    if (after := ctx.chain.height()) != tip:
        raise CheckError(f"a block arrived during the submission at tip {tip} (now {after})")
    return {**result, "tip": tip}


def _rpc_at(url: str, method: str, params: Optional[list] = None):
    """Calls a JSON-RPC method on a node other than the profile's."""
    body = json.dumps({"jsonrpc": "1.0", "id": "bonsai-props", "method": method, "params": params or []})
    request = urllib.request.Request(url, data=body.encode(), headers={"content-type": "text/plain"})
    try:
        with urllib.request.urlopen(request, timeout=150) as response:
            reply = json.load(response)
    except urllib.error.HTTPError as exc:
        reply = json.load(exc)
    if reply.get("error"):
        raise CheckError(f"{method}: {reply['error']}")
    return reply["result"]


def check_nu8_boundary(ctx: ChainContext, run: Run) -> None:
    """Submits the case's v7 transaction to a second local Regtest node, at
    `BONSAI_PRENU8_RPC`, whose NU8 activation is still ahead: once a block before NU8,
    where it must be rejected, and again with NU8 active at the next block, where it must
    be accepted, mined, and accounted for (see `_block_accounting`).

    The case spends an `OP_TRUE` coinbase coin of that node, so it needs no funding. Its
    statement says what each answer shows."""
    url = os.environ.get("BONSAI_PRENU8_RPC")
    if not url:
        raise CheckError("BONSAI_PRENU8_RPC names no second node with NU8 ahead")
    info = _rpc_at(url, "getblockchaininfo")
    activation = next(u["activationheight"] for u in info["upgrades"].values() if u["name"] == "NU8")
    tip = info["blocks"]
    if tip + 1 >= activation:
        raise CheckError(f"NU8 activates at {activation}, not ahead of tip {tip}")
    height = tip - COINBASE_MATURITY
    coinbase = _rpc_at(url, "getrawtransaction", [_rpc_at(url, "getblock", [str(height), 1])["tx"][0], 1])
    out = next(v for v in coinbase["vout"] if OP_TRUE_ADDRESS in (v.get("scriptPubKey", {}).get("addresses") or []))
    coin = f"{coinbase['txid']}:{out['n']}:{out['valueZat']}"
    tx = _build(ctx, run, [coin])[0]

    def submit() -> dict:
        try:
            return {"accepted": True, "txid": _rpc_at(url, "sendrawtransaction", [tx["raw"]])}
        except CheckError as exc:
            return {"accepted": False, "error": str(exc)}

    before = submit()
    _rpc_at(url, "generate", [activation - 1 - tip])
    after = submit()
    run.evidence.update({"node": url, "nu8": activation, "coin": coin,
                         "atTip": {str(tip): before, str(activation - 1): after}})
    if before["accepted"]:
        raise CheckError(f"accepted at tip {tip}, before NU8 at {activation}")
    if not after["accepted"]:
        raise CheckError(f"rejected with NU8 active at the next block: {after['error']}")
    _rpc_at(url, "generate", [1])
    mined = _rpc_at(url, "getrawtransaction", [tx["txid"], 1])
    if mined.get("height") != activation:
        raise CheckError(f"not mined in the first NU8 block {activation}: {mined.get('height')}")
    if mined["hex"] != tx["raw"]:
        raise CheckError("the mined transaction differs from the one pqnet-smoke built")
    run.evidence["accounting"] = _block_accounting(ctx, activation, url)
    run.status = "pass"


def check_pool_accounting(ctx: ChainContext, run: Run) -> None:
    """Mines one block with the node's own template and checks its value pools: the node
    reports all seven, including `fdldf`, and the block's accounting holds (see
    `_block_accounting`). `test.fdldf_numerator` is the FDLDF share, in hundredths of the
    subsidy, that the local node's funding stream configures."""
    ctx.chain.mine(1)
    tip = ctx.chain.height()
    pools = [p["id"] for p in ctx.rpc("getblockchaininfo")["valuePools"]]
    accounting = _block_accounting(ctx, tip)
    run.evidence.update({"pools": pools, "accounting": accounting})
    if len(pools) != 7 or "fdldf" not in pools:
        raise CheckError(f"getblockchaininfo lists {pools}, expected 7 pools with fdldf")
    numerator = run.prop["test"].get("fdldf_numerator")
    deposit = accounting["deposits"].get(FDLDF_LOCKBOX, 0)
    if numerator is not None and deposit != accounting["subsidy"] * numerator // 100:
        raise CheckError(f"FDLDF deposit {deposit}, expected {numerator}% of the subsidy: {accounting}")
    if not deposit:
        raise CheckError(f"the coinbase made no FDLDF deposit: {accounting}")
    run.status = "pass"


def check_profile_smoke(ctx: ChainContext, run: Run) -> None:
    """Runs pqnet-smoke's ordinary fund-and-spend run with `test.args` (such as
    `--profile high-volume`): it funds a PQ coin, spends it, mines both, and checks the
    address index, exiting nonzero on any failure."""
    reply = ctx.smoke(*run.prop["test"].get("args", []), "--seed", str(run.seed))
    run.evidence["smoke"] = {k: reply[k] for k in ("pq_address", "funding_txid", "spend_txid", "pq_value") if k in reply}
    for label in ("funding_txid", "spend_txid"):
        raw = ctx.rpc("getrawtransaction", [reply[label], 1])
        run.evidence[label.replace("_txid", "Size")] = raw.get("size")
        if not raw.get("confirmations"):
            raise CheckError(f"{label} {reply[label]} is not mined")
    run.status = "pass"


CHECKS: Dict[str, Callable[[ChainContext, Run], None]] = {
    "submit": check_submit,
    "group-id": check_group_id,
    "double-spend-mempool": check_double_spend_mempool,
    "double-spend-mined": check_double_spend_mined,
    "chained-spend": check_chained_spend,
    "mixed-inputs": check_mixed_inputs,
    "witness-retry": check_witness_retry,
    "lock-boundary": check_lock_boundary,
    "coinbase-immature": check_coinbase_immature,
    "coinbase-boundary": check_coinbase_boundary,
    "nsm-accounting": check_nsm_accounting,
    "coinbase-block": check_coinbase_block,
    "pq-coinbase-boundary": check_pq_coinbase_boundary,
    "nu8-boundary": check_nu8_boundary,
    "pool-accounting": check_pool_accounting,
    "profile-smoke": check_profile_smoke,
}
