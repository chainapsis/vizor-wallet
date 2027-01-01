"""Render the run journal as a standalone, script-free devnet report."""

import re
from html import escape
from pathlib import Path

from invariants import FLOWS, FUNDS, HYBRID, PARENTS, complete, expected

RULES = {
    **{
        flow: "Restore both software wallets from their test phrases, verify the mined payment and recover the recipient note and sender change using hybrid decryption."
        for flow in HYBRID
    },
    "SpendOrchard": "Spend the Ironwood note received from the Orchard key switch. Recover the payment in a fresh account and the change in the sender.",
    "SpendIronwood": "Spend the note received from the Ironwood key switch. Recover the payment in a different fresh account and the change in the sender.",
    "Sapling": "Both original Sapling notes pay the expected PQ transparent receiver, less the fee.",
    "Orchard": "Both original Orchard notes move to one restored Ironwood note under the new key.",
    "Ironwood": "Both legacy Ironwood notes move to one restored note under the new key.",
    "Shield": "Spend output zero of the withdrawal once. Restore two Ironwood notes and leave no public output.",
    "Unshield": "Spend one shielded note and leave the other untouched. Pay 100,000 zatoshis to the second PQ transparent receiver and restore the change.",
}
LAB = "https://lab.zecblock.com"
STAGES = ("Signed", "Mined & restored", "Node", "ZecBlock")


def number(value):
    return f"{value:,}"


def badge(status):
    return f'<span class="pill {status}">{status}</span>'


def evidence(row):
    signed = row.get("signed", {})
    verified = row.get("verified", {})
    explorer = row.get("explorer", {})
    checked = bool(verified and signed and verified["id"] == signed["id"])
    node = checked and verified["hash"] == row.get("node")
    seen = node and all(
        explorer.get(key) == verified[key] for key in ("id", "height", "hash")
    )
    return [bool(signed), checked, node, seen]


def verdict(row):
    if row.get("error") or False in row.get("checks", {}).values():
        return "failed"
    flow = row.get("signed", {}).get("flow")
    if (
        flow in FLOWS
        and row.get("passed")
        and all(evidence(row))
        and complete(flow, row)
    ):
        return "passed"
    return "pending" if row else "untested"


def transaction_link(txid):
    if not re.fullmatch("[0-9a-f]{64}", txid):
        raise ValueError("Invalid transaction ID")
    return f'<a href="{LAB}/tx/{txid}">{txid[:9]}…{txid[-7:]} ↗</a>'


def checklist(flow, row):
    checks = row.get("checks", {})
    items = []
    for key, label in expected(flow).items():
        result = checks.get(key)
        state = (
            "passed" if result is True else "failed" if result is False else "untested"
        )
        name = "Not run" if state == "untested" else state
        items.append(
            f'<li><span>{escape(label)}</span><span class="pill {state}">{name}</span></li>'
        )
    n = sum(checks.get(k) is True for k in expected(flow))
    return f'<div class="checks"><h3>Invariants · {n} of {len(items)} passed</h3><ul>{"".join(items)}</ul></div>'


def flow_row(index, flow, row):
    status = verdict(row)
    steps = evidence(row)
    cells = []
    for label, done in zip(STAGES, steps):
        state = "passed" if done else "pending"
        if not done and status == "failed" and steps.index(False) == len(cells):
            state = "failed"
        symbol = {"passed": "✓", "pending": "·", "failed": "×"}[state]
        cells.append(
            f'<td><b class="{state}" aria-label="{label} {state}">{symbol}</b></td>'
        )
    signed, mined = row.get("signed"), row.get("verified")
    amounts = details = ""
    if signed:
        outputs = " + ".join(number(n) for n in signed["outputs"])
        if flow == "Unshield":
            outputs += " + 100,000 public"
        amounts = (
            f"<dl><dt>Input</dt><dd>{number(signed['input'])}</dd>"
            f"<dt>Fee</dt><dd>{number(signed['fee'])}</dd>"
            f"<dt>Outputs</dt><dd>{outputs}</dd></dl>"
        )
        details = f"<p>Transaction {transaction_link(signed['id'])}</p>"
    if row.get("balances"):
        sender, peer, after, received = row["balances"]
        amounts += (
            f"<p>Recovered Ironwood balances in zatoshis</p>"
            f"<dl><dt>Sender</dt><dd>{sender:,} → {after:,}</dd>"
            f"<dt>Recipient</dt><dd>{peer:,} → {received:,}</dd></dl>"
        )
    if flow in PARENTS:
        parent = PARENTS[flow]
        details += f'<p>Spends <a href="#{parent}">{FLOWS[parent]}</a></p>'
    if mined:
        height = int(mined["height"])
        details += (
            f'<p>Block <a href="{LAB}/block/{escape(mined["hash"])}">{number(height)} ↗</a>'
            f" · {number(mined['bytes'])} bytes</p>"
            f"<code>{escape(mined['hash'])}</code>"
        )
    if row.get("explorer"):
        details += f"<p>Explorer checked {escape(row['explorer']['at'][:19].replace('T', ' '))} UTC</p>"
    if row.get("error"):
        details += f'<p class="error">{escape(row["error"])}</p>'
    return (
        f'<tr><th><a href="#{flow}">{index:02}  {FLOWS[flow]}</a></th>'
        + "".join(cells)
        + f"<td>{badge(status)}</td></tr>",
        (
            f'<article id="{flow}"><div><small>FLOW {index:02}</small>'
            f"<h3>{FLOWS[flow]}</h3><p>{RULES[flow]}</p>{amounts}</div>"
            f"<div>{badge(status)}{details}</div>{checklist(flow, row)}</article>"
        ),
    )


def render(run):
    rows = run["rows"]
    observations = [
        rows.get(flow, {}).get("checks", {}).get(key)
        for flow in ("check", *FLOWS)
        for key in expected(flow)
    ]
    results = [verdict(rows.get(flow, {})) for flow in FLOWS]
    count = results.count("passed")
    check = rows.get("check", {})
    matrix, cards = zip(
        *(flow_row(i, f, rows.get(f, {})) for i, f in enumerate(FLOWS, 1))
    )
    builds = "".join(
        f"<li>{escape(repo)} <code>{escape(revision[:12])}</code></li>"
        for repo, revision in sorted(run["deployed"].items())
    )
    state = (
        "failed"
        if "failed" in results or check.get("error")
        else (
            "passed"
            if count == len(FLOWS) and complete("check", check) and check.get("passed")
            else "pending"
        )
    )
    wallet = (
        f"Six notes restored at block {number(check['tip'])}. "
        f"Each pool held {FUNDS:,} zatoshis."
        if complete("check", check) and check.get("passed")
        else escape(check.get("error", "Waiting for the wallet scan."))
    )
    fees = sum(
        row["signed"]["fee"]
        for flow, row in rows.items()
        if flow in FLOWS and verdict(row) == "passed"
    )
    style = Path(__file__).with_name("report.css").read_text(encoding="utf-8")
    return f"""<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>Vizor · NU9 transaction report</title><style>{style}</style></head>
<body><main><header><small>VIZOR &nbsp; / &nbsp; SHARED DEVNET</small>
<span>{escape(run["started"][:19].replace("T", " "))} UTC</span></header>
<section><div><h1>NU9 transaction report</h1>
<p>Testnet fork · {escape(run["generation"])} · Started at {number(run["height"])}</p>
<p>{wallet}</p>
<p class="totals">{observations.count(True)} of {len(observations)} invariant checks passed · {observations.count(False)} failed · {observations.count(None)} not run</p></div><aside><strong>{count} / {len(FLOWS)}</strong>{badge(state)}</aside></section>
<h2>Property checks</h2><div class="scroll"><table><thead><tr><th>Wallet flow</th>
{"".join(f"<th>{label}</th>" for label in STAGES)}<th>Result</th></tr></thead>
<tbody>{"".join(matrix)}</tbody></table></div>
<p>✓ Verified &nbsp; · &nbsp; × Failed &nbsp; · &nbsp; Select a flow to see each invariant and its result.</p>
<h2>Starting wallet</h2><div class="initial">{checklist("check", check)}</div>
<h2>Transaction evidence</h2><p>Verified fees total {number(fees)} zatoshis. All amounts below are in zatoshis.</p>
{"".join(cards)}
<h2>What was checked</h2>
<p>The Rust wallet signed each attempted transfer. A mined check compares the signed bytes
with Ztreamer, checks the transaction in its compact block and verifies the public output
or restores the recipient notes from a fresh database. The node check compares the
same block hash at the mined height with the devnet status feed. ZecBlock must display
the exact confirmed transaction, height and canonical block hash.</p>
<p>This run covers software wallet operations. It does not exercise Flutter screens or a hardware device.
The first hybrid payment uses change from the ordinary Ironwood payment. The wallets then alternate,
spending each newly received hybrid note after a fresh mnemonic restore. The last payment also tests
SQLite restart, out-of-order sync and local rewind using copies of live blocks.
This run does not exercise rejected spends, reorganizations, private PIR recovery, global pool balances
or explorer fee and size decoding. The links can change after a shared devnet reset. The block hashes above identify this run.</p>
<h2>Deployed revisions at start</h2><ul>{builds}</ul>
<footer>Vizor · NU9 &nbsp; / &nbsp; Test funds only</footer></main></body></html>"""
