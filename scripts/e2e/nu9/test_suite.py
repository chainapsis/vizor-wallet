import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from invariants import FLOWS, expected
from report import render, verdict
from suite import (
    check_explorer,
    check_inventories,
    execute,
    network,
    node_block,
    page_text,
    request_for,
)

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


def receipt_row(flow="Sapling"):
    return {
        "checks": {key: True for key in expected(flow)},
        "signed": {
            "flow": flow,
            "id": TXID,
            "input": 75000000,
            "fee": 56000,
            "outputs": [74944000],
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

    def test_explorer_reads_the_confirmation_badge_not_the_navigation(self):
        page = "Confirmed transactions " + TX.removesuffix("CONFIRMED")
        with patch("suite.read", return_value=page):
            with self.assertRaises(ValueError):
                check_explorer(page_text("tx"), BLOCK, RECEIPT)
        badge = '<span class="badge-text">Confirmed</span>'
        with patch("suite.read", return_value=page + badge):
            self.assertEqual(check_explorer(page_text("tx"), BLOCK, RECEIPT)["id"], TXID)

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

    def test_short_sync_gap_is_waited_out_but_not_a_reset_or_a_long_gap(self):
        chain = {
            "generation": "dev",
            "network": "Testnet fork",
            "schedule": {"NU9": 4795153},
            "branch": "3d9f4c21",
            "upgrade": "NU9",
            "synced": True,
        }
        good = json.dumps({"network": chain})
        behind = json.dumps({"network": dict(chain, synced=False)})
        reset = json.dumps({"network": dict(chain, generation="new", synced=False)})
        with patch("suite.time.sleep") as sleep:
            with patch("suite.read", side_effect=[TimeoutError(), behind, good]):
                self.assertEqual(network("dev")["network"], chain)
            self.assertEqual(sleep.call_count, 2)
            with (
                patch("suite.read", side_effect=[behind, reset]),
                self.assertRaisesRegex(RuntimeError, "changed"),
            ):
                network("dev")
            with (
                patch("suite.read", return_value=behind),
                patch("suite.time.monotonic", side_effect=[0, 30, 61]),
                self.assertRaisesRegex(RuntimeError, "out of sync"),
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
            self.assertIn("0 / 15", page)
            for name in FLOWS.values():
                self.assertIn(name, page)

    def test_verify_only_cannot_start_an_unattempted_flow(self):
        run = run_data()
        run["rows"]["check"] = {"ready": True, "tip": 4795999, "passed": "ok"}

        def scan(directory, data, flow, words):
            self.assertEqual(flow, "check")
            data["rows"]["check"]["checks"].update(
                {key: True for key in expected("check")}
            )

        with (
            tempfile.TemporaryDirectory() as directory,
            patch("suite.network"),
            patch("suite.drive", side_effect=scan) as driver,
        ):
            self.assertFalse(execute(Path(directory), run, "fixture", verify_only=True))
            self.assertEqual(driver.call_count, 1)
            self.assertEqual(driver.call_args.args[2], "check")

    def test_recheck_rejects_a_changed_node_observation(self):
        run = run_data()
        run["rows"]["check"] = {"ready": True, "tip": 4795999, "passed": "ok"}
        run["rows"]["Sapling"] = row = receipt_row()
        row["node"] = "f" * 64

        def verify(directory, data, flow, words):
            if flow != "check":
                data["rows"][flow]["verified"] = RECEIPT
            data["rows"][flow]["checks"].update({key: True for key in expected(flow)})

        with (
            tempfile.TemporaryDirectory() as directory,
            patch("suite.network"),
            patch("suite.drive", verify),
        ):
            self.assertFalse(execute(Path(directory), run, "fixture", verify_only=True))
            self.assertEqual(verdict(row), "failed")
        self.assertFalse(row["checks"]["node"])

    def test_switch_spends_reference_their_own_source_and_are_never_resent(self):
        run = run_data()
        for pool in ("Orchard", "Ironwood"):
            source = receipt_row(pool)
            source["signed"]["id"] = pool
            run["rows"][pool] = source
        for pool in ("Orchard", "Ironwood"):
            flow = "Spend" + pool
            request = request_for(run, flow, "fixture")
            self.assertEqual(request["parent"]["id"], pool)
            self.assertTrue(request["broadcast"])
            run["rows"][flow] = {"signed": receipt_row(flow)["signed"]}
            self.assertFalse(request_for(run, flow, "fixture")["broadcast"])

    def test_only_payments_from_ironwood_notes_check_their_parent(self):
        for key, flows in [
            ("parent_pair", {"Unshield"}),
            ("parent_note", {"SpendOrchard", "SpendIronwood"}),
        ]:
            self.assertEqual({flow for flow in FLOWS if key in expected(flow)}, flows)

    def test_a_key_switch_makes_one_note_and_other_transfers_make_two(self):
        for key, flows in [
            ("one_output", {"Orchard", "Ironwood"}),
            (
                "two_outputs",
                {"Shield", "Unshield", "SpendOrchard", "SpendIronwood"},
            ),
        ]:
            self.assertEqual({flow for flow in FLOWS if key in expected(flow)}, flows)

    def test_every_required_invariant_gates_its_flow(self):
        for flow in FLOWS:
            for key in expected(flow):
                with self.subTest(flow=flow, key=key):
                    row = receipt_row(flow)
                    self.assertEqual(verdict(row), "passed")
                    del row["checks"][key]
                    self.assertEqual(verdict(row), "pending")
                    row["checks"][key] = False
                    self.assertEqual(verdict(row), "failed")

    def test_report_distinguishes_passed_failed_and_unreached_checks(self):
        run = run_data()
        row = receipt_row("SpendOrchard")
        run["rows"]["SpendOrchard"] = row
        row["checks"]["payment_inputs"] = False
        del row["checks"]["unrelated"]
        html = render(run)
        self.assertIn(
            'The note’s spend identifier appears in this payment.</span><span class="pill failed">failed',
            html,
        )
        self.assertIn(
            'All unrelated Ironwood notes in the sender account remain unspent.</span><span class="pill untested">Not run',
            html,
        )
        self.assertIn(
            'Its value funds this payment exactly.</span><span class="pill passed">passed',
            html,
        )

    def test_wrong_explorer_hash_fails_only_the_hash_comparison(self):
        results = {}
        with self.assertRaises(RuntimeError):
            check_explorer(TX, BLOCK.replace(HASH, TXID), RECEIPT, results)
        self.assertEqual([k for k, v in results.items() if not v], ["block_hash"])

    def test_restored_inventory_keeps_ordinary_change_and_detects_duplicate_notes(self):
        def payment(txid, amount, change):
            return {
                "signed": {"id": txid, "input": amount, "outputs": [change, change]}
            }

        rows = {
            "SpendOrchard": payment("old", 21, 10),
            "SpendIronwood": payment("first", 23, 11),
            "HybridReceive": payment("next", 11, 5),
            "HybridSend": payment("return", 5, 2),
        }
        old = ["old", 1, 10]
        change = ["next", 1, 5]
        scans = [
            [["next", 0, 5]],
            [old, change],
            [["return", 1, 2]],
            [old, change, ["return", 0, 2]],
        ]
        self.assertTrue(check_inventories(rows, "HybridSend", scans))
        scans[-1].remove(old)
        self.assertFalse(check_inventories(rows, "HybridSend", scans))
        scans[-1].extend([change, change])
        self.assertFalse(check_inventories(rows, "HybridSend", scans))

    def test_hybrid_replay_needs_every_recovery_check_and_cannot_resubmit(self):
        for key in (
            "inventory",
            "restart",
            "rewind",
            "replay",
            "tip_first",
            "missing_payload",
        ):
            row = receipt_row("HybridAfter")
            self.assertEqual(verdict(row), "passed")
            del row["checks"][key]
            self.assertNotEqual(verdict(row), "passed")
        run = run_data()
        run["rows"]["HybridAfter"] = row
        request = request_for(run, "HybridAfter", "fixture")
        self.assertFalse(request["broadcast"])
        self.assertEqual(request["verify"], row["signed"])
