"""Cross-check wallet results before a clip can receive a pass badge."""

import base64
import re
from urllib.parse import parse_qs, urlsplit

NAMES = [
    "zero-zec-onboarding-req-pqek",
    "benefactor-relay-sponsored-registration",
    "short-address-pki-pir-first-contact-payment",
    "bilateral-channel-recurring-payments",
    "self-registration-diversified-address",
    "bearer-gift-link-pq-onboarding",
    "seed-restore-overflow-and-multi-span-recovery",
    "chain-reorg-503-recovery-and-parity",
    "adversarial-stale-map-and-tampered-pir-rejection",
    "multi-output-mixed-pq-and-fee-breakdown",
]


def stem(case):
    return f"{case:02d}-{NAMES[case - 1]}"


STAGES = {
    1: "request paste pay incoming",
    2: "newKey sponsor batch available unlock",
    3: "short lookingUp verified lookup pay paidShort",
    4: "channel first secondReview second thirdReview third synced",
    5: "diversify registerReview register unlock lookup payFresh receivedFresh",
    6: "giftDraft gift open sweep claimed batch unlock",
    7: "backup wipe offline burst restoring restore history",
    8: "fork separate rejoin retry",
    9: "stale wrongKey badHint downgrade",
    10: "quote sendMixed receivedMixed",
}
QR_STAGES = ("request", "short", "unlock")
OWNERS = {
    1: "bob alice alice bob",
    2: "bob " * 5,
    3: "bob alice alice alice alice bob",
    4: "alice " * 6 + "bob",
    5: "alice alice alice alice bob bob alice",
    6: "alice alice " + "newWallet " * 5,
    7: "morgan newWallet newWallet newWallet newWallet morgan morgan",
    8: "sam " * 4,
    9: "sam " * 4,
    10: "alice alice robin",
}

# The wallet header contains the Vizor wordmark at native scale. Until
# Flutter loads its SVG, this rectangle shows only the wallet background.
LOGO_FILTER = "crop=116:42:210:106,blackframe=amount=93:threshold=150"


def require(ok, message):
    if not ok:
        raise ValueError(message)


def check_qr(payload, event):
    """Check the wire format independently of the QR renderer and wallet hash."""
    if event["stage"] == "request":
        uri = urlsplit(payload.decode("ascii"))
        keys = parse_qs(uri.query, keep_blank_values=True, strict_parsing=True).get("req-pqek", [])
        require(
            uri.scheme == "zcash"
            and uri.path.startswith("uregtest1")
            and not uri.netloc
            and not uri.fragment
            and len(keys) == 1
            and re.fullmatch(r"[a-zA-Z0-9_-]{1579}", keys[0]),
            "invalid full-key request",
        )
        key = base64.b64decode(keys[0] + "=", altchars=b"-_", validate=True)
        require(
            len(key) == event["keyBytes"] == 1184
            and base64.urlsafe_b64encode(key).rstrip(b"=") == keys[0].encode("ascii"),
            "invalid ML-KEM public key encoding",
        )
    else:
        # A stock text scanner and the clipboard must yield the same address.
        require(re.fullmatch(rb"[A-Za-z0-9_-]{106}", payload), "invalid short address text")
        raw = base64.b64decode(payload + b"==", altchars=b"-_", validate=True)
        # d(11) || pk_d(32) || KeyDigest(32) || rank_index(4, little endian).
        require(
            len(raw) == event["bytes"] == 79
            and base64.urlsafe_b64encode(raw).rstrip(b"=") == payload
            and int.from_bytes(raw[75:], "little") == event["rank"],
            "invalid short receiver length or rank",
        )


REGISTRATION_STAGES = {"batch", "available", "unlock", "short", "register"}
PAYMENT_STAGES = {
    "pay",
    "first",
    "second",
    "third",
    "payFresh",
    "gift",
    "sweep",
    "offline",
    "burst",
    "sendMixed",
}


def check_bundle(row, name):
    """A missing field must fail the run, even if the UI can omit the label."""
    stage = row["stage"]
    if "txid" in row:
        require(256 <= row.get("height", 0) <= row["tip"], f"{name} inclusion height")
    if stage not in PAYMENT_STAGES | REGISTRATION_STAGES:
        return
    require(row.get("variant") == 2, f"{name} bundle variant")
    require("txid" in row, f"{name} inclusion")
    if stage in REGISTRATION_STAGES:
        require(
            row["keyActionBytes"] == 1188
            and row["keys"] + row["padding"] == 2
            and row["fee"] == 12000,
            f"{name} registration shape",
        )
        return
    outputs = {"sendMixed": 3, "burst": 11}.get(stage, 2)
    require(
        row["bytes"] == 1120
        and row["outputs"] == outputs
        and row["extra"] == outputs * ((row["bytes"] + 271) // 272)
        and row["logical"] == outputs + row["extra"]
        and row["fee"] == row["logical"] * row["marginal"]
        and row["marginal"] == 1000,
        f"{name} delivery fee",
    )


def verify(rows):
    """The verifier is independent of the UI labels and of any requested send amount."""
    groups = {}
    require(
        len(rows) == sum(len(sequence.split()) for sequence in STAGES.values()),
        "wrong number of frames",
    )
    require(
        [r["case"] for r in rows] == [n for n, seq in STAGES.items() for _ in seq.split()],
        "case order",
    )
    for number, sequence in STAGES.items():
        events = [r for r in rows if r["case"] == number]
        require([r["stage"] for r in events] == sequence.split(), f"case {number} incomplete")
        require([r["owner"] for r in events] == OWNERS[number].split(), f"case {number} ownership")
        groups[number] = events
        for index, row in enumerate(events):
            name = f"{number} / {row['stage']}"
            require(row.get("pointerParked") is True, f"{name} pointer over wallet")
            require(
                row["step"] == index and row["last"] == (index == len(events) - 1), f"{name} order"
            )
            require(
                row["tip"] >= 256 and (not index or row["tip"] >= events[index - 1]["tip"]),
                f"{name} tip",
            )
            require(
                row["time"] == 0 if not index else row["time"] > events[index - 1]["time"],
                f"{name} time",
            )
            if row["last"]:
                require(re.fullmatch("[a-f0-9]{64}", row["tipHash"]), f"{name} node agreement")
            if "txid" in row:
                require(re.fullmatch("[a-f0-9]{64}", row["txid"]), f"{name} transaction")
            if "confirmations" in row:
                require(
                    row["confirmations"] == row["tip"] - row["height"] + 1,
                    f"{name} confirmation count",
                )
            if row["stage"] in QR_STAGES:
                require(re.fullmatch("[a-f0-9]{64}", row["qrSha256"]), f"{name} missing QR hash")
                require(row.get("clipboardVerified") is True, f"{name} unverified QR clipboard")
                if number in (1, 2):
                    require(row.get("shareVerified") is True, f"{name} unverified share")
            if row["stage"] in (*QR_STAGES, "gift"):
                require(row.get("copied") is True, f"{name} missing clipboard confirmation")
            if row["stage"] in ("pay", "payFresh", "first", "second", "third", "gift"):
                require(
                    events[index - 1]["amount"] == row["amount"]
                    and events[index - 1]["fee"] == row["fee"],
                    f"{name} review mismatch",
                )
            check_bundle(row, name)

    def paid(outgoing, incoming, prior=0):
        require(
            outgoing["variant"] == 2
            and outgoing["txid"] == incoming["txid"]
            and outgoing["height"] == incoming["height"]
            and incoming["balance"] == prior + outgoing["amount"]
            and incoming["amount"] == outgoing["amount"] > 0
            and incoming["discoveryRequests"] >= 1,
            "unconfirmed payment",
        )

    request, paste, send, credit = groups[1]
    require(
        request["balance"] == request["registered"] == 0
        and request["keyBytes"] == 1184
        and request["qrSha256"] == paste["qrSha256"],
        "full request mismatch",
    )
    require(
        paste["registryHttp"] == 0
        and paste["balance"] == send["amount"] + send["fee"] + send["change"],
        "unexpected registry traffic or debit",
    )
    paid(send, credit)
    fresh, _, inclusion, available, unlocked = groups[2]
    require(
        fresh["balance"] == credit["balance"]
        and fresh["registered"] == 0
        and inclusion["registryRequests"] == 0
        and inclusion["txid"] == available["txid"] == unlocked["txid"]
        and available["confirmations"] == 3
        and available["depth"] == 2
        and available["selfCheck"] == available["registryRequests"] == 1,
        "publication depth",
    )
    for n in (2, 6):
        steps = {event["stage"]: event for event in groups[n]}
        batch, qr = steps["batch"], steps["unlock"]
        sponsoring = steps["sponsor"] if n == 2 else batch
        require(sponsoring["bits"] == 20 and sponsoring["relaySubmissions"] == 2, "relay intake")
        require(
            batch["keys"] == 2
            and batch["confirmations"] == 2
            and "qrSha256" not in batch
            and batch["txid"] == qr["txid"]
            and batch["rank"] == qr["rank"],
            "relay batch",
        )
    for n in (2, 5, 6):
        qr = next(e for e in groups[n] if e["stage"] == "unlock")
        require(
            qr["confirmations"] == 10 and qr["bytes"] == 79 and qr["selfCheck"] == 1,
            "short receiver threshold",
        )
    for n in (3, 5):
        qr = groups[n][0] if n == 3 else groups[n][-4]
        review, paid_out, paid_in = groups[n][-3:]
        lookup = groups[n][2] if n == 3 else review
        require(
            qr["qrSha256"] == review["qrSha256"]
            and lookup["rank"] == review["rank"] == qr["rank"]
            and lookup["bytes"] == review["bytes"] == 79,
            "short receiver transfer",
        )
        require(
            lookup["queries"] == lookup["registryRequests"] == 1
            and lookup["amount"] == paid_out["amount"],
            "first-contact lookup",
        )
        paid(paid_out, paid_in, credit["balance"] if n == 3 else 0)
    require(groups[3][0]["qrSha256"] == unlocked["qrSha256"], "different registered recipient")
    require(sum(s.get("registryRequests", 0) for s in groups[3]) == 1, "extra directory lookup")
    reviews, payments, synced = groups[4][:-1:2], groups[4][1:-1:2], groups[4][-1]
    require(
        [p["counter"] for p in payments] == [0, 1, 2],
        "channel counter",
    )
    require(
        len({p["tag"] for p in payments}) == len({p["txid"] for p in payments}) == 3
        and all(p["registryHttp"] == 0 for p in reviews + payments),
        "tag reuse or extra registry request",
    )
    require(
        synced["discoveryRequests"] >= 3
        and synced["balance"] == groups[3][-1]["balance"] + sum(p["amount"] for p in payments),
        "channel balance",
    )
    fresh, review, publish, qr, _, other, _ = groups[5]
    require(
        fresh["index"] == 1
        and review["fee"] == publish["fee"]
        and publish["keys"] == publish["padding"] == 1
        and publish["txid"] == qr["txid"],
        "self registration",
    )
    require(
        other["change"] + other["amount"] + other["fee"] == credit["balance"],
        "first credit not spent",
    )
    draft, gift, opened, swept, received, sponsored, _ = groups[6]
    require(
        draft["amount"] == gift["amount"] == opened["amount"] == swept["amount"] + swept["fee"]
        and opened["fee"] == swept["fee"] == received["fee"]
        and received["card"] == gift["amount"]
        and swept["change"] == opened["balance"] == 0,
        "gift accounting",
    )
    paid(swept, received)
    require(
        gift["txid"] == received["funding"]
        and received["confirmations"] >= 10
        and received["tip"] < sponsored["height"]
        and len({gift["txid"], swept["txid"], sponsored["txid"]}) == 3,
        "gift registration isolation",
    )
    backup, wipe, first, burst, _, restored, history = groups[7]
    require(
        wipe["erased"]
        and backup["balance"] == 0
        and first["height"] < first["boundary"] == burst["height"] == 3712,
        "span transition",
    )
    require(
        burst["count"] == 10 and burst["rowEntries"] == 7 and burst["overflowEntries"] == 3,
        "row overflow",
    )
    require(
        restored["spans"] == restored["discoveryRequests"] == 2
        and restored["overflowRequests"] == 1,
        "discovery traffic",
    )
    require(
        history["notes"] == history["expectedNotes"] == burst["count"] + 1
        and history["transactions"] == 2
        and history["balance"] == first["amount"] + burst["amount"],
        "restore history",
    )
    original, orphan, syncing, retry = groups[8]
    require(
        syncing["registry"] == syncing["discovery"] == 503
        and "action" not in syncing
        and syncing["balance"] == original["balance"] == orphan["balance"] == 0
        and retry["pending"] == syncing["pending"] == orphan["pending"] == 180000,
        "reorg gate",
    )
    require(
        retry["parity"]
        and retry["orphan"] == orphan["txid"] != retry["txid"] == syncing["txid"]
        and retry["height"] == syncing["height"] < retry["tip"]
        and retry["balance"] == 260000
        and orphan["registration"] != syncing["registration"],
        "winning branch",
    )
    stale, wrong, hint, _ = groups[9]
    require(
        all(e["rejected"] and e["tip"] == stale["tip"] for e in groups[9])
        and wrong["registryRequests"] == 1
        and wrong.get("detailsChecked") is True
        and {wrong["rank"], unlocked["rank"]} == {0, 1}
        and hint["discoveryRequests"] == restored["spans"] + 1
        and hint["overflowRequests"] == 1
        and hint["balance"] == retry["balance"]
        and hint["txid"] == retry["txid"]
        and hint["height"] == retry["height"],
        "guard checks",
    )
    quote, mixed, received = groups[10]
    require(
        quote["feeOpened"]
        and quote["fee"] == mixed["fee"] == 18000
        and mixed["outputs"] == quote["outputs"] == 3
        and quote["pq"] == mixed["pq"]
        and quote["legacy"] == mixed["legacy"]
        and quote["extra"] == 15
        and quote["marginal"] == mixed["marginal"]
        and quote["logical"] * quote["marginal"] == quote["fee"]
        and quote["logical"] == 18,
        "mixed fee",
    )
    require(
        mixed["pq"] == received["amount"] == received["balance"]
        and 0 < mixed["legacy"]
        and not {"fee", "legacy", "pq", "change", "marginal", "outputs", "logical"}
        & received.keys()
        and mixed["amount"] == mixed["pq"] + mixed["legacy"]
        and mixed["change"] > 0
        and mixed["txid"] == received["txid"]
        and mixed["height"] == received["height"],
        "mixed outputs",
    )
    return groups
