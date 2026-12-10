#!/usr/bin/env python3
"""Runs Bonsai (Quantum-Safe) property checks and reports every catalog property.

The catalog is integration_test/bonsai/properties.json. Each property is tested at
one layer:

- chain: consensus and mempool rules, checked here against the node over JSON-RPC,
  using Zakura's pqnet-smoke to build the transactions. No app.
- wallet: Vizor UI flows, run as macOS integration tests through lib-bonsai.sh.
  Each scenario posts one record per property to the driver's /record endpoint.

  bonsai-props.py list
  bonsai-props.py run --profile local [--layer chain] [--only C-V7-01,W-RECV-01]
  bonsai-props.py report OUT_DIR [OUT_DIR ...] [--html report.html] [--chain-only]

`run` writes OUT_DIR/results.jsonl (one record per property), OUT_DIR/chain.log, a
log directory per wallet scenario, and OUT_DIR/report.md. `report` merges several
runs, for example one per profile, into one wallet table per network, with a column
per signer (Software, Keystone old and new, Ledger old and new), and one chain table
with a column per network. Every property is listed, including the ones no run tested.
`--chain-only` leaves out the wallet and device properties.

Chain records carry the node's build (`node.build`), and `BONSAI_NODE_LABEL`, when set,
describes it (`node.label`), so the report shows which build each network ran.

Device runs write the same records with `signer` (ledger or keystone), `profile` set to
the firmware label, `network` (local when absent), an optional `firmware` description,
an optional `role` (old, new or fork), and `expected: fail` when that firmware is known not to
support the property yet.
"""
import argparse
import html
import importlib.util
import json
import os
import subprocess
import sys
import time
from pathlib import Path
from typing import Dict, List, Optional, Tuple

import bonsai_chain_checks as chain_checks  # sibling module; the script's directory is on sys.path

ROOT = Path(__file__).resolve().parents[2]
CATALOG = ROOT / "integration_test" / "bonsai" / "properties.json"
DRIVER = ROOT / "scripts" / "e2e" / "bonsai-devnet-driver.py"
STATUSES = ("pass", "fail", "skip")


# Each run directory keeps the catalog it ran against, so a report credits a result only
# while its property still expects and tests the same thing.
SNAPSHOT = "catalog.json"


def definitions(props: List[dict]) -> Dict[str, dict]:
    """What each property's results attest to: its expectation and test, not its wording."""
    return {p["id"]: {"expect": p["expect"], "test": p["test"]} for p in props}


def load_catalog() -> List[dict]:
    catalog = json.loads(CATALOG.read_text())
    props = catalog["properties"]
    seen = set()
    for prop in props:
        if prop["id"] in seen:
            raise SystemExit(f"duplicate property ID {prop['id']}")
        seen.add(prop["id"])
    return props


def load_driver():
    spec = importlib.util.spec_from_file_location("bonsai_driver", DRIVER)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def now() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


class Results:
    """Appends records to OUT_DIR/results.jsonl."""

    def __init__(self, out: Path, profile: str):
        self.path = out / "results.jsonl"
        self.profile = profile
        # The node the chain checks ran against, set once its identity is checked.
        self.node: Optional[dict] = None

    def add(self, prop: dict, status: str, evidence: dict, log: str, scenario: str = "") -> None:
        assert status in STATUSES
        record = {
            "property": prop["id"],
            "status": status,
            "profile": self.profile,
            "layer": prop["layer"],
            "scenario": scenario,
            "evidence": evidence,
            "log": log,
            "time": now(),
        }
        if self.node:
            record["node"] = self.node
        with open(self.path, "a") as out:
            out.write(json.dumps(record, sort_keys=True) + "\n")
        print(f"[{prop['id']}] {status} {json.dumps(evidence)[:300]}", flush=True)

    def read(self) -> List[dict]:
        if not self.path.exists():
            return []
        return [json.loads(line) for line in self.path.read_text().splitlines() if line]


# --- chain layer ------------------------------------------------------------------


def run_chain(props: List[dict], profile: str, out: Path, results: Results, funder: Path) -> None:
    driver = load_driver()
    chain = driver.Chain(
        profile=driver.PROFILES[profile],
        funder=funder,
        state_dir=Path(os.environ.get("XDG_CACHE_HOME", Path.home() / ".cache"))
        / "vizor-bonsai-e2e",
    )
    log_path = out / "chain.log"
    ctx = chain_checks.ChainContext(chain, funder, log_path)
    identity = chain.check_identity()
    ctx.log(f"identity {json.dumps(identity)}")
    results.node = {"build": identity["nodeBuild"]}
    if os.environ.get("BONSAI_NODE_LABEL"):
        results.node["label"] = os.environ["BONSAI_NODE_LABEL"]
    unknown = [p for p in props if p["test"]["check"] not in chain_checks.CHECKS]
    for prop in unknown:
        results.add(prop, "skip", {"reason": f"check {prop['test']['check']} is not implemented"}, str(log_path))
    known = [p for p in props if p not in unknown]
    for run in chain_checks.run_chain_checks(ctx, known):
        results.add(run.prop, run.status, run.evidence, str(log_path))


# --- wallet layer -----------------------------------------------------------------


def run_wallet(
    props: List[dict], profile: str, out: Path, results: Results, funder: Optional[Path]
) -> List[str]:
    """Runs each scenario the properties need and returns the scenarios that exited nonzero."""
    failed = []
    scenarios: Dict[str, List[dict]] = {}
    for prop in props:
        scenarios.setdefault(prop["test"]["scenario"], []).append(prop)
    for scenario, members in scenarios.items():
        script = ROOT / "scripts" / "e2e" / f"flutter-macos-bonsai-{scenario}.sh"
        log_dir = out / f"wallet-{scenario}"
        log = str(log_dir / "flutter.log")
        if not script.exists():
            for prop in members:
                results.add(prop, "skip", {"reason": f"{script.name} does not exist"}, "", scenario)
            continue
        before = {r["property"] for r in results.read() if r["scenario"] == scenario}
        env = {
            **os.environ,
            "BONSAI_PROFILE": profile,
            "BONSAI_LOG_DIR": str(log_dir),
            "BONSAI_RESULTS": str(results.path),
        }
        if funder:
            env["BONSAI_FUNDER"] = str(funder)
        print(f"== wallet scenario {scenario} on {profile}", flush=True)
        status = subprocess.run([str(script)], env=env, cwd=ROOT).returncode
        if status:
            failed.append(scenario)
        recorded = {
            r["property"] for r in results.read() if r["scenario"] == scenario
        } - before
        for prop in members:
            if prop["id"] in recorded:
                continue
            # A scenario stops at its first failing property, so the rest never ran.
            reason = (
                f"no record: scenario exited {status}, before reaching this property"
                if status
                else "no record although the scenario passed: the test does not check it"
            )
            results.add(prop, "skip" if status else "fail", {"reason": reason}, log, scenario)
    return failed


# --- report -----------------------------------------------------------------------


NETWORKS = ("local", "devnet", "nu8fork", "testnet")
# Networks that cannot run the properties yet, and why. A property no run tested there is
# pending rather than not run.
PENDING_NETWORKS = {"testnet": "NU8 is not active on public Testnet"}
# How each network's tab is labeled.
NETWORK_LABELS = {"local": "Local Regtest", "devnet": "Devnet", "nu8fork": "NU8 fork", "testnet": "Testnet"}
# Where the wallet and device properties are reported when this report is chain-only.
WALLET_REPORT = "https://claude.ai/artifact/NS27Q7B2kju9nt5FN7CKGC"
UNIT_NOTE = ("Rules no case here can check over RPC, such as ones that need submitblock, a raw encoding "
             "or a fixed test vector. The Zakura or Common unit tests listed with each one cover it; untested marks a rule with none yet.")
DEVICES = {"keystone": "Keystone", "ledger": "Ledger"}
# A device record's `role`, in column order, and the label each column shows.
ROLES = {"release": "latest release", "nu8": "NU8"}


def signer_of(record: dict) -> str:
    return record.get("signer", "software")


def record_key(record: dict) -> tuple:
    """(property, signer, firmware, network). Software records name the network as their
    profile and have no firmware. Device records name the firmware as their profile and the
    network separately, local when absent."""
    signer = signer_of(record)
    if signer == "software":
        return (record["property"], signer, "", record["profile"])
    return (record["property"], signer, record["profile"], record.get("network", "local"))


def latest_records(dirs: List[Path], props: List[dict]) -> Tuple[Dict[tuple, dict], List[str]]:
    """Returns one record per `record_key` across runs, and the results it skipped because
    their property changed since they ran, or their run kept no catalog.

    A property that passed in one run and failed in another reports `flaky`, with the
    latest failure as its evidence. Otherwise the latest non-skip record wins. Each kept record
    carries `first_time`, when its key first ran, so later reruns don't reorder firmwares."""
    runs: Dict[tuple, List[dict]] = {}
    current = definitions(props)
    skipped: List[str] = []
    for d in dirs:
        path = d / "results.jsonl"
        if not path.exists():
            continue
        snapshot = d / SNAPSHOT
        ran_against = json.loads(snapshot.read_text()) if snapshot.exists() else {}
        for line in path.read_text().splitlines():
            if line:
                record = json.loads(line)
                if ran_against.get(record["property"]) != current.get(record["property"]):
                    skipped.append(f"{record['property']} in {d}")
                    continue
                runs.setdefault(record_key(record), []).append(record)
    latest: Dict[tuple, dict] = {}
    for key, records in runs.items():
        records.sort(key=lambda r: r["time"])
        ran = [r for r in records if r["status"] != "skip"] or records
        statuses = {r["status"] for r in ran}
        if {"pass", "fail"} <= statuses:
            failed = [r for r in ran if r["status"] == "fail"][-1]
            latest[key] = {**failed, "status": "flaky", "runs": len(ran)}
        else:
            latest[key] = ran[-1]
        latest[key]["first_time"] = records[0]["time"]
    return latest, skipped


def expected_text(prop: dict) -> str:
    expect = prop["expect"]
    if expect["outcome"] == "accepted":
        return "accepted"
    if expect["outcome"] == "rejected":
        return f"rejected: {expect.get('error_contains') or expect.get('error', '')}".rstrip(": ")
    return expect.get("text", expect["outcome"])


def evidence_text(record: dict) -> str:
    ev = dict(record.get("evidence") or {})
    parts = []
    for key in ("txid", "txids", "height", "heights", "error", "reason"):
        if key in ev:
            value = ev.pop(key)
            parts.append(f"{key}={json.dumps(value) if not isinstance(value, str) else value}")
    parts += [f"{k}={json.dumps(v) if not isinstance(v, str) else v}" for k, v in sorted(ev.items())]
    return "; ".join(parts)


class Column:
    """One signer column of a wallet table: the software signer, or one device firmware."""

    def __init__(self, signer: str, firmware: str = "", role: str = "", note: str = ""):
        self.signer, self.firmware, self.role, self.note = signer, firmware, role, note

    @property
    def title(self) -> str:
        if self.signer == "software":
            return "Software"
        return f"{DEVICES[self.signer]} {ROLES.get(self.role, self.firmware)}"

    @property
    def subtitle(self) -> str:
        """The firmware version under the role label."""
        return "" if self.signer == "software" else self.firmware


def wallet_columns(latest: Dict[tuple, dict]) -> List[Column]:
    """Software, then each device's latest release and NU8 build.

    A record's `role` is a `ROLES` key. Without one, a device's first firmware run is its release
    and its second is NU8."""
    columns = [Column("software")]
    for signer in DEVICES:
        seen: Dict[str, dict] = {}
        for (_, s, firmware, _), record in sorted(latest.items(), key=lambda kv: kv[1]["first_time"]):
            if s == signer:
                seen.setdefault(firmware, record)
        firmwares = list(seen)
        roles = {f: seen[f].get("role", "") for f in firmwares}
        if len(firmwares) == 2 and not any(roles.values()):
            roles = dict(zip(firmwares, ROLES))
        order = {role: i for i, role in enumerate(ROLES)}
        firmwares.sort(key=lambda f: order.get(roles[f], len(ROLES)))
        columns += [Column(signer, f, roles[f], seen[f].get("firmware", "")) for f in firmwares]
    return columns


def runs_signer(prop: dict, signer: str) -> bool:
    """Base properties run on every signer; device-only ones name their devices."""
    return "signers" not in prop or signer in prop["signers"]


def wallet_status(prop: dict, column: Column, network: str, latest: Dict[tuple, dict]) -> str:
    if not runs_signer(prop, column.signer):
        return "n/a"
    record = latest.get((prop["id"], column.signer, column.firmware, network))
    if record:
        if record["status"] == "fail" and record.get("expected") == "fail":
            return "expected fail"
        return record["status"]
    if "signers" not in prop and network not in prop["profiles"]:
        return "n/a"
    if prop["test"]["kind"] == "none":
        return "untested"
    return "pending" if network in PENDING_NETWORKS else "not run"


# Unit test results from `report --unit-results`: {"pins": str, "results": {test: {status, detail}}}.
UNIT_RESULTS: dict = {}


def unit_status(prop: dict) -> str:
    """"unit test" when every unit test a property cites passed in `UNIT_RESULTS` (or no
    results were given), "unit fail" when any failed or did not run."""
    results = UNIT_RESULTS.get("results", {})
    if results and any(results.get(t, {}).get("status") != "pass" for t in prop["test"]["unit_tests"]):
        return "unit fail"
    return "unit test"


def unit_only(prop: dict) -> bool:
    """Whether a chain property has no case to run on a node, so only unit tests (or nothing) cover it."""
    return prop["layer"] == "chain" and prop["test"]["kind"] == "none"


def chain_status(prop: dict, network: str, latest: Dict[tuple, dict]) -> str:
    """A property's status on one network. A fail on a shared network, of a property whose
    rule `needs` a build that network does not run yet, awaits a redeploy rather than being a
    bug; the local network runs the build under test, so a fail there stays a fail."""
    record = latest.get((prop["id"], "software", "", network))
    if record:
        if record["status"] == "fail" and prop.get("needs") and network != "local":
            return "awaits redeploy"
        return record["status"]
    if network not in prop["profiles"]:
        return "n/a"
    if prop["test"]["kind"] == "none":
        return unit_status(prop) if prop["test"].get("unit_tests") else "untested"
    return "pending" if network in PENDING_NETWORKS else "not run"


def log_path(path: str) -> str:
    """The log path from its `.bonsai-e2e-logs` run directory on, so the page shows no local paths."""
    marker = ".bonsai-e2e-logs/"
    return path[path.index(marker):] if marker in path else Path(path).name


def network_node(network: str, latest: Dict[tuple, dict]) -> str:
    """The node build the network's latest chain records ran on, with its label when set."""
    records = [
        r for key, r in latest.items()
        if key[3] == network and r["layer"] == "chain" and r.get("node")
    ]
    if not records:
        return ""
    node = max(records, key=lambda r: r["time"])["node"]
    return f"{node['label']} (reports {node['build']})" if node.get("label") else node["build"]


def network_title(network: str) -> str:
    """The network's name, with why it is pending when it is."""
    return f"{network} (pending: {PENDING_NETWORKS[network]})" if network in PENDING_NETWORKS else network


def report_networks(props: List[dict], latest: Dict[tuple, dict]) -> List[str]:
    """Every network the catalog lists or a run used, in `NETWORKS` order."""
    listed = {n for p in props for n in p["profiles"]} | {key[3] for key in latest}
    return [n for n in NETWORKS if n in listed]


def wallet_groups(props: List[dict]) -> List[tuple]:
    """The base set every signer runs, then the checks only devices run."""
    base = [p for p in props if p["layer"] == "wallet"]
    device = [p for p in props if p["layer"] == "hardware"]
    return [("Every signer", base), ("Device only", device)]


def count(statuses: List[str]) -> str:
    counts: Dict[str, int] = {}
    for s in statuses:
        counts[s] = counts.get(s, 0) + 1
    return ", ".join(f"{v} {k}" for k, v in sorted(counts.items()))


def markdown_report(props, latest, dirs, skipped, chain_only=False) -> str:
    lines = ["# Bonsai property report", ""]
    lines.append(f"Generated {now()} from {', '.join(str(d) for d in dirs)}.")
    if skipped:
        lines.append(f"{len(skipped)} older results not shown.")
    columns = wallet_columns(latest)
    chain = [p for p in props if p["layer"] == "chain"]
    evidence = [
        f"- **{p['id']}**: unit tests " + ", ".join(f"`{t}`" for t in p["test"]["unit_tests"])
        for p in chain
        if p["test"].get("unit_tests")
    ]
    for network in report_networks(props, latest):
        lines += ["", f"## Chain rules on {network_title(network)}", ""]
        if network_node(network, latest):
            lines += [f"Node: {network_node(network, latest)}", ""]
        lines += ["| ID | Property | Expected | Status |", "| --- | --- | --- | --- |"]
        for prop in chain:
            if unit_only(prop):
                continue
            lines.append(f"| {prop['id']} | {prop['statement']} | {expected_text(prop)} | {chain_status(prop, network, latest)} |")
            record = latest.get((prop["id"], "software", "", network))
            if record:
                evidence.append(f"- **{prop['id']}** on {network}: {record['status']}. " + evidence_text(record)
                                + (f" (log `{record['log']}`)" if record.get("log") else ""))
        if chain_only:
            continue
        lines += ["", f"## Wallet on {network_title(network)}", ""]
        for column in columns:
            label = column.title + (f" ({column.subtitle})" if column.subtitle else "")
            rows = [wallet_status(p, column, network, latest) for _, group in wallet_groups(props) for p in group]
            lines.append(f"- **{label}**: {count(rows)}")
        lines += ["", "| ID | Property | Expected | " + " | ".join(c.title for c in columns) + " |"]
        lines.append("|" + " --- |" * (3 + len(columns)))
        for title, group in wallet_groups(props):
            lines.append(f"| **{title}** |" + " |" * (2 + len(columns)))
            for prop in group:
                cells = [wallet_status(prop, c, network, latest) for c in columns]
                lines.append(f"| {prop['id']} | {prop['statement']} | {expected_text(prop)} | " + " | ".join(cells) + " |")
                for c in columns:
                    record = latest.get((prop["id"], c.signer, c.firmware, network))
                    if record:
                        evidence.append(f"- **{prop['id']}**, {c.title} on {network}: {wallet_status(prop, c, network, latest)}. "
                                        + evidence_text(record) + (f" (log `{record['log']}`)" if record.get("log") else ""))
    unit = [p for p in chain if unit_only(p)]
    if unit:
        lines += ["", "## Unit-test coverage", "", UNIT_NOTE, "", "| ID | Property | Expected | Status |", "| --- | --- | --- | --- |"]
        lines += [f"| {p['id']} | {p['statement']} | {expected_text(p)} | {chain_status(p, 'local', latest)} |" for p in unit]
    lines += ["", "## Evidence", ""] + evidence
    return "\n".join(lines) + "\n"


COLORS = {
    "pass": "#1a7f37",
    "fail": "#cf222e",
    "expected fail": "#8250df",
    "awaits redeploy": "#8250df",
    "flaky": "#bc4c00",
    "skip": "#9a6700",
    "not run": "#6e7781",
    "pending": "#0969da",
    "unit test": "#1b7c83",
    "unit fail": "#cf222e",
    "untested": "#6e7781",
    "n/a": "#afb8c1",
}


def pill(status: str) -> str:
    return f'<span class="s" style="--c:{COLORS.get(status, "#6e7781")}">{status}</span>'


def html_cell(status: str, record: Optional[dict], note: str = "") -> str:
    detail = html.escape(evidence_text(record)) if record else ""
    log = html.escape(log_path(record.get("log") or "")) if record else ""
    body = (f'<div class="ev">{detail}</div>' if detail else "") + (f'<div class="log">{log}</div>' if log else "")
    note = f"<div class=how>{html.escape(note)}</div>" if note else ""
    return f"<td>{pill(status)}{note}" + (f"<details><summary>evidence</summary>{body}</details>" if body else "") + "</td>"


def html_prop(prop: dict) -> str:
    how = prop["test"].get("check") or prop["test"].get("scenario") or prop["test"].get("reason", "")
    tests = prop["test"].get("unit_tests", [])
    if prop["test"].get("cases"):
        how = f"{how} on cases {', '.join(prop['test']['cases'])}"
    return (
        f"<td class=id>{prop['id']}</td>"
        f"<td><b>{html.escape(prop['statement'])}</b><div class=how>{html.escape(prop['test']['kind'])}: {html.escape(how)}</div>"
        + (f"<div class=how>rule from {html.escape(prop['needs'])}</div>" if prop.get("needs") else "")
        + (f"<div class=how>unit tests: {html.escape('; '.join(unit_text(t) for t in tests))}</div>" if tests else "")
        + f"<div class=src>{html.escape('; '.join(prop.get('sources', [])))}</div></td>"
        f"<td>{html.escape(expected_text(prop))}</td>"
    )


def unit_text(test: str) -> str:
    """A cited unit test with its result from `UNIT_RESULTS`, when results were given."""
    result = UNIT_RESULTS.get("results", {}).get(test)
    if not result:
        return test
    detail = f", {result['detail']}" if result.get("detail") else ""
    return f"{test} ({result['status']}{detail})"


def html_wallet(props, network, columns, latest) -> str:
    heads = "".join(
        f"<th title=\"{html.escape(c.note)}\">{html.escape(c.title)}"
        + (f"<div class=note>{html.escape(c.subtitle)}</div>" if c.subtitle else "") + "</th>"
        for c in columns
    )
    rows = []
    for title, group in wallet_groups(props):
        rows.append(f"<tr class=group><td colspan={3 + len(columns)}>{html.escape(title)}</td></tr>")
        for prop in group:
            cells = "".join(
                html_cell(wallet_status(prop, c, network, latest), latest.get((prop["id"], c.signer, c.firmware, network)))
                for c in columns
            )
            rows.append(f"<tr>{html_prop(prop)}{cells}</tr>")
    return (
        f"<h2>Wallet</h2><div class=scroll><table><tr><th>ID</th><th>Property</th><th>Expected</th>{heads}</tr>"
        f"{''.join(rows)}</table></div>"
    )


def tally(props, column, network, latest) -> Dict[str, int]:
    counts: Dict[str, int] = {}
    for _, group in wallet_groups(props):
        for prop in group:
            s = wallet_status(prop, column, network, latest)
            counts[s] = counts.get(s, 0) + 1
    return counts


def html_cards(props, network, columns, latest, chain_only=False) -> str:
    """One network's summary cards: its chain rules, then each wallet column."""
    if chain_only:
        return f"<div class=cards>{chain_card(props, network, latest)}</div>"
    cards = "".join(
        f"<div class=card><h3>{html.escape(c.title)}</h3>"
        + "".join(f"<div>{pill(k)} {v}</div>" for k, v in sorted(tally(props, c, network, latest).items()))
        + "</div>"
        for c in columns
    )
    return f"<div class=cards>{chain_card(props, network, latest)}{cards}</div>"


def chain_card(props, network, latest) -> str:
    """The summary card counting one network's chain rule statuses."""
    cards = ""
    for title, unit in (("Chain rules", False), ("Unit-test coverage", True)):
        counts: Dict[str, int] = {}
        for p in props:
            if p["layer"] == "chain" and unit_only(p) == unit:
                status = chain_status(p, network, latest)
                counts[status] = counts.get(status, 0) + 1
        if counts:
            cards += (f"<div class=card><h3>{title}</h3>"
                      + "".join(f"<div>{pill(k)} {v}</div>" for k, v in sorted(counts.items())) + "</div>")
    return cards


def html_chain(props, network, latest, unit: bool = False) -> str:
    """One network's chain rules with a single status column: the rules checked on the node, or
    with `unit`, the ones only unit tests cover."""
    def cell(p: dict) -> str:
        status = chain_status(p, network, latest)
        # An n/a row needs something this network doesn't give, such as control of its
        # mining; its `profiles_reason` says what, so the cell explains the n/a.
        note = (p.get("profiles_reason") or "runs only on " + ", ".join(NETWORK_LABELS.get(n, n) for n in p["profiles"])
                if status == "n/a" else
                "added or changed after this network's last run" if status == "not run" else "")
        return html_cell(status, latest.get((p["id"], "software", "", network)), note)

    rows = "".join(
        f"<tr>{html_prop(p)}{cell(p)}</tr>"
        for p in props
        if p["layer"] == "chain" and unit_only(p) == unit
    )
    if not rows:
        return ""
    head = (f"<h2>Unit-test coverage</h2><p>{html.escape(UNIT_NOTE)}</p>" if unit else
            "<h2>Chain rules</h2><p>Consensus and mempool rules, checked against the node. No signer is involved.</p>")
    return head + f"<div class=scroll><table><tr><th>ID</th><th>Property</th><th>Expected</th><th>Status</th></tr>{rows}</table></div>"


def html_tabs(props, networks, columns, latest, chain_only=False) -> str:
    """CSS-only tabs: radio inputs, then the label bar, then one panel per network."""
    inputs = "".join(
        f'<input type=radio name=net id="t-{n}" aria-controls="p-{n}"{" checked" if i == 0 else ""}>'
        for i, n in enumerate(networks)
    )
    labels = "".join(f'<label for="t-{n}">{NETWORK_LABELS.get(n, n)}</label>' for n in networks)
    panels = "".join(
        f'<section class=panel id="p-{n}">'
        + (f"<p>Pending: {html.escape(PENDING_NETWORKS[n])}.</p>" if n in PENDING_NETWORKS else "")
        + (f"<p class=node>Node: {html.escape(network_node(n, latest))}</p>" if network_node(n, latest) else "")
        + html_cards(props, n, columns, latest, chain_only)
        + html_chain(props, n, latest)
        + ("" if chain_only else html_wallet(props, n, columns, latest))
        + html_chain(props, n, latest, unit=True)
        + "</section>"
        for n in networks
    )
    return f"<div class=tabs>{inputs}<div class=bar>{labels}</div>{panels}</div>"


def tab_css(networks) -> str:
    """Shows the checked tab's panel and marks its label, one rule set per network."""
    return "".join(
        f"#t-{n}:checked~#p-{n}{{display:block}}"
        f"#t-{n}:checked~.bar label[for=t-{n}]{{border-color:var(--rule);border-bottom-color:var(--bg);font-weight:600;opacity:1}}"
        f"#t-{n}:focus-visible~.bar label[for=t-{n}]{{outline:2px solid #0969da;outline-offset:-2px}}"
        for n in networks
    )


def html_report(props, latest, dirs, skipped, chain_only=False) -> str:
    """The HTML page. Chain-only, it lists the chain properties and points to the wallet report."""
    columns = wallet_columns(latest)
    networks = report_networks(props, latest)
    tested = sum(1 for p in props if p["test"]["kind"] != "none")
    unit = sum(1 for p in props if p["test"]["kind"] == "none" and p["test"].get("unit_tests"))
    return f"""<title>Bonsai property report</title>
<meta name="claude:viewport-fit-sides" content="cover">
<style>
:root{{color-scheme:light dark;--bg:light-dark(#fff,#0d1117);--ink:light-dark(#1f2328,#e6edf3);--rule:light-dark(#d0d7de,#30363d);--band:light-dark(#f6f8fa,#161b22)}}
:root[data-theme=light]{{color-scheme:light}} :root[data-theme=dark]{{color-scheme:dark}}
*{{box-sizing:border-box;min-width:0}}
body{{background:var(--bg);color:var(--ink);font:14px/1.45 -apple-system,system-ui,sans-serif;margin:0;padding:24px max(5vw,16px)}}
h1{{font-size:32px;line-height:1.1;margin:0 0 8px}} h2{{font-size:22px;margin:32px 0 4px}}
.scroll{{overflow-x:auto}}
table{{border-collapse:collapse;width:100%;min-width:900px}} td,th{{border-bottom:1px solid var(--rule);padding:6px 8px;vertical-align:top;text-align:left}}
tr.group td{{background:var(--band);font-weight:600}}
.s{{display:inline-block;padding:1px 8px;border-radius:10px;color:#fff;background:var(--c);font-size:12px;white-space:nowrap}}
.ev,.log,.how,.src,.note{{font-size:13px;opacity:.75;overflow-wrap:anywhere}} .log{{font-family:ui-monospace,monospace}} th .note{{font-weight:normal}}
.tabs>input{{position:absolute;opacity:0;pointer-events:none}}
.bar{{display:flex;gap:4px;border-bottom:1px solid var(--rule);margin-top:24px}}
.bar label{{padding:8px 16px;border:1px solid transparent;border-radius:8px 8px 0 0;margin-bottom:-1px;cursor:pointer;opacity:.7;background:var(--bg)}}
.bar label:hover{{opacity:1}}
.panel{{display:none}} {tab_css(networks)}
details{{margin-top:4px}} summary{{cursor:pointer;font-size:12px;opacity:.7}}
.id{{font-family:ui-monospace,monospace;white-space:nowrap}} .cards{{display:flex;flex-wrap:wrap;gap:16px;margin:12px 0 16px}}
.card{{border:1px solid var(--rule);border-radius:8px;padding:8px 16px;max-width:320px}} .card h3{{margin:4px 0}}
.node{{font-family:ui-monospace,monospace;font-size:13px;margin:12px 0 0}} a{{color:#0969da}}
</style>
<h1>Bonsai {"chain " if chain_only else ""}property report</h1>
{intro(props, tested, unit, chain_only)}
{html_tabs(props, networks, columns, latest, chain_only)}
"""


def intro(props, tested, unit, chain_only) -> str:
    """The report's two opening paragraphs."""
    if chain_only:
        return (
            f"<p>The catalog has {len(props)} chain properties: consensus and mempool rules, checked against the node. "
            f"{tested} have a test here and {unit} more are covered by Zakura or Common unit tests. "
            f"{unit_summary(props)}"
            "Every one is listed below, including ones no run tested yet.</p>\n"
            f'<p>Wallet and device checks are on the <a href="{WALLET_REPORT}">Vizor status page</a>. '
            "Each tab names the node build it ran. Awaits redeploy marks a rule that network's node doesn't run yet. "
            f"Generated {now()}.</p>"
        )
    return (
        f"<p>The catalog has {len(props)} properties. {tested} have a test here and {unit} more are covered by Zakura or Common unit tests. "
        "Every property is listed below, including ones no run tested yet.</p>\n"
        "<p>An expected fail is a released firmware that doesn't support the property. A fail in an NU8 column is work still to do. "
        f"Generated {now()}.</p>"
    )


def unit_summary(props) -> str:
    """One sentence on the cited unit tests' results, when `report --unit-results` gave them."""
    if not UNIT_RESULTS:
        return ""
    cited = sorted({t for p in props for t in p["test"].get("unit_tests", [])})
    results = UNIT_RESULTS["results"]
    failed = [t for t in cited if results.get(t, {}).get("status") != "pass"]
    if not failed:
        return f"All {len(cited)} unit tests the catalog cites ran at {UNIT_RESULTS['pins']} and pass. "
    return f"Of the {len(cited)} unit tests the catalog cites, run at {UNIT_RESULTS['pins']}, {len(failed)} did not pass: {', '.join(failed)}. "


def write_report(dirs: List[Path], md_path: Path, html_path: Optional[Path], chain_only: bool = False) -> None:
    props = load_catalog()
    latest, skipped = latest_records(dirs, props)
    if chain_only:
        props = [p for p in props if p["layer"] == "chain"]
        latest = {key: r for key, r in latest.items() if r["layer"] == "chain"}
    if skipped:
        print(f"skipped {len(skipped)} results recorded against an older catalog:", flush=True)
        for entry in skipped:
            print(f"  {entry}", flush=True)
    md_path.write_text(markdown_report(props, latest, dirs, skipped, chain_only))
    print(f"wrote {md_path}")
    if html_path:
        html_path.write_text(html_report(props, latest, dirs, skipped, chain_only))
        print(f"wrote {html_path}")


# --- CLI --------------------------------------------------------------------------


def select(props: List[dict], args) -> List[dict]:
    chosen = [p for p in props if args.profile in p["profiles"] and p["test"]["kind"] != "none"]
    if args.layer:
        chosen = [p for p in chosen if p["layer"] == args.layer]
    if args.only:
        wanted = set(args.only.split(","))
        unknown = wanted - {p["id"] for p in props}
        if unknown:
            raise SystemExit(f"unknown property IDs: {sorted(unknown)}")
        chosen = [p for p in chosen if p["id"] in wanted]
    return chosen


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("list")
    run = sub.add_parser("run")
    run.add_argument("--profile", required=True, choices=list(NETWORKS))
    run.add_argument("--layer", choices=["chain", "wallet"])
    run.add_argument("--only", help="comma-separated property IDs")
    run.add_argument("--out", type=Path)
    run.add_argument("--funder", type=Path, default=os.environ.get("BONSAI_FUNDER"))
    report = sub.add_parser("report")
    report.add_argument("dirs", type=Path, nargs="+")
    report.add_argument("--md", type=Path)
    report.add_argument("--html", type=Path)
    report.add_argument("--chain-only", action="store_true", help="leave out wallet and device properties")
    report.add_argument("--unit-results", type=Path, help="JSON of unit test results to show beside each cited test")
    args = parser.parse_args()

    props = load_catalog()
    if args.command == "list":
        for p in props:
            how = p["test"].get("check") or p["test"].get("scenario")
            how = how or ("unit test" if p["test"].get("unit_tests") else "untested")
            print(f"{p['id']:<12} {p['layer']:<6} {','.join(p['profiles']):<20} {how:<28} {p['statement']}")
        return
    if args.command == "report":
        if args.unit_results:
            UNIT_RESULTS.update(json.loads(args.unit_results.read_text()))
        write_report(args.dirs, args.md or args.dirs[0] / "report.md", args.html, args.chain_only)
        return

    chosen = select(props, args)
    if not chosen:
        raise SystemExit("no implemented properties match the selection")
    out = args.out or ROOT / ".bonsai-e2e-logs" / f"props-{time.strftime('%Y%m%dT%H%M%SZ', time.gmtime())}-{args.profile}"
    out.mkdir(parents=True, exist_ok=True)
    snapshot = out / SNAPSHOT
    saved = json.loads(snapshot.read_text()) if snapshot.exists() else None
    # Results already here ran against `saved`, so a new snapshot must not relabel them.
    if (out / "results.jsonl").exists() and saved != definitions(props):
        raise SystemExit(f"{out} holds results from another catalog; choose a new --out")
    snapshot.write_text(json.dumps(definitions(props), indent=1, sort_keys=True) + "\n")
    results = Results(out, args.profile)
    print(f"running {len(chosen)} properties on {args.profile}; output in {out}", flush=True)
    chain_props = [p for p in chosen if p["layer"] == "chain"]
    wallet_props = [p for p in chosen if p["layer"] == "wallet"]
    if chain_props:
        if not args.funder or not Path(args.funder).is_file():
            raise SystemExit("set BONSAI_FUNDER (or --funder) to Zakura's pqnet-smoke")
        if args.profile == "local":
            subprocess.run([str(ROOT / "scripts" / "bonsai-regtest" / "up.sh")], check=True)
        run_chain(chain_props, args.profile, out, results, Path(args.funder))
    failed_scenarios = run_wallet(
        wallet_props, args.profile, out, results, Path(args.funder) if args.funder else None
    ) if wallet_props else []
    write_report([out], out / "report.md", out / "report.html")
    failed = [r for r in results.read() if r["status"] == "fail"]
    # A scenario can fail before it records any property, for example in setup.
    if failed_scenarios:
        print(f"wallet scenarios exited nonzero: {', '.join(failed_scenarios)}", flush=True)
    sys.exit(1 if failed or failed_scenarios else 0)


if __name__ == "__main__":
    main()
