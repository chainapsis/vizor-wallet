"""Regression tests for the daily wallet PIR config update."""

from contextlib import redirect_stdout
import hashlib
import importlib.util
import io
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location(
    "updater", Path(__file__).with_name("update-wallet-pir-config.py")
)
updater = importlib.util.module_from_spec(spec)
spec.loader.exec_module(updater)


class UpdateTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        root = Path(directory.name)
        self.original = updater.ASSET.read_bytes()
        self.source = updater.DART.read_bytes()
        paths = patch.multiple(updater, ASSET=root / "config.json", DART=root / "config.dart")
        paths.start()
        self.addCleanup(paths.stop)
        updater.ASSET.write_bytes(self.original)
        updater.DART.write_bytes(self.source)

    def assert_unchanged(self):
        self.assertEqual(updater.ASSET.read_bytes(), self.original)
        self.assertEqual(updater.DART.read_bytes(), self.source)

    def test_current_and_offline_check(self):
        with patch.object(updater, "fetch", return_value=self.original) as fetch:
            updater.update(check=True)
            fetch.assert_not_called()
            updater.update()
            fetch.assert_called_once_with("prod")
        self.assert_unchanged()

    def test_damaged_bundle_is_not_silently_repinned(self):
        updater.ASSET.write_bytes(self.original + b" ")
        with patch.object(updater, "fetch") as fetch, self.assertRaises(ValueError):
            updater.update()
        fetch.assert_not_called()

    def test_probe_only_reports_changes(self):
        for data, expected in [(self.original, "false"), (self.original + b" ", "true")]:
            out = io.StringIO()
            with patch.object(updater, "fetch", return_value=data), redirect_stdout(out):
                updater.update(probe=True)
            self.assertEqual(out.getvalue().strip(), expected)
            self.assert_unchanged()

    def test_outage_or_inconsistent_publication_preserves_both_files(self):
        with patch.object(updater, "fetch", side_effect=TimeoutError), self.assertRaises(TimeoutError):
            updater.update()
        with patch.object(updater, "fetch", side_effect=[self.original + b" ", self.original]), \
                self.assertRaises(ValueError):
            updater.update()
        self.assert_unchanged()

    @unittest.skipUnless(shutil.which("wallet-pir-config"), "requires the Zakura CLI")
    def test_rejects_wrong_network_even_with_matching_immutable_copy(self):
        config = json.loads(self.original)
        config["network"] = "testnet"
        with patch.object(updater, "fetch", return_value=json.dumps(config).encode()), \
                self.assertRaises(subprocess.CalledProcessError):
            updater.update()
        self.assert_unchanged()

    @unittest.skipUnless(shutil.which("wallet-pir-config"), "requires the Zakura CLI")
    def test_pins_exact_published_bytes_and_is_idempotent(self):
        latest = self.original + b"\r\n"
        digest = hashlib.sha256(latest).hexdigest()
        with patch.object(updater, "fetch", return_value=latest) as fetch:
            updater.update()
            fetch.assert_called_with(f"pins/prod/{digest}")
            updater.update(check=True)
            updater.update()
            self.assertEqual(fetch.call_count, 3)
        self.assertEqual(updater.ASSET.read_bytes(), latest)
        self.assertIn(digest.encode(), updater.DART.read_bytes())


if __name__ == "__main__":
    unittest.main()
