"""Regression checks for the Git SDK, Wallet fixtures and parity gate."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest import mock

import update_vault_sdk
from update_vault_sdk import MANAGED, update
from vault_lock_drift import ALLOWLIST_SCHEMA, CRATES_IO, check_lock_drift
from verify_vault_sdk import CRATES, FILES, PINS, ROOT, REPOSITORY, sdk_revision, verify


class VaultSdkTests(unittest.TestCase):
    def setUp(self):
        self.manifest = (ROOT / "rust/Cargo.toml").read_text()
        self.lock = (ROOT / "rust/Cargo.lock").read_text()
        self.revision = sdk_revision(self.manifest, self.lock)

    def test_checked_in_pins_and_fixtures(self):
        self.assertEqual(verify(), self.revision)

    def test_separate_hybrid_package_is_rejected_even_at_the_sdk_pin(self):
        source = f"git+{REPOSITORY}?rev={self.revision}#{self.revision}"
        stale = lock(("vizor-vault-hybrid", "0.1.0", source)).split("\n", 1)[1]
        with self.assertRaisesRegex(ValueError, "Unexpected Vault SDK package.*vizor-vault-hybrid"):
            sdk_revision(self.manifest, self.lock + "\n" + stale)

    def test_bad_sources_and_mixed_pins(self):
        old = self.revision
        for manifest, lock, error in (
            (self.manifest.replace(REPOSITORY, "https://example.invalid", 1), self.lock, "must use"),
            (self.manifest.replace(old, old[:8], 1), self.lock, "full commit"),
            (self.manifest, self.lock.replace(old, "a" * 40, 1), "matching Git pin"),
            (self.manifest.replace(old, "a" * 40, 1), self.lock.replace(old, "a" * 40, 2), "different revisions"),
            (self.manifest, self.lock + '\n[[package]]\nname="vizor-vault-store"\n', "matching Git pin"),
            (self.manifest.replace("test-authorization", "unused"), self.lock, "dev signer"),
        ):
            with self.subTest(error=error), self.assertRaisesRegex(ValueError, error):
                sdk_revision(manifest, lock)

    def test_duplicate_product_signer_is_rejected(self):
        store = next(line for line in self.manifest.splitlines() if line.startswith("vizor-vault-store ="))
        for entry in (store, 'signer = { package = "vizor-vault-store", version = "0.1" }'):
            manifest = self.manifest.replace("[dependencies]", "[dependencies]\n" + entry, 1)
            with self.assertRaisesRegex(ValueError, "dev-only"):
                sdk_revision(manifest, self.lock)

    def test_refresh_leaves_unrelated_references_untouched(self):
        rev = self.revision
        prefix = f'# baseline {rev}\nother = {{ rev = "{rev}" }}\n'
        new = "b" * 40
        data = prefix + f'vizor-vault-core = {{ rev = "{rev}" }} # was {rev}\r\n'
        expected = prefix + f'vizor-vault-core = {{ rev = "{new}" }} # was {rev}\r\n'
        self.assertEqual(update_vault_sdk.replace_pins(data.encode(), CRATES, rev, new), expected.encode())

    def test_edited_fixture_or_pin_fails_verification(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for path in MANAGED:
                (root / path).parent.mkdir(parents=True, exist_ok=True)
                (root / path).write_bytes((ROOT / path).read_bytes())
            for path in (*PINS, next(iter(FILES))):
                with self.subTest(path=path), self.assertRaisesRegex(ValueError, path):
                    (root / path).write_text("unexpected")
                    verify(root)
                (root / path).write_bytes((ROOT / path).read_bytes())

    def test_adapter_projection_limits(self):
        fixtures = ROOT / "rust/src/wallet/vault/fixtures"
        limits = json.loads((fixtures / "mobile/response-limits.json").read_text())
        for name in ("ordinary-send", "batch", "voting"):
            contract = fixtures / f"hash-domains-v1/adapter-contracts/{name}-review.json"
            data = json.loads(contract.read_text())
            limit = limits["platform"]
            for family in data.get("families", [data]):
                cases = {case["id"]: case for case in family["cases"]}
                geometry = cases["valid"]["review"]["projected_response_geometry"]
                self.assertLessEqual(geometry["canonical_bytes"], limit["maximumResponseBytes"])
                self.assertLessEqual(geometry["fragment_count"], limit["maximumFrames"])
                rejected = cases["oversized_geometry"]["review"]["projected_response_geometry"]
                self.assertEqual(rejected["fragment_count"], limit["maximumFrames"] + 1)

    def test_coin_round_presentations(self):
        contract = ROOT / "rust/src/wallet/vault/fixtures/hash-domains-v1/adapter-contracts/coin-round-review.json"
        cases = json.loads(contract.read_text())["cases"]
        self.assertEqual({case["presentation"]["action"] for case in cases},
                         {"send", "move_in", "move_out", "shielding", "tex_payment"})
        for case in cases:
            with self.subTest(case=case["id"]):
                self.assertGreater(case["presentation"]["headline_zat"], 0)
                self.assertGreaterEqual(case["presentation"]["recipient_count"], 0)

def lock(*packages):
    text = "version = 4\n"
    for name, version, *source in packages:
        text += f'[[package]]\nname = "{name}"\nversion = "{version}"\n'
        source = source[0] if source else CRATES_IO
        if source:
            text += f'source = "{source}"\n'
    return text


class LockDriftTests(unittest.TestCase):
    VAULT = lock(("orchard", "1.0.0"), ("pczt", "2.0.0"), ("local", "0.1.0", None),
                 ("vault-only", "1.0.0"))
    WALLET = lock(("orchard", "1.0.0"), ("pczt", "2.0.0"), ("local", "0.1.0", None),
                  ("wallet-only", "9.0.0"))
    FORK = "git+https://example.invalid/pczt?rev=1#1"

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.allowlist = self.tmp / "allowlist.json"
        self.allow({})

    def allow(self, packages):
        self.allowlist.write_text(json.dumps({"schema": ALLOWLIST_SCHEMA, "packages": packages}))

    def test_matching_common_packages_pass(self):
        self.assertEqual(check_lock_drift(self.VAULT, self.WALLET, self.allowlist), 0)

    def test_unlisted_version_source_and_extra_copy_drift_fails(self):
        for wallet, name in (
                (self.WALLET.replace('"2.0.0"', '"2.0.1"'), "pczt"),
                (lock(("pczt", "2.0.0", self.FORK)), "pczt"),
                (self.WALLET + lock(("orchard", "0.9.0")).split("\n", 1)[1], "orchard")):
            with self.subTest(wallet=wallet), self.assertRaisesRegex(ValueError, name + ": unlisted"):
                check_lock_drift(self.VAULT, wallet, self.allowlist)

    def test_allowlisted_drift_passes_only_as_recorded(self):
        entry = {"vault_only": ["2.0.0"], "wallet_only": ["2.0.1"], "reason": "test"}
        self.allow({"pczt": entry})
        drifted = self.WALLET.replace('"2.0.0"', '"2.0.1"')
        self.assertEqual(check_lock_drift(self.VAULT, drifted, self.allowlist), 1)
        with self.assertRaisesRegex(ValueError, "pczt: differs from its entry"):
            check_lock_drift(self.VAULT, self.WALLET.replace('"2.0.0"', '"2.0.2"'), self.allowlist)
        with self.assertRaisesRegex(ValueError, "pczt: listed difference no longer exists"):
            check_lock_drift(self.VAULT, self.WALLET, self.allowlist)
        self.allow({"pczt": {**entry, "reason": " "}})
        with self.assertRaisesRegex(ValueError, "needs versions and a reason"):
            check_lock_drift(self.VAULT, drifted, self.allowlist)

    def test_only_the_pinned_source_is_equivalent_to_a_workspace_member(self):
        source = "git+https://example.invalid/vault?rev=1#1"
        wallet = self.WALLET.replace('name = "local"', 'name = "local"\nsource = "' + source + '"')
        self.assertEqual(check_lock_drift(self.VAULT, wallet, self.allowlist,
                                          sdk_sources={"local": source}), 0)
        with self.assertRaisesRegex(ValueError, "local: unlisted"):
            check_lock_drift(self.VAULT, wallet, self.allowlist, sdk_sources={"local": self.FORK})

    def repository(self, name, files):
        """Commit `files` to a new repository under the test directory and return (path, commit)."""
        root = self.tmp / name
        for path, text in files.items():
            (root / path).parent.mkdir(parents=True, exist_ok=True)
            (root / path).write_bytes(text if isinstance(text, bytes) else text.encode())

        def git(*args):
            return subprocess.check_output(
                ["git", "-C", str(root), "-c", "user.name=test", "-c", "user.email=test@invalid",
                 "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null", *args], text=True)

        git("init", "-q")
        git("add", ".")
        git("commit", "-qm", name)
        return root, git("rev-parse", "HEAD").strip()

    def wallets(self, source_files, capabilities="[]"):
        files = {path: (ROOT / path).read_bytes() for path in MANAGED}
        wallet, commit = self.repository("wallet", {
            **files, "test/fixtures/signer_capabilities.json": capabilities, "unexported.txt": "wallet tree"})
        source, revision = self.repository("source", {
            **source_files, "Cargo.lock": self.VAULT})
        return wallet, source, revision, commit

    def assert_update_stops(self, message, source_files=None, capabilities="[]"):
        args = self.wallets(source_files or {}, capabilities)
        with self.assertRaisesRegex(ValueError, message) as error:
            update(*args)
        self.assertEqual(subprocess.check_output(["git", "status", "--porcelain"], cwd=args[0]), b"")
        return args[2], args[3], str(error.exception)

    @staticmethod
    def parity(body, refresh=True):
        """A stand-in for Vault's script whose check runs `body`."""
        mode = ", refresh=False" if refresh else ""
        return {"scripts/check-wallet-parity.py": (
            "import os, subprocess, sys\n"
            "def read_at(repo, commit, path):\n"
            "    raise AssertionError('the sandbox replaces read_at')\n"
            f"def cross_check(vault_repo, vault_commit, wallet_repo, wallet_commit{mode}):\n"
            + "".join("    " + line + "\n" for line in body.splitlines()))}

    # One difference unless Wallet's exported capability table names voting.
    PARITY = parity.__func__(
        "table = read_at(wallet_repo, wallet_commit, 'test/fixtures/signer_capabilities.json')\n"
        "found = [f'capability voting: off in Wallet ({vault_commit}, {wallet_commit})']\n"
        "return ([] if refresh and 'voting' in table else found), 'compared'")

    def refresh_inputs(self):
        files = {remote: (ROOT / path).read_bytes() for path, remote in FILES.items()}
        files.update(self.PARITY)
        files["fixtures/support-matrix/v1.json"] = b'{"new": true}'
        return self.wallets(files, '["voting"]')

    def test_update_preserves_local_edits(self):
        wallet, source, revision, base = self.refresh_inputs()
        path = wallet / PINS[1]
        path.write_text("local changes")
        with self.assertRaisesRegex(ValueError, "local SDK"):
            update(wallet, source, revision, base)
        self.assertEqual(path.read_text(), "local changes")

    def test_update_checks_resolved_lock_before_writing(self):
        wallet, source, revision, base = self.refresh_inputs()
        old = verify(wallet)

        def resolve(_, staged):
            path = staged / "rust/Cargo.lock"
            path.write_text(path.read_text().replace(old, revision))

        # The synthetic Vault lock disagrees with Wallet's allowlist.
        with mock.patch.object(update_vault_sdk, "resolve_lock", resolve):
            with self.assertRaisesRegex(ValueError, "Cargo.lock drift"):
                update(wallet, source, revision, base)
            self.assertEqual(subprocess.check_output(["git", "status", "--porcelain"], cwd=wallet), b"")
            with mock.patch("verify_vault_sdk.check_locks"):
                update(wallet, source, revision, base)
        self.assertEqual(verify(wallet), revision)
        self.assertEqual((wallet / "rust/src/wallet/vault/fixtures/support-matrix/v1.json").read_bytes(),
                         b'{"new": true}')

    def test_update_stops_on_a_parity_difference_before_writing(self):
        revision, wallet_commit, message = self.assert_update_stops(
            "capability parity differs", self.PARITY)
        self.assertIn("capability voting", message)
        self.assertIn(revision, message)
        self.assertIn(wallet_commit, message)

    def test_update_continues_past_a_matching_parity_check(self):
        # The small source lacks the Wallet fixtures needed after the parity gate.
        self.assert_update_stops("Missing Vault inputs", self.PARITY, '["voting"]')

    def test_update_needs_vaults_parity_script(self):
        self.assert_update_stops("has no scripts/check-wallet-parity.py")

    def test_update_needs_the_refresh_mode(self):
        self.assert_update_stops("has no refresh mode",
                                 self.parity("return [], 'compared'", refresh=False))

    def test_update_needs_the_two_commit_mode(self):
        self.assert_update_stops("has no two-commit mode",
                                 {"scripts/check-wallet-parity.py": "def check(root):\n    return []\n"})

    def test_parity_script_runs_without_environment_or_unexported_files(self):
        script = self.parity(
            "inherited = {'VAULT_PARITY_TEST_SECRET', 'PATH', 'HOME'} & set(os.environ)\n"
            "if inherited:\n"
            "    return [f'environment {sorted(inherited)}'], 'compared'\n"
            "try:\n"
            "    read_at(wallet_repo, wallet_commit, 'unexported.txt')\n"
            "except ValueError:\n"
            "    return [], 'compared'\n"
            "return ['read a file that was not exported'], 'compared'")
        with mock.patch.dict(os.environ, {"VAULT_PARITY_TEST_SECRET": "1"}):
            self.assert_update_stops("Missing Vault inputs", script)

    def test_parity_script_cannot_write_outside_its_sandbox(self):
        escaped = self.tmp / "escaped"
        script = self.parity(f"open({str(escaped)!r}, 'w').write('x')\nreturn [], 'compared'")
        self.assert_update_stops("failed in its sandbox.*refused to open", script)
        self.assertFalse(escaped.exists())

    def test_parity_script_cannot_read_the_wallet_tree_or_start_processes(self):
        wallet_file = self.tmp / "wallet/unexported.txt"
        for body, refusal in ((f"open({str(wallet_file)!r}).read()", "refused to open"),
                              ("subprocess.run(['true'])", "subprocess.Popen is not allowed")):
            with self.subTest(refusal=refusal):
                self.setUp()
                self.assert_update_stops("failed in its sandbox.*" + refusal,
                                         self.parity(body + "\nreturn [], 'compared'"))

    def test_parity_script_failure_or_unreadable_output_stops_the_refresh(self):
        for script, refusal in (
                ({"scripts/check-wallet-parity.py": "import sys\nsys.exit(3)\n"}, r"exit 3"),
                (self.parity("print('not a result')\nreturn [], 'compared'"), "no readable result"),
                (self.parity("return 'not a list', 'compared'"), "no readable result")):
            with self.subTest(refusal=refusal):
                self.setUp()
                self.assert_update_stops(refusal, script)

    def test_parity_script_timeout_stops_the_refresh(self):
        with mock.patch.object(update_vault_sdk, "PARITY_TIMEOUT", 1):
            self.assert_update_stops("did not finish within 1 s",
                                     self.parity("while True:\n    pass"))

if __name__ == "__main__":
    unittest.main()
