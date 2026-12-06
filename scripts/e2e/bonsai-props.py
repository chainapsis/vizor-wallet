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
  bonsai-props.py report OUT_DIR [OUT_DIR ...] [--html report.html]

`run` writes OUT_DIR/results.jsonl (one record per property), OUT_DIR/chain.log, a
log directory per wallet scenario, and OUT_DIR/report.md. `report` merges several
runs, for example one per profile, into one table per signer that lists every
property, including the ones no run tested.

Hardware properties (layer hardware, with `signers`) come from device runs that write
the same records with `signer` (ledger or keystone), `profile` set to the firmware
label, an optional `firmware` description, and `expected: fail` when that firmware is
known not to support the property yet.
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
from typing import Dict, List, Optional

import bonsai_chain_checks as chain_checks  # sibling module; the script's directory is on sys.path

ROOT = Path(__file__).resolve().parents[2]
CATALOG = ROOT / "integration_test" / "bonsai" / "properties.json"
DRIVER = ROOT / "scripts" / "e2e" / "bonsai-devnet-driver.py"
STATUSES = ("pass", "fail", "skip")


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
    ctx.log(f"identity {json.dumps(chain.check_identity())}")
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


SIGNERS = {"software": "Software", "ledger": "Ledger", "keystone": "Keystone"}


def signer_of(record: dict) -> str:
    return record.get("signer", "software")


def latest_records(dirs: List[Path]) -> Dict[tuple, dict]:
    """Returns one record per (property, signer, column) across runs.

    The column is the profile for software runs and the firmware for hardware runs. A
    property that passed in one run and failed in another reports `flaky`, with the latest
    failure as its evidence. Otherwise the latest non-skip record wins."""
    runs: Dict[tuple, List[dict]] = {}
    for d in dirs:
        path = d / "results.jsonl"
        if not path.exists():
            continue
        for line in path.read_text().splitlines():
            if line:
                record = json.loads(line)
                key = (record["property"], signer_of(record), record["profile"])
                runs.setdefault(key, []).append(record)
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
    return latest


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


def signer_props(props: List[dict], signer: str) -> List[dict]:
    """Software lists every property without `signers`; a device lists the ones naming it."""
    if signer == "software":
        return [p for p in props if "signers" not in p]
    return [p for p in props if signer in p.get("signers", [])]


def signer_columns(signer: str, latest: Dict[tuple, dict]) -> List[str]:
    """Profiles for software, firmware labels in the order they were first run for a device."""
    seen = sorted(
        (r["time"], column) for (_, s, column), r in latest.items() if s == signer
    )
    columns = list(dict.fromkeys(column for _, column in seen))
    if signer == "software":
        return sorted(columns) or ["local", "devnet"]
    return columns


def cell_status(prop: dict, signer: str, column: str, latest: Dict[tuple, dict]) -> str:
    record = latest.get((prop["id"], signer, column))
    if record:
        if record["status"] == "fail" and record.get("expected") == "fail":
            return "expected fail"
        return record["status"]
    if signer == "software" and column not in prop["profiles"]:
        return "n/a"
    if prop["test"]["kind"] == "none":
        return "untested"
    return "not run"


def summarize(props, signer, columns, latest) -> Dict[str, Dict[str, int]]:
    summary: Dict[str, Dict[str, int]] = {}
    for column in columns:
        counts: Dict[str, int] = {}
        for prop in signer_props(props, signer):
            s = cell_status(prop, signer, column, latest)
            counts[s] = counts.get(s, 0) + 1
        summary[column] = counts
    return summary


def column_notes(signer: str, columns: List[str], latest: Dict[tuple, dict]) -> Dict[str, str]:
    """The firmware description a device run recorded, for the column header."""
    notes: Dict[str, str] = {}
    for (_, s, column), record in latest.items():
        if s == signer and record.get("firmware"):
            notes.setdefault(column, record["firmware"])
    return notes


def markdown_report(props, latest, dirs) -> str:
    lines = ["# Bonsai property report", ""]
    lines.append(f"Generated {now()} from {', '.join(str(d) for d in dirs)}.")
    for signer, title in SIGNERS.items():
        columns = signer_columns(signer, latest)
        if signer != "software" and not columns:
            continue
        notes = column_notes(signer, columns, latest)
        lines += ["", f"## {title}", ""]
        for column, counts in summarize(props, signer, columns, latest).items():
            label = f"{column} ({notes[column]})" if column in notes else column
            lines.append(f"- **{label}**: " + ", ".join(f"{v} {k}" for k, v in sorted(counts.items())))
        lines.append("")
        head = "| ID | Layer | Property | Expected | " + " | ".join(columns) + " |"
        lines += [head, "|" + " --- |" * (4 + len(columns))]
        for prop in signer_props(props, signer):
            cells = [cell_status(prop, signer, c, latest) for c in columns]
            lines.append(
                f"| {prop['id']} | {prop['layer']} | {prop['statement']} | {expected_text(prop)} | "
                + " | ".join(cells)
                + " |"
            )
        lines += ["", f"### {title} evidence", ""]
        for prop in signer_props(props, signer):
            for column in columns:
                record = latest.get((prop["id"], signer, column))
                if record:
                    lines.append(
                        f"- **{prop['id']}** on {column}: {cell_status(prop, signer, column, latest)}. "
                        + evidence_text(record)
                        + (f" (log `{record['log']}`)" if record.get("log") else "")
                    )
    return "\n".join(lines) + "\n"


COLORS = {
    "pass": "#1a7f37",
    "fail": "#cf222e",
    "expected fail": "#8250df",
    "flaky": "#bc4c00",
    "skip": "#9a6700",
    "not run": "#6e7781",
    "untested": "#6e7781",
    "n/a": "#afb8c1",
}


def pill(status: str) -> str:
    return f'<span class="s" style="--c:{COLORS.get(status, "#6e7781")}">{status}</span>'


def html_section(props, signer, title, latest) -> str:
    columns = signer_columns(signer, latest)
    notes = column_notes(signer, columns, latest)
    rows = []
    for prop in signer_props(props, signer):
        cells = []
        for column in columns:
            status = cell_status(prop, signer, column, latest)
            record = latest.get((prop["id"], signer, column))
            detail = html.escape(evidence_text(record)) if record else ""
            log = html.escape(record.get("log") or "") if record else ""
            body = (f'<div class="ev">{detail}</div>' if detail else "") + (
                f'<div class="log">{log}</div>' if log else ""
            )
            cells.append(
                f"<td>{pill(status)}"
                + (f"<details><summary>evidence</summary>{body}</details>" if body else "")
                + "</td>"
            )
        how = prop["test"].get("check") or prop["test"].get("scenario") or prop["test"].get("reason", "")
        rows.append(
            f"<tr><td class=id>{prop['id']}</td><td>{prop['layer']}</td>"
            f"<td><b>{html.escape(prop['statement'])}</b><div class=how>{html.escape(prop['test']['kind'])}: {html.escape(how)}</div>"
            f"<div class=src>{html.escape('; '.join(prop.get('sources', [])))}</div></td>"
            f"<td>{html.escape(expected_text(prop))}</td>{''.join(cells)}</tr>"
        )
    cards = "".join(
        f"<div class=card><h3>{html.escape(column)}</h3>"
        + (f"<div class=note>{html.escape(notes[column])}</div>" if column in notes else "")
        + "".join(f"<div>{pill(k)} {v}</div>" for k, v in sorted(c.items()))
        + "</div>"
        for column, c in summarize(props, signer, columns, latest).items()
    )
    heads = "".join(
        f"<th>{html.escape(c)}" + (f"<div class=note>{html.escape(notes[c])}</div>" if c in notes else "") + "</th>"
        for c in columns
    )
    return (
        f"<section><h2>{title}</h2><div class=cards>{cards}</div>"
        f"<div class=scroll><table><tr><th>ID</th><th>Layer</th><th>Property</th><th>Expected</th>{heads}</tr>"
        f"{''.join(rows)}</table></div></section>"
    )


def html_report(props, latest, dirs) -> str:
    sections = []
    headline = []
    for signer, title in SIGNERS.items():
        columns = signer_columns(signer, latest)
        if signer != "software" and not columns:
            continue
        sections.append(html_section(props, signer, title, latest))
        for column, c in summarize(props, signer, columns, latest).items():
            expected = f", {c['expected fail']} expected fail" if c.get("expected fail") else ""
            headline.append(f"{title} {column}: {c.get('pass', 0)} pass, {c.get('fail', 0)} fail{expected}")
    tested = sum(1 for p in props if p["test"]["kind"] != "none")
    return f"""<title>Bonsai property report</title>
<meta name="claude:viewport-fit-sides" content="cover">
<style>
:root{{color-scheme:light dark;--bg:light-dark(#fff,#0d1117);--ink:light-dark(#1f2328,#e6edf3);--rule:light-dark(#d0d7de,#30363d)}}
:root[data-theme=light]{{color-scheme:light}} :root[data-theme=dark]{{color-scheme:dark}}
*{{box-sizing:border-box;min-width:0}}
body{{background:var(--bg);color:var(--ink);font:14px/1.45 -apple-system,system-ui,sans-serif;margin:0;padding:24px max(5vw,16px)}}
h1{{font-size:32px;line-height:1.1;margin:0 0 8px}} h2{{font-size:22px;margin:32px 0 4px}}
.scroll{{overflow-x:auto}}
table{{border-collapse:collapse;width:100%;min-width:760px}} td,th{{border-bottom:1px solid var(--rule);padding:6px 8px;vertical-align:top;text-align:left}}
.s{{display:inline-block;padding:1px 8px;border-radius:10px;color:#fff;background:var(--c);font-size:12px;white-space:nowrap}}
.ev,.log,.how,.src,.note{{font-size:13px;opacity:.75;overflow-wrap:anywhere}} .log{{font-family:ui-monospace,monospace}} th .note{{font-weight:normal}}
details{{margin-top:4px}} summary{{cursor:pointer;font-size:12px;opacity:.7}}
.id{{font-family:ui-monospace,monospace;white-space:nowrap}} .cards{{display:flex;flex-wrap:wrap;gap:16px;margin:12px 0 16px}}
.card{{border:1px solid var(--rule);border-radius:8px;padding:8px 16px;max-width:320px}} .card h3{{margin:4px 0}}
</style>
<h1>Bonsai property report</h1>
<p>{html.escape('; '.join(headline))}. The catalog has {len(props)} properties, {tested} with a test. Every property is listed, including ones no run tested yet. An expected fail is a device or firmware that is known not to support the property yet. Generated {now()}.</p>
{''.join(sections)}
"""


def write_report(dirs: List[Path], md_path: Path, html_path: Optional[Path]) -> None:
    props = load_catalog()
    latest = latest_records(dirs)
    md_path.write_text(markdown_report(props, latest, dirs))
    print(f"wrote {md_path}")
    if html_path:
        html_path.write_text(html_report(props, latest, dirs))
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
    run.add_argument("--profile", required=True, choices=["local", "devnet", "testnet"])
    run.add_argument("--layer", choices=["chain", "wallet"])
    run.add_argument("--only", help="comma-separated property IDs")
    run.add_argument("--out", type=Path)
    run.add_argument("--funder", type=Path, default=os.environ.get("BONSAI_FUNDER"))
    report = sub.add_parser("report")
    report.add_argument("dirs", type=Path, nargs="+")
    report.add_argument("--md", type=Path)
    report.add_argument("--html", type=Path)
    args = parser.parse_args()

    props = load_catalog()
    if args.command == "list":
        for p in props:
            how = p["test"].get("check") or p["test"].get("scenario") or "untested"
            print(f"{p['id']:<12} {p['layer']:<6} {','.join(p['profiles']):<20} {how:<28} {p['statement']}")
        return
    if args.command == "report":
        write_report(args.dirs, args.md or args.dirs[0] / "report.md", args.html)
        return

    chosen = select(props, args)
    if not chosen:
        raise SystemExit("no implemented properties match the selection")
    out = args.out or ROOT / ".bonsai-e2e-logs" / f"props-{time.strftime('%Y%m%dT%H%M%SZ', time.gmtime())}-{args.profile}"
    out.mkdir(parents=True, exist_ok=True)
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
