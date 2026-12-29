"""Pre-activation orchestration without starting a simulator or Docker."""
from contextlib import ExitStack
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import regtest_chain
import zebra_ironwood as runner


class ZebraIronwoodTest(unittest.TestCase):
    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        stack.enter_context(patch.dict(os.environ, {"E2E_DRIVER_PORT": "0",
                                                  "NU7_REGTEST_RPC_PORT": "9999",
                                                  "E2E_MINE_BETWEEN_PHASES": "3"}))
        root = Path(stack.enter_context(tempfile.TemporaryDirectory()))
        stack.enter_context(patch.object(runner, "ROOT", root))
        stack.enter_context(patch.object(runner, "build", side_effect=lambda name, *args: name))
        self.schedule = regtest_chain.ActivationSchedule(500, 1000)
        self.chain = stack.enter_context(patch.object(runner, "chain"))
        self.chain.return_value.__enter__.return_value = dict(
            self.schedule.environment(), VIZOR_E2E_BACKEND="zebra",
            VIZOR_E2E_RPC_PORT="42111", VIZOR_E2E_LWD_PORT="42112")
        self.run = stack.enter_context(patch.object(subprocess, "run"))

    def commands(self):
        return [call.args[0] for call in self.run.call_args_list]

    def test_rust_cases_use_the_private_endpoints(self):
        for case in runner.RUST_CASES:
            with self.subTest(case=case):
                runner.execute(case)
                self.assertEqual(self.commands()[-1][0], "ironwood_regtest_" + case.replace("-", "_"))
                self.assertEqual(self.chain.call_args.kwargs["ironwood_schedule"], self.schedule)
                env = self.run.call_args.kwargs["env"]
                self.assertEqual(env["NU7_REGTEST_RPC_PORT"], "42111")
                self.assertEqual(env["NU7_REGTEST_LIGHTWALLETD_PORT"], "42112")
                self.assertEqual(env["COMPOSE_PROJECT_NAME"], self.chain.call_args.kwargs["project"])
                self.assertEqual(env["VIZOR_E2E_ORCHARD_FUNDER"], "regtest_orchard_funder")

    def test_nu7_fee_fixture_passes_custom_heights_and_device(self):
        endpoints = self.chain.return_value.__enter__.return_value
        endpoints.update(VIZOR_E2E_BACKEND="zakura", VIZOR_E2E_NU7="525")
        with patch.dict(os.environ, {"NU7_REGTEST_NU7_HEIGHT": "525", "E2E_TEST_FILE": "",
                                     "E2E_ORCHARD_FUNDING_AMOUNT": "0.0105",
                                     "E2E_ORCHARD_FUNDING_NOTE_COUNT": "1"}):
            runner.execute("migration-nu7", backends=[regtest_chain.Zakura], udid="macos")
        self.assertIs(self.chain.call_args.args[0], regtest_chain.Zakura)
        self.assertEqual(self.chain.call_args.kwargs["ironwood_schedule"],
                         regtest_chain.ActivationSchedule(500, 525))
        fund, app = self.commands()
        self.assertIn("1050000", fund)
        self.assertIn("integration_test/regtest_ironwood_migration_test.dart", app)
        self.assertIn("--dart-define=ZCASH_REGTEST_NU7_ACTIVATION_HEIGHT=525", app)
        self.assertIn("--dart-define=ZCASH_E2E_FIRST_UNLOCK_MNEMONIC_KEYCHAIN=true", app)
        self.assertEqual(self.run.call_args.kwargs["env"]["VIZOR_E2E_BACKEND"], "zakura")

    def test_restart_failure_reports_phase_and_unstarted_backend(self):
        self.run.side_effect = [None, None, None, subprocess.TimeoutExpired(["test", "secret"], 9)]
        with self.assertRaises(subprocess.TimeoutExpired):
            runner.execute("restart", "sim-id", backends=[regtest_chain.Zakura, regtest_chain.Zebra])
        path, = (runner.ROOT / ".regtest-logs").glob("suite-ironwood-*/report.json")
        report = json.loads(path.read_text())
        self.assertEqual(report["status"], "timed_out")
        self.assertEqual(report["first_failure"]["stage"]["phase"], "mobile_ironwood_background_restart_resume")
        self.assertEqual(report["not_run"], [{"backend": "zebra", "scenario": "restart"}])
        self.assertNotIn("secret", path.read_text())

    def test_restart_preserves_install_and_uses_one_driver(self):
        runner.execute("restart", "sim-id")
        fund, prepare, mine, resume = self.commands()
        self.assertIn("123000000", fund)
        self.assertIn("--no-uninstall", prepare)
        self.assertNotIn("--no-uninstall", resume)
        self.assertEqual(mine, ("scripts/nu7-regtest/mine.sh", "3"))
        self.assertEqual(prepare[7:], resume[6:])
        self.assertIn("sim-id", resume)
        self.assertIn("--dart-define=VIZOR_FORM_FACTOR=mobile", resume)
        self.assertNotIn("--dart-define=ZCASH_E2E_FIRST_UNLOCK_MNEMONIC_KEYCHAIN=true", resume)
        self.assertIn("--dart-define=ZCASH_REGTEST_NU7_ACTIVATION_HEIGHT=1000", resume)

    def test_gift_funder_is_private_and_removed_on_failure(self):
        self.run.side_effect = [None, None, subprocess.CalledProcessError(1, "flutter")]
        with patch.object(subprocess, "check_output", return_value=b'{"addresses":["a","b","c"]}') as setup:
            with patch.object(runner, "rpc", side_effect=[112, 500]), self.assertRaises(subprocess.CalledProcessError):
                runner.execute("gift", "sim-id")
        fund, mine, test = self.commands()
        self.assertEqual(fund[-3:], ("a", "b", "c"))
        self.assertIn("150000000", fund)
        self.assertEqual(mine[-1], "388")
        self.assertIn("--dart-define=ZCASH_E2E_ZCASHD_RPC_URL=http://127.0.0.1:42111", test)
        self.assertIn("--run-skipped", test)
        self.assertFalse(Path(setup.call_args.args[0][-1]).parent.exists())
        self.chain.return_value.__exit__.assert_called_once()

    def test_voting_setup_uses_first_unlock_on_both_backends(self):
        runner.execute("voting", backends=[regtest_chain.Zakura, regtest_chain.Zebra])
        setups = [cmd for cmd in self.commands()
                  if "integration_test/regtest_voting_ironwood_setup_test.dart" in cmd]
        self.assertEqual(len(setups), 2)
        for setup in setups:
            self.assertIn("--dart-define=ZCASH_E2E_FIRST_UNLOCK_MNEMONIC_KEYCHAIN=true", setup)

    def test_mobile_voting_keeps_mac_setup_and_same_chain(self):
        with patch.dict(os.environ, {"FLUTTER_DEVICE": "sim-id", "VIZOR_FORM_FACTOR": "mobile"}):
            runner.execute("voting")
        deps, fund, setup, vote = self.commands()
        self.assertEqual(deps, ["scripts/e2e/flutter-macos-regtest-voting.sh", "--build-deps"])
        self.assertIn("13000000", fund)
        self.assertIn("macos", setup)
        self.assertIn("--dart-define=VIZOR_FORM_FACTOR=desktop", setup)
        self.assertIn("--dart-define=ZCASH_E2E_FIRST_UNLOCK_MNEMONIC_KEYCHAIN=true", setup)
        self.assertEqual(vote, ("scripts/e2e/flutter-macos-regtest-voting.sh", "--on-chain"))
        env = self.run.call_args.kwargs["env"]
        self.assertIs(self.run.call_args_list[2].kwargs["env"], env)
        self.assertEqual(env["FLUTTER_DEVICE"], "sim-id")
        self.assertEqual(env["VIZOR_FORM_FACTOR"], "mobile")

    def test_one_block_reorg_replays_only_the_original_pending_claim(self):
        with patch.object(regtest_chain, "rpc", side_effect=[508, ["tx"], "old", "raw", "new"]):
            with patch.object(regtest_chain, "mine_empty_branch") as mine:
                with patch.object(regtest_chain, "restore_pending") as restore:
                    regtest_chain.reorg_pending_claim(
                        regtest_chain.Zakura, self.schedule, "rpc", "lwd", 507, ["tx"])
        mine.assert_called_once_with(regtest_chain.Zakura, "rpc", "lwd", 507, 509,
                                     ironwood_schedule=self.schedule)
        restore.assert_called_once_with("rpc", {"tx": "raw"})

    def test_reorg_rejects_missing_claim_before_starting_miner(self):
        with patch.object(regtest_chain, "rpc", side_effect=[508, ["other"]]):
            with patch.object(regtest_chain, "mine_empty_branch") as mine:
                with self.assertRaisesRegex(ValueError, "not pending"):
                    regtest_chain.reorg_pending_claim(
                        regtest_chain.Zakura, self.schedule, "rpc", "lwd", 507, ["tx"])
                mine.assert_not_called()

    def test_reorg_rejects_an_extension_of_the_original_tip(self):
        with patch.object(regtest_chain, "rpc", side_effect=[508, ["tx"], "old", "raw", "old"]):
            with patch.object(regtest_chain, "mine_empty_branch"):
                with self.assertRaisesRegex(RuntimeError, "not replaced"):
                    regtest_chain.reorg_pending_claim(
                        regtest_chain.Zakura, self.schedule, "rpc", "lwd", 507, ["tx"])
