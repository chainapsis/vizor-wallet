"""Exercise the desktop launcher with real subprocesses, without Flutter or Docker."""

import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))

import e2e_runner as runner


URI = "http://127.0.0.1:12345/test-token=/"
APP = f"""
import os, sys, time
from pathlib import Path
Path("app.pid").write_text(str(os.getpid()))
flags = [os.environ[f"FLUTTER_ENGINE_SWITCH_{{i+1}}"]
         for i in range(int(os.environ["FLUTTER_ENGINE_SWITCHES"]))]
assert "start-paused=true" in flags
assert "disable-service-auth-codes=true" not in flags
assert "VM_SERVICE_URL" not in os.environ
print("flutter: The Dart VM service is listening on {URI}", file=sys.stderr)
time.sleep(30)
"""
DRIVER = f"""
import os
from pathlib import Path
Path("driver.pid").write_text(str(os.getpid()))
assert os.environ["VM_SERVICE_URL"] == "{URI}"
print("Connecting to {URI.replace('http:', 'ws:')}ws")
print("All tests passed.")
"""


class DesktopDriveTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.log = self.root / "wallet.log"

    def launch(self, app=APP, driver=DRIVER, timeout=5):
        with patch.object(runner, "ROOT", self.root):
            return runner.run_logged_command(
                [sys.executable, "-u", "-c", app], self.log,
                env={**os.environ, "VM_SERVICE_URL": "stale"},
                desktop_driver=[sys.executable, "-u", "-c", driver],
                timeout=timeout, success_markers=("All tests passed.",),
            )

    def tearDown(self):
        for pid in self.root.glob("*.pid"):
            with self.assertRaises(ProcessLookupError, msg=pid.name):
                os.kill(int(pid.read_text()), 0)
        self.assertNotIn("test-token", self.log.read_text())

    def test_paused_app_uses_own_loopback_service_and_redacts_both_streams(self):
        _, log = self.launch()
        self.assertIn("listening on <url>", log)
        self.assertIn("Connecting to <url>", log)
        self.assertIn("All tests passed.", log)

    def test_rejects_remote_unauthenticated_or_unrelated_service_lines(self):
        for line in (
            f"The Dart VM service is listening on {URI.replace('127.0.0.1', '192.0.2.1')}",
            "The Dart VM service is listening on http://127.0.0.1:12345/",
            f"Another service is listening on {URI}",
        ):
            with self.subTest(line=line), self.assertRaisesRegex(RuntimeError, "app exited"):
                self.launch(app=f"print({line!r})")
            self.assertFalse((self.root / "driver.pid").exists())

    def test_failed_driver_cannot_pass_even_with_success_marker(self):
        with self.assertRaisesRegex(RuntimeError, "exit=17"):
            self.launch(driver=DRIVER + "raise SystemExit(17)")

    def test_ambiguous_service_fails_without_leaking_uri(self):
        app = APP.replace("time.sleep(30)", f'print("The Dart VM service is listening on {URI}")\ntime.sleep(30)')
        with self.assertRaisesRegex(RuntimeError, "second Dart VM service"):
            self.launch(app=app, driver=DRIVER + "import time; time.sleep(30)")

    def test_missing_success_marker_fails(self):
        with self.assertRaisesRegex(RuntimeError, "missing success markers"):
            self.launch(driver="pass")

    def test_app_exit_stops_waiting_driver(self):
        app = APP.replace("time.sleep(30)", "while not Path('driver.pid').exists(): time.sleep(0.01)")
        with self.assertRaisesRegex(RuntimeError, "app exited"):
            self.launch(app=app, driver=DRIVER + "import time; time.sleep(30)")

    def test_timeout_reaps_both_processes(self):
        with self.assertRaises(TimeoutError):
            self.launch(driver=DRIVER + "import time; time.sleep(30)", timeout=1)
        self.assertTrue((self.root / "driver.pid").exists())

    def test_service_discovery_has_a_deadline(self):
        with self.assertRaises(TimeoutError):
            self.launch(app="import time; time.sleep(30)", timeout=0.2)
        self.assertFalse((self.root / "driver.pid").exists())
