"""Regression checks for the test signer packaged alongside the Wallet SDK."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest import mock

import update_vault_sdk
from update_vault_sdk import update
from vault_lock_drift import ALLOWLIST_SCHEMA, CRATES_IO, check_lock_drift, peer_pin_drift
from verify_vault_sdk import digest, expand_manifest, host_paths, verify_pair


class VaultPairTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        vendor = Path(tmp.name) / "vendor"
        shutil.copytree(Path(__file__).resolve().parents[1] / "rust/vendor", vendor)
        self.runtime = vendor / "vault"
        self.host = vendor / "vault-host"

    def test_preserve_vault_zakura_requirements(self):
        member = b'pczt = { workspace = true, features = ["signer"] }\n'
        for source in ("=0.2.0-rc.3", "=0.2.0-rc.9"):
            shared = {"pczt": {"package": "zakura-pczt", "version": source}}
            self.assertEqual(expand_manifest(member, {}, shared),
                ('pczt = { package = "zakura-pczt", version = "' + source +
                 '", features = ["signer"] }\n').encode())

    def test_published_members_are_private_in_wallet(self):
        manifest = b'[package]\npublish = ["crates-io"]\n'
        self.assertEqual(expand_manifest(manifest, {"publish": False}, {}),
                         b"[package]\npublish = false\n")

    def test_workspace_dependencies_become_standalone(self):
        shared = {"a": {"package": "x-a", "version": "=1.0.0", "default-features": False},
                  "b": "0.8", "c": {"path": "crates/c"}}
        member = (b'a = { workspace = true, features = [\n    "one",\n] }\n'
                  b'b = { workspace = true }\n')
        self.assertEqual(
            expand_manifest(member, {}, shared),
            b'a = { package = "x-a", version = "=1.0.0", default-features = false, features = ["one"] }\n'
            b'b = "0.8"\n')
        self.assertEqual(
            expand_manifest(b'a = { workspace = true, default-features = true }\n', {}, shared),
            b'a = { package = "x-a", version = "=1.0.0" }\n')
        for line, message in ((b"c = { workspace = true }", "Unsupported workspace dependency"),
                              (b"d = { workspace = true }", "Missing workspace dependency"),
                              (b"b = { workspace = true, default-features = false }", "cannot disable"),
                              (b"b.workspace = true", "Unrecognized workspace inheritance")):
            with self.subTest(line=line), self.assertRaisesRegex(ValueError, message):
                expand_manifest(line, {}, shared)

    def test_checked_in_pair(self):
        runtime, pair = verify_pair(self.runtime)
        self.assertEqual(runtime["source_revision"], pair["source_revision"])

    def test_checked_in_peer_and_simulator_match_runtime(self):
        runtime, _ = verify_pair(self.runtime)
        for name in ("vault-peer.pin", "vault-simulator.pin"):
            with self.subTest(name=name):
                pin = Path(__file__).resolve().parent / "vault-e2e" / name
                commits = [line for line in pin.read_text().splitlines() if line.startswith("commit=")]
                self.assertEqual(commits, ["commit=" + runtime["source_revision"]])

    def test_signer_drift_names_the_changed_file(self):
        for relative in ("crates/vizor-vault-store/src/signing_member.rs",
                         "crates/vizor-vault-store/Cargo.toml",
                         "fixtures/mobile/response-limits.json",
                         "fixtures/hash-domains-v1/adapter-contracts/voting-review.json",
                         "fixtures/support-matrix/v1.json",
                         "fixtures/signing-round-v1/testnet/base-ordinary-ironwood/members/000-signer.pczt"):
            with self.subTest(path=relative):
                file = self.host / relative
                original = file.read_bytes()
                file.write_bytes(original + b" ")
                with self.assertRaisesRegex(ValueError, "Host signer hash mismatch") as error:
                    verify_pair(self.runtime)
                self.assertIn(relative, str(error.exception))
                file.write_bytes(original)

    def test_missing_and_extra_sources(self):
        extra = self.host / "crates/vizor-vault-store/src/extra.rs"
        extra.touch()
        with self.assertRaisesRegex(ValueError, "extra.rs"):
            verify_pair(self.runtime)
        extra.unlink()
        (self.host / "crates/vizor-vault-store/src/derivation.rs").unlink()
        with self.assertRaisesRegex(ValueError, "derivation.rs"):
            verify_pair(self.runtime)

    def test_update_preserves_local_edits_and_unrelated_files(self):
        vendor = self.runtime.parent
        source = self.runtime / "crates/vizor-vault-core/src/bonsai/keys.rs"
        source.write_text("local change")
        other = vendor / "unrelated"
        other.touch()
        with self.assertRaisesRegex(ValueError, "vendor directory"):
            update(vendor, None, None, None, None)
        self.assertTrue(other.is_file())
        other.unlink()
        with self.assertRaisesRegex(ValueError, "keys.rs"):
            update(vendor, None, None, None, None)
        self.assertEqual(source.read_text(), "local change")

    def test_integration_requires_the_requested_revision_before_git_reads(self):
        with self.assertRaisesRegex(ValueError, "--revision"):
            verify_pair(self.runtime, source_repo=self.host)
        with self.assertRaisesRegex(ValueError, "Requested Vault revision"):
            verify_pair(self.runtime, source_repo=self.host, revision="0" * 40)

    def test_refresh_checks_retired_files_but_does_not_select_them(self):
        # A previously recorded signer can have paths absent from the new tree.
        relative = "crates/vault-pq/src/keys.rs"
        retired = self.host / relative
        retired.parent.mkdir(parents=True)
        retired.write_bytes(b"old")
        path = self.runtime / "PAIRING.json"
        pair = json.loads(path.read_text())
        pair["host_sha256"][relative] = digest(b"old")
        path.write_text(json.dumps(pair))
        self.assertNotIn(relative, host_paths(pair["host_sha256"]))
        with self.assertRaisesRegex(ValueError, "Unexpected host signer path"):
            verify_pair(self.runtime)
        # The previous pairing also predates the generated adapter limits.
        limits = "fixtures/mobile/response-limits.json"
        (self.host / limits).unlink()
        del pair["host_sha256"][limits]
        path.write_text(json.dumps(pair))
        retired.write_bytes(b"edited")
        with self.assertRaisesRegex(ValueError, "Host signer hash mismatch"):
            update(self.runtime.parent, None, None, None, None)
        self.assertEqual(retired.read_bytes(), b"edited")
        retired.write_bytes(b"old")
        # The old inventory passes preflight and selection reaches the new SHA.
        with self.assertRaisesRegex(ValueError, "immutable full Git revision"):
            update(self.runtime.parent, None, "branch", None, None)

    def test_adapter_projection_limits(self):
        fixtures = self.host / "fixtures"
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
        contract = self.host / "fixtures/hash-domains-v1/adapter-contracts/coin-round-review.json"
        cases = json.loads(contract.read_text())["cases"]
        self.assertEqual({case["presentation"]["action"] for case in cases},
                         {"send", "move_in", "move_out", "shielding", "tex_payment"})
        for case in cases:
            with self.subTest(case=case["id"]):
                self.assertGreater(case["presentation"]["headline_zat"], 0)
                self.assertGreaterEqual(case["presentation"]["recipient_count"], 0)

    def test_mixed_revisions(self):
        path = self.runtime / "PAIRING.json"
        pair = json.loads(path.read_text())
        pair["source_revision"] = "0" * 40
        path.write_text(json.dumps(pair))
        with self.assertRaisesRegex(ValueError, "pairing mismatch"):
            verify_pair(self.runtime)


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

    def test_peer_pin_drift_is_reported(self):
        pin = self.tmp / "vault-peer.pin"
        pin.write_text("repository=unused\ncommit=" + "a" * 40 + "\n")
        self.assertIn("no drift", peer_pin_drift("a" * 40, pin=pin))
        report = peer_pin_drift("b" * 40, pin=pin)
        for expected in ("DRIFT", "a" * 40, "b" * 40):
            self.assertIn(expected, report)

    def test_update_stops_on_unlisted_drift_before_writing(self):
        self.assert_update_stops("pczt: unlisted", self.WALLET.replace('"2.0.0"', '"2.0.1"'))

    def repository(self, name, files):
        """Commit `files` to a new repository under the test directory and return (path, commit)."""
        root = self.tmp / name
        for path, text in files.items():
            (root / path).parent.mkdir(parents=True, exist_ok=True)
            (root / path).write_text(text)

        def git(*args):
            return subprocess.check_output(
                ["git", "-C", str(root), "-c", "user.name=test", "-c", "user.email=test@invalid",
                 "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null", *args], text=True)

        git("init", "-q")
        git("add", ".")
        git("commit", "-qm", name)
        return root, git("rev-parse", "HEAD").strip()

    def assert_update_stops(self, message, wallet_lock, source_files={}, capabilities="[]"):
        """Run update() on small Vault and Wallet repositories and expect it to write nothing."""
        # source_paths() runs first, so the tree needs the canonical SDK file names.
        files = {"Cargo.lock": self.VAULT, "Cargo.toml": "[workspace.package]\n", **source_files}
        for crate in ("vizor-vault-core", "vizor-vault-protocol"):
            files["crates/" + crate + "/Cargo.toml"] = files["crates/" + crate + "/src/lib.rs"] = ""
        source, revision = self.repository("source", files)
        wallet, wallet_commit = self.repository("wallet", {
            "test/fixtures/signer_capabilities.json": capabilities, "unexported.txt": "wallet tree"})
        vendor = self.tmp / "vendor"
        shutil.copytree(Path(__file__).resolve().parents[1] / "rust/vendor", vendor)
        (self.tmp / "Cargo.lock").write_text(wallet_lock)
        before = {p: p.read_bytes() for p in vendor.rglob("*") if p.is_file()}
        scratch = self.tmp / "scratch"
        with self.assertRaisesRegex(ValueError, message) as error:
            update(vendor, source, revision, scratch, "0" * 40, allowlist=self.allowlist,
                   wallet_repo=wallet, wallet_commit=wallet_commit)
        self.assertFalse(scratch.exists())
        self.assertEqual({p: p.read_bytes() for p in vendor.rglob("*") if p.is_file()}, before)
        return revision, wallet_commit, str(error.exception)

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
    MATCHING = "The next step rejects the small repository's manifest"

    def test_update_stops_on_a_parity_difference_before_writing(self):
        revision, wallet_commit, message = self.assert_update_stops(
            "capability parity differs", self.WALLET, self.PARITY)
        self.assertIn("capability voting", message)
        self.assertIn(revision, message)
        self.assertIn(wallet_commit, message)

    def test_update_continues_past_a_matching_parity_check(self):
        # The next step rejects the small repository's manifest.
        self.assert_update_stops("Missing workspace package field", self.WALLET, self.PARITY, '["voting"]')

    def test_update_needs_vaults_parity_script(self):
        self.assert_update_stops("has no scripts/check-wallet-parity.py", self.WALLET)

    def test_update_needs_the_refresh_mode(self):
        self.assert_update_stops("has no refresh mode", self.WALLET,
                                 self.parity("return [], 'compared'", refresh=False))

    def test_update_needs_the_two_commit_mode(self):
        self.assert_update_stops("has no two-commit mode", self.WALLET,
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
            self.assert_update_stops("Missing workspace package field", self.WALLET, script)

    def test_parity_script_cannot_write_outside_its_sandbox(self):
        escaped = self.tmp / "escaped"
        script = self.parity(f"open({str(escaped)!r}, 'w').write('x')\nreturn [], 'compared'")
        self.assert_update_stops("failed in its sandbox.*refused to open", self.WALLET, script)
        self.assertFalse(escaped.exists())

    def test_parity_script_cannot_read_the_wallet_tree_or_start_processes(self):
        wallet_file = self.tmp / "wallet/unexported.txt"
        for body, refusal in ((f"open({str(wallet_file)!r}).read()", "refused to open"),
                              ("subprocess.run(['true'])", "subprocess.Popen is not allowed")):
            with self.subTest(refusal=refusal):
                self.setUp()
                self.assert_update_stops("failed in its sandbox.*" + refusal, self.WALLET,
                                         self.parity(body + "\nreturn [], 'compared'"))

    def test_parity_script_failure_or_unreadable_output_stops_the_refresh(self):
        for script, refusal in (
                ({"scripts/check-wallet-parity.py": "import sys\nsys.exit(3)\n"}, r"exit 3"),
                (self.parity("print('not a result')\nreturn [], 'compared'"), "no readable result"),
                (self.parity("return 'not a list', 'compared'"), "no readable result")):
            with self.subTest(refusal=refusal):
                self.setUp()
                self.assert_update_stops(refusal, self.WALLET, script)

    def test_parity_script_timeout_stops_the_refresh(self):
        with mock.patch.object(update_vault_sdk, "PARITY_TIMEOUT", 1):
            self.assert_update_stops("did not finish within 1 s", self.WALLET,
                                     self.parity("while True:\n    pass"))

if __name__ == "__main__":
    unittest.main()
