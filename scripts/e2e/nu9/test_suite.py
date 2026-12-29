import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from report import FLOWS, render, verdict
from suite import check_explorer, execute, network, node_block, request_for

TXID = "a" * 64
HASH = "b" * 64
RECEIPT = {"id": TXID, "height": 4796000, "hash": HASH, "bytes": 48342}
TX = f"Zcash Transaction {TXID} Included in canonical Zcash block #4,796,000. CONFIRMED"
BLOCK = (
    "Zcash Block #4,796,000 CANONICAL This block is part of the canonical Zcash chain. "
    f"Full block hash: {HASH}"
)


def run_data():
    return {
        "started": "2026-12-29T02:02:00+00:00",
        "generation": "dev",
        "height": 4795999,
        "rows": {},
        "deployed": {},
    }


def receipt_row():
    return {
        "signed": {
            "id": TXID,
            "input": 150000000,
            "fee": 56000,
            "outputs": [149944000],
        },
        "verified": RECEIPT,
        "node": HASH,
        "explorer": check_explorer(TX, BLOCK, RECEIPT),
        "passed": "ok",
    }


class DevnetTests(unittest.TestCase):
    def test_explorer_must_agree_on_id_height_and_hash(self):
        self.assertEqual(check_explorer(TX, BLOCK, RECEIPT)["id"], TXID)
        for tx, block in [
            (TX.replace(TXID, HASH), BLOCK),
            (TX.replace("000", "001"), BLOCK),
            (TX, BLOCK.replace(HASH, TXID)),
            (TX, BLOCK.replace("000", "001")),
            (TX.replace("CONFIRMED", "UNCONFIRMED"), BLOCK),
            (TX, BLOCK.replace("CANONICAL", "ORPHANED")),
        ]:
            with (
                self.subTest(tx=tx, block=block),
                self.assertRaises((ValueError, RuntimeError)),
            ):
                check_explorer(tx, block, RECEIPT)

    def test_node_must_have_mined_the_same_block(self):
        block = {"height": 4796000, "hash": HASH, "transactions": 1}
        status = {"network": {"blocks": [block], "height": 4796000}}
        with patch("suite.network", return_value=status):
            self.assertEqual(node_block("dev", RECEIPT), HASH)
            block["hash"] = TXID
            with self.assertRaises(RuntimeError):
                node_block("dev", RECEIPT)

    def test_reset_and_wrong_branch_stop_the_run(self):
        chain = {
            "generation": "dev",
            "network": "Testnet fork",
            "schedule": {"NU9": 4795153},
            "branch": "3d9f4c21",
            "upgrade": "NU9",
            "synced": True,
        }
        with patch("suite.read", return_value=json.dumps({"network": chain})):
            self.assertEqual(network("dev")["network"], chain)
            with self.assertRaises(RuntimeError):
                network("another-generation")
        with (
            patch(
                "suite.read",
                return_value=json.dumps({"network": dict(chain, branch="nu8")}),
            ),
            self.assertRaises(RuntimeError),
        ):
            network("dev")

    def test_uncertain_submission_is_only_verified(self):
        run = run_data()
        run["rows"]["Sapling"] = {"signed": receipt_row()["signed"]}
        request = request_for(run, "Sapling", "fixture")
        self.assertFalse(request["broadcast"])
        self.assertEqual(request["verify"]["id"], TXID)
        self.assertEqual(request_for(run, "Shield", "fixture")["withdrawal"], TXID)

    def test_missing_evidence_never_passes(self):
        self.assertEqual(verdict(receipt_row()), "passed")
        for key in ("node", "explorer", "signed", "verified", "passed"):
            row = receipt_row()
            del row[key]
            self.assertNotEqual(verdict(row), "passed")

    def test_failed_scan_writes_report_without_phrase_or_live_markup(self):
        with (
            tempfile.TemporaryDirectory() as directory,
            patch("suite.network"),
            patch(
                "suite.drive", side_effect=RuntimeError("<script>test-phrase</script>")
            ),
        ):
            run = run_data()
            self.assertFalse(execute(Path(directory), run, "test-phrase"))
            for name in ("report.html", "results.json"):
                self.assertNotIn("test-phrase", (Path(directory) / name).read_text())
            page = render(run)
            self.assertNotIn("<script>", page)
            self.assertIn("0 / 5", page)
            for name in FLOWS.values():
                self.assertIn(name, page)

    def test_verify_only_cannot_start_an_unattempted_flow(self):
        run = run_data()
        run["rows"]["check"] = {"ready": True, "tip": 4795999, "passed": "ok"}
        with (
            tempfile.TemporaryDirectory() as directory,
            patch("suite.network"),
            patch("suite.drive") as driver,
        ):
            self.assertFalse(execute(Path(directory), run, "fixture", verify_only=True))
            driver.assert_not_called()

    def test_recheck_rejects_a_changed_node_observation(self):
        run = run_data()
        run["rows"]["check"] = {"ready": True, "tip": 4795999, "passed": "ok"}
        run["rows"]["Sapling"] = row = receipt_row()
        row["node"] = "f" * 64

        def verify(directory, data, flow, words):
            data["rows"][flow]["verified"] = RECEIPT

        with (
            tempfile.TemporaryDirectory() as directory,
            patch("suite.network"),
            patch("suite.drive", verify),
        ):
            self.assertFalse(execute(Path(directory), run, "fixture", verify_only=True))
            self.assertEqual(verdict(row), "failed")
