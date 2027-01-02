"""Run ordinary and hybrid transfers with one reserved all-pools wallet on the shared NU9 fork.

Read the test phrase from stdin. Save public receipts to results.json before
authorizing each broadcast. Reopening a run verifies signed IDs without resending.
report.html is a standalone view of the journal, including incomplete checks.
"""

import argparse
import datetime
import fcntl
import getpass
import html
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import urllib.request
from pathlib import Path

from invariants import FLOWS, HYBRID, PARENTS, complete, expected
from report import render, verdict

HERE = Path(__file__).resolve().parent
DRIVER = HERE / "target/release/vizor-nu9-e2e"
DEVNET = "https://nu9-devnet.valargroup.dev/api/status"
EXPLORER = "https://lab.zecblock.com"
SYNC_SECONDS = 60


def now():
    return datetime.datetime.now(datetime.UTC).isoformat(timespec="seconds")


def read(url):
    with urllib.request.urlopen(url, timeout=15) as response:
        if response.url != url:
            raise RuntimeError("Unexpected redirect")
        return response.read().decode()


def network(generation):
    """Read the devnet's status once its nodes agree.

    They differ for some seconds around most blocks, so wait for that to pass. A reset or
    another upgrade stops the run at once.
    """
    deadline = time.monotonic() + SYNC_SECONDS
    while True:
        try:
            data = json.loads(read(DEVNET))
        except OSError:
            if time.monotonic() >= deadline:
                raise
            time.sleep(2)
            continue
        chain = data["network"]
        if (
            chain["generation"] != generation
            or chain["network"] != "Testnet fork"
            or chain["schedule"]["NU9"] != 4795153
            or chain["branch"] != "3d9f4c21"
            or chain["upgrade"] != "NU9"
        ):
            raise RuntimeError("Devnet changed. Check the reservation.")
        if chain["synced"]:
            return data
        if time.monotonic() >= deadline:
            raise RuntimeError("The devnet's nodes stayed out of sync.")
        time.sleep(2)


def page_text(url):
    body = re.sub(
        r"<(script|style)\b[^>]*>.*?</\1>",
        " ",
        read(url),
        flags=re.DOTALL | re.IGNORECASE,
    )
    # Only the status badge counts. The navigation also says "Confirmed transactions".
    body = re.sub(r'<span class="badge-text">Confirmed</span>', " CONFIRMED ", body)
    return " ".join(html.unescape(re.sub("<[^>]*>", " ", body)).split())


def check_explorer(tx, block, receipt, checks=None):
    transaction = re.search(
        r"Zcash Transaction ([0-9a-f]{64}) Included in canonical Zcash block #([\d,]+)\.",
        tx,
    )
    canonical = re.search(
        r"Zcash Block #([\d,]+) CANONICAL This block is part of the canonical Zcash chain\. Full block hash: ([0-9a-f]{64})\b",
        block,
    )
    results = {
        "confirmed": bool(transaction and re.search(r"\bCONFIRMED\b", tx)),
        "canonical": bool(canonical),
    }
    if transaction:
        results["txid"] = transaction[1] == receipt["id"]
        results["tx_height"] = int(transaction[2].replace(",", "")) == receipt["height"]
    if canonical:
        results["block_hash"] = canonical[2] == receipt["hash"]
        results["block_height"] = (
            int(canonical[1].replace(",", "")) == receipt["height"]
        )
    if checks is not None:
        checks.update(results)
    if not results["confirmed"] or not canonical:
        raise ValueError("Explorer has not confirmed both pages")
    if not all(results.values()):
        raise RuntimeError(
            "Explorer transaction, height or canonical block hash disagrees"
        )
    return {
        "id": transaction[1],
        "height": receipt["height"],
        "hash": canonical[2],
        "at": now(),
    }


def explorer(receipt, checks):
    deadline = time.monotonic() + 180
    while True:
        try:
            return check_explorer(
                page_text(f"{EXPLORER}/tx/{receipt['id']}"),
                page_text(f"{EXPLORER}/block/{receipt['hash']}"),
                receipt,
                checks,
            )
        except (OSError, ValueError) as error:
            if time.monotonic() >= deadline:
                raise RuntimeError("Explorer confirmation timed out") from error
            time.sleep(6)


def node_block(generation, receipt):
    deadline = time.monotonic() + 45
    while True:
        chain = network(generation)["network"]
        for block in chain["blocks"]:
            if block["height"] == receipt["height"]:
                if block["hash"] != receipt["hash"] or block["transactions"] < 1:
                    raise RuntimeError("Devnet node disagrees with the mined block")
                return block["hash"]
        if chain["height"] >= receipt["height"] or time.monotonic() >= deadline:
            raise RuntimeError("Mined block unavailable in node status window")
        time.sleep(2)


def save(directory, run):
    for name, body in [
        ("results.json", json.dumps(run, indent=2)),
        ("report.html", render(run)),
    ]:
        path = directory / name
        tmp = path.with_suffix(".tmp")
        with tmp.open("w", encoding="utf-8") as saved:
            saved.write(body)
            saved.flush()
            os.fsync(saved.fileno())
        tmp.replace(path)


def request_for(run, flow, words):
    rows = run["rows"]
    signed = rows.get(flow, {}).get("signed")
    return {
        "words": words,
        "flow": flow,
        "verify": signed,
        "broadcast": flow != "check" and not signed,
        "withdrawal": rows.get("Sapling", {}).get("signed", {}).get("id"),
        "parent": rows.get(PARENTS.get(flow), {}).get("signed"),
        "initial_tip": rows.get("check", {}).get("tip")
        if any(r.get("signed") for r in rows.values())
        else None,
    }


def check_inventories(rows, flow, scans):
    """Reconstruct both wallets independently of the scanner, using signed amounts."""
    sender, recipient = {}, {}
    for ordinary in ("SpendOrchard", "SpendIronwood"):
        payment = rows[ordinary]["signed"]
        sender[payment["id"]] = payment["outputs"][1]

    def matches(scan, notes):
        # One output per wallet per transaction. Sorting preserves duplicates.
        return sorted((txid, amount) for txid, _, amount in scan) == sorted(
            notes.items()
        )

    for name in HYBRID:
        signed = rows[name]["signed"]
        parent = rows[PARENTS[name]]["signed"]["id"]
        if name == flow:
            before, incoming, after, received = scans
            if not matches(before, sender) or not matches(incoming, recipient):
                return False
        if sender.pop(parent) != signed["input"]:
            return False
        payment, change = signed["outputs"]
        sender[signed["id"]] = change
        recipient[signed["id"]] = payment
        if name == flow:
            return matches(after, sender) and matches(received, recipient)
        sender, recipient = recipient, sender
    return False


def drive(directory, run, flow, words):
    request = request_for(run, flow, words)
    row = run["rows"].setdefault(flow, {})
    with (
        tempfile.TemporaryFile(mode="w+") as errors,
        subprocess.Popen(
            [DRIVER],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=errors,
            text=True,
            env={"RAYON_NUM_THREADS": "4", "TOKIO_WORKER_THREADS": "2"},
        ) as driver,
    ):
        try:
            print(json.dumps(request), file=driver.stdin, flush=True)
            for line in driver.stdout:
                event = json.loads(line)
                if "invariant" in event:
                    key = event["invariant"]
                    if key not in expected(flow) or type(event["passed"]) is not bool:
                        raise RuntimeError("Invalid invariant result")
                    row["checks"][key] = event["passed"]
                    continue
                if "inventories" in event:
                    scans = event["inventories"]
                    matched = check_inventories(run["rows"], flow, scans)
                    row["checks"]["inventory"] = matched
                    if not matched:
                        raise RuntimeError(
                            "Recovered notes differ from the signed payment history"
                        )
                    row["balances"] = [sum(note[2] for note in scan) for scan in scans]
                    continue
                if "signed" in event:
                    signed = event["signed"]
                    if (
                        not request["broadcast"]
                        or "signed" in row
                        or signed["flow"] != flow
                        or not re.fullmatch("[a-f0-9]{64}", signed["id"])
                        or any(
                            x.get("signed", {}).get("id") == signed["id"]
                            for x in run["rows"].values()
                        )
                    ):
                        raise RuntimeError("Unexpected or repeated submission")
                    network(run["generation"])
                    row["signed"] = signed
                    row["attempt"] = now()
                    save(directory, run)
                    print("submit", signed["id"], file=driver.stdin, flush=True)
                elif "verified" in event:
                    if event["verified"]["id"] != row["signed"]["id"]:
                        raise RuntimeError("Receipt does not match signed ID")
                    row["verified"] = event["verified"]
                elif "submitted" in event:
                    row["submitted"] = event["submitted"]
                elif flow == "check" and event.get("ready"):
                    row.update(event)
                else:
                    raise RuntimeError("Invalid driver event")
                print(flow, next(iter(event)), flush=True)
                save(directory, run)
            if driver.wait():
                errors.seek(0)
                raise RuntimeError(errors.read()[-600:].strip() or "Driver stopped")
        finally:
            if driver.poll() is None:
                driver.kill()
    if not row.get("ready" if flow == "check" else "verified"):
        raise RuntimeError("Driver did not finish")


def execute(directory, run, words, *, verify_only=False):
    """On resume, recheck every existing signature before starting another flow."""

    rows = run["rows"]
    for flow in ["check", *FLOWS]:
        row = rows.setdefault(flow, {})
        row["checks"] = checks = {}
        if flow == "check":
            row.pop("ready", None)
        row.pop("passed", None)
        row.pop("error", None)
        try:
            checks["network"] = False
            network(run["generation"])
            checks["network"] = True
            if verify_only and flow != "check" and not row.get("signed"):
                raise RuntimeError("No signed transaction to verify")
            # A signed row only invokes the driver's read-only receipt path.
            previous = row.pop("verified", None)
            row.pop("explorer", None)
            drive(directory, run, flow, words)
            if flow != "check":
                if previous and any(
                    previous[key] != row["verified"][key]
                    for key in ("hash", "height", "id")
                ):
                    raise RuntimeError("The transaction moved to another block")
                checks["node"] = False
                if not row.get("node"):
                    row["node"] = node_block(run["generation"], row["verified"])
                    save(directory, run)
                if row["node"] != row["verified"]["hash"]:
                    raise RuntimeError(
                        "Mined hash differs from the recorded node observation"
                    )
                checks["node"] = True
                row["explorer"] = explorer(row["verified"], checks)
                network(run["generation"])
            if not complete(flow, row):
                raise RuntimeError("Missing or failed invariant evidence")
            row["passed"] = now()
            print(flow, "passed", flush=True)
        except (
            RuntimeError,
            OSError,
            ValueError,
            KeyError,
            subprocess.SubprocessError,
        ) as error:
            row["error"] = str(error).replace(words, "[redacted]")
            print(flow, row["error"], file=sys.stderr)
            return False
        finally:
            save(directory, run)
    return all(verdict(rows[flow]) == "passed" for flow in FLOWS)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--generation", required=True)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--broadcast", action="store_true")
    mode.add_argument("--verify-only", action="store_true")
    parser.add_argument("--resume", action="store_true")
    args = parser.parse_args()
    os.umask(0o077)
    if not DRIVER.is_file():
        parser.error("Build the locked release driver first")
    data = network(args.generation)
    directory = args.directory
    if not args.resume and not args.verify_only:
        directory.mkdir(parents=True, exist_ok=False)
    # Serialise the read, permission to send, and receipt writes for this run.
    lock = (directory / ".lock").open("a")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        parser.error("Another process is using this run")
    if args.resume or args.verify_only:
        run = json.loads((directory / "results.json").read_text())
        if run["generation"] != args.generation:
            parser.error("Run belongs to another devnet generation")
    else:
        run = {
            "started": now(),
            "generation": args.generation,
            "height": data["network"]["height"],
            "rows": {},
            "deployed": {
                repo: entries[0]["commit"]
                for repo, entries in data["sources"]["deployed"].items()
                if entries
            },
        }
        save(directory, run)
    words = (
        getpass.getpass("Reserved devnet test phrase: ")
        if sys.stdin.isatty()
        else sys.stdin.readline()
    ).strip()
    if not words:
        parser.error("Provide the reserved test wallet on stdin")
    with lock:
        return 0 if execute(directory, run, words, verify_only=args.verify_only) else 1


if __name__ == "__main__":
    sys.exit(main())
