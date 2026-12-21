"""Unit tests for the prebuilt E2E lane proxy and runner helpers."""

from __future__ import annotations

import json
from pathlib import Path
import socket
import sys
import tempfile
import threading
import unittest
from urllib.request import urlopen

sys.path.insert(0, str(Path(__file__).resolve().parent))

from e2e_fast_runner import (
    RUST_CASES,
    SCENARIOS,
    _cached_profile_app,
    compute_build_key,
    compute_source_fingerprint,
    flavor_override_guard,
    should_skip_prebuilt_build,
    sync_flavor_override,
    validate_proxy_eligibility,
    write_build_stamp,
)
from e2e_lane_proxy import LanePorts, LaneProxy


def _start_echo_server(prefix: bytes) -> tuple[socket.socket, int, threading.Thread]:
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.bind(("127.0.0.1", 0))
    srv.listen(8)
    port = srv.getsockname()[1]

    def serve() -> None:
        while True:
            try:
                conn, _ = srv.accept()
            except OSError:
                break
            with conn:
                data = conn.recv(4096)
                conn.sendall(prefix + data)

    thread = threading.Thread(target=serve, daemon=True)
    thread.start()
    return srv, port, thread


class LaneProxyTest(unittest.TestCase):
    def test_lane_ports_are_deterministic_and_non_overlapping(self) -> None:
        p0 = LanePorts.for_lane(0)
        p1 = LanePorts.for_lane(1)
        all_ports = {
            p0.lwd_port,
            p0.rpc_port,
            p0.control_port,
            p0.driver_port,
            p1.lwd_port,
            p1.rpc_port,
            p1.control_port,
            p1.driver_port,
        }
        self.assertEqual(len(all_ports), 8)

    def test_dynamic_retarget_and_control_config(self) -> None:
        s1, port1, _ = _start_echo_server(b"zakura:")
        s2, port2, _ = _start_echo_server(b"zebra:")
        try:
            ports = LanePorts(lane=0, lwd_port=0, rpc_port=0, control_port=0, driver_port=0)
            with LaneProxy(ports) as proxy:
                proxy.configure_run(
                    scenario="flutter.macos.multi-account-send",
                    backend="zakura",
                    lwd_upstream_port=port1,
                    rpc_upstream_port=port1,
                    nu63_height=2,
                    birthday_height=2,
                )
                with socket.create_connection(("127.0.0.1", proxy.ports.lwd_port), timeout=5) as c:
                    c.sendall(b"ping")
                    self.assertEqual(c.recv(64), b"zakura:ping")

                with urlopen(f"{proxy.ports.control_url}/config", timeout=5) as resp:
                    cfg = json.loads(resp.read())
                self.assertEqual(cfg["backend"], "zakura")
                self.assertEqual(cfg["nu63_height"], 2)
                self.assertEqual(cfg["lightwalletd_url"], proxy.ports.lwd_url)

                # Retarget the exact same fixed proxy ports to Zebra + NU8 heights without restarting proxy.
                proxy.configure_run(
                    scenario="flutter.macos.import-sync",
                    backend="zebra",
                    lwd_upstream_port=port2,
                    rpc_upstream_port=port2,
                    nu63_height=500,
                    nu7_height=500,
                    nu8_height=500,
                    pq_height=500,
                    birthday_height=2,
                )
                with socket.create_connection(("127.0.0.1", proxy.ports.rpc_port), timeout=5) as c:
                    c.sendall(b"ping")
                    self.assertEqual(c.recv(64), b"zebra:ping")

                with urlopen(f"{proxy.ports.control_url}/config", timeout=5) as resp:
                    cfg2 = json.loads(resp.read())
                self.assertEqual(cfg2["backend"], "zebra")
                self.assertEqual(cfg2["nu63_height"], 500)
                self.assertEqual(cfg2["nu7_height"], 500)
                self.assertEqual(cfg2["nu8_height"], 500)
                self.assertEqual(cfg2["pq_height"], 500)
                self.assertEqual(cfg2["scenario"], "flutter.macos.import-sync")
        finally:
            s1.close()
            s2.close()


class RunnerHelpersTest(unittest.TestCase):
    def test_sync_flavor_override_preserves_mtime_when_unchanged(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "FlavorOverrides.xcconfig"
            sync_flavor_override(path, "com.keplr.vizor.e2e.lane0")
            mtime1 = path.stat().st_mtime_ns
            sync_flavor_override(path, "com.keplr.vizor.e2e.lane0")
            mtime2 = path.stat().st_mtime_ns
            self.assertEqual(mtime1, mtime2)

    def test_flavor_override_guard_restores_or_cleans_up(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "FlavorOverrides.xcconfig"
            with flavor_override_guard(path, "com.keplr.vizor.e2e.lane0"):
                self.assertTrue(path.exists())
                self.assertIn("lane0", path.read_text())
            self.assertFalse(path.exists())

            path.write_text("PRODUCT_BUNDLE_IDENTIFIER = custom.id\n")
            with flavor_override_guard(path, "com.keplr.vizor.e2e.lane1"):
                self.assertIn("lane1", path.read_text())
            self.assertEqual(path.read_text(), "PRODUCT_BUNDLE_IDENTIFIER = custom.id\n")

    def test_build_stamp_caching_and_invalidation(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            app = Path(tmp) / "Vizor.app"
            app.mkdir()
            stamp = Path(tmp) / ".e2e_prebuilt_stamp.json"
            key1 = compute_build_key(target="a.dart", bundle_id="id0", defines=["A=1", "B=2"])
            key2 = compute_build_key(target="a.dart", bundle_id="id0", defines=["B=2", "A=1"])
            key3 = compute_build_key(target="a.dart", bundle_id="id1", defines=["A=1", "B=2"])
            self.assertEqual(key1, key2)
            self.assertNotEqual(key1, key3)

            self.assertFalse(
                should_skip_prebuilt_build(
                    app_path=app, stamp_path=stamp, build_key=key1, force_build=False, skip_build=False
                )
            )
            write_build_stamp(stamp, key1, target="a.dart", bundle_id="id0")
            self.assertTrue(
                should_skip_prebuilt_build(
                    app_path=app, stamp_path=stamp, build_key=key1, force_build=False, skip_build=False
                )
            )
            self.assertFalse(
                should_skip_prebuilt_build(
                    app_path=app, stamp_path=stamp, build_key=key3, force_build=False, skip_build=False
                )
            )
            self.assertFalse(
                should_skip_prebuilt_build(
                    app_path=app, stamp_path=stamp, build_key=key1, force_build=True, skip_build=False
                )
            )

    def test_proxy_rejects_preset_and_fallback_scenarios(self) -> None:
        validate_proxy_eligibility("flutter.macos.multi-account-send")
        validate_proxy_eligibility("flutter.macos.import-sync")
        validate_proxy_eligibility(
            "flutter.macos.fallback-endpoint", build_profile="no_lwd_override"
        )
        validate_proxy_eligibility(
            "flutter.ios.fallback-endpoint", build_profile="no_lwd_override"
        )
        with self.assertRaises(ValueError):
            validate_proxy_eligibility("flutter.macos.regtest.fallback-endpoint")
        with self.assertRaises(ValueError):
            validate_proxy_eligibility("flutter.ios.fallback-endpoint")
        with self.assertRaises(ValueError):
            validate_proxy_eligibility("flutter.macos.regtest.preset-endpoint")

    def test_cached_app_preserves_flutter_expected_basename(self) -> None:
        # Flutter's iOS simulator log stream matches processImagePath ENDSWITH
        # the .app bundle basename; renaming Runner.app breaks flutter drive.
        self.assertEqual(_cached_profile_app("ios", "default").name, "Runner.app")
        self.assertEqual(_cached_profile_app("ios", "no_lwd_override").name, "Runner.app")
        self.assertEqual(_cached_profile_app("macos", "default").name, "Vizor.app")
        self.assertEqual(_cached_profile_app("macos", "no_lwd_override").name, "Vizor.app")
        self.assertNotEqual(
            _cached_profile_app("ios", "default"),
            _cached_profile_app("ios", "no_lwd_override"),
        )

    def test_scenario_registry_covers_rust_macos_and_ios(self) -> None:
        macos = [k for k in SCENARIOS if k.startswith("flutter.macos.")]
        ios = [k for k in SCENARIOS if k.startswith("flutter.ios.")]
        self.assertEqual(len(RUST_CASES), 13)
        self.assertEqual(len(macos), 17)
        self.assertEqual(len(ios), 8)
        for name, spec in SCENARIOS.items():
            expected_platform = "ios" if name.startswith("flutter.ios.") else "macos"
            self.assertEqual(spec.platform, expected_platform)

    def test_source_fingerprint_detects_dirty_edit_and_ignores_flavor_override(self) -> None:
        import subprocess

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            subprocess.run(["git", "init", "-q"], cwd=root, check=True)
            subprocess.run(["git", "config", "user.email", "test@example.com"], cwd=root, check=True)
            subprocess.run(["git", "config", "user.name", "Test"], cwd=root, check=True)
            (root / "lib").mkdir()
            (root / "macos/Runner/Configs").mkdir(parents=True)
            dart_file = root / "lib/app.dart"
            dart_file.write_text("void main() {}\n")
            subprocess.run(["git", "add", "."], cwd=root, check=True)
            subprocess.run(["git", "commit", "-q", "-m", "init"], cwd=root, check=True)

            fp1 = compute_source_fingerprint(root)
            (root / "macos/Runner/Configs/FlavorOverrides.xcconfig").write_text(
                "PRODUCT_BUNDLE_IDENTIFIER = com.keplr.vizor.e2e.lane0\n"
            )
            fp2 = compute_source_fingerprint(root)
            self.assertEqual(fp1, fp2)

            dart_file.write_text("void main() { print('changed'); }\n")
            fp3 = compute_source_fingerprint(root)
            self.assertNotEqual(fp1, fp3)


if __name__ == "__main__":
    unittest.main()
