"""Unit tests for the prebuilt E2E lane proxy and runner helpers."""

from __future__ import annotations

from contextlib import ExitStack, redirect_stderr, redirect_stdout
import io
import json
import os
import re
import runpy
import shutil
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import threading
import unittest
from unittest.mock import MagicMock, patch
from urllib.request import urlopen

sys.path.insert(0, str(Path(__file__).resolve().parent))

import e2e_build_cache as cache
import e2e_runner as runner
import regtest_chain
from e2e_runner import (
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
        self.assertEqual(len(RUST_CASES), 19)
        self.assertEqual(len(macos), 22)
        self.assertEqual(len(ios), 9)
        for name, spec in SCENARIOS.items():
            expected_platform = "ios" if name.startswith("flutter.ios.") else "macos"
            self.assertEqual(spec.platform, expected_platform)

    @patch.object(cache, "sdk_identity", return_value={"flutterVersion": "a", "dartSdkVersion": "b"})
    def test_source_fingerprint_detects_dirty_edit_and_ignores_flavor_override(self, sdk) -> None:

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
            for path in ("ios/Podfile", "macos/Podfile", "rust_builder/cargokit/build.dart",
                         "assets/sample.webp", "pubspec.yaml", "pubspec.lock",
                         "shaders/liquid_metal.frag", "shaders/vault_orb.frag",
                         ".cargo/config.toml", "rust/cargokit.yaml"):
                with self.subTest(path=path):
                    file = root / path
                    file.parent.mkdir(parents=True, exist_ok=True)
                    file.write_text("A")
                    ios = compute_source_fingerprint(root, "ios")
                    macos = compute_source_fingerprint(root, "macos")
                    original_mtime = file.stat().st_mtime_ns
                    file.write_text("B")
                    os.utime(file, ns=(original_mtime, original_mtime))
                    self.assertEqual(ios == compute_source_fingerprint(root, "ios"), path.startswith("macos/"))
                    self.assertEqual(macos == compute_source_fingerprint(root, "macos"), path.startswith("ios/"))
            for field in ("flutterVersion", "dartSdkVersion", "rustc", "cargo", "xcode", "sdk", "cocoapods", "hostArch"):
                prior = compute_source_fingerprint(root)
                sdk.return_value[field] = "updated"
                self.assertNotEqual(prior, compute_source_fingerprint(root))

    @patch.object(cache, "sdk_identity", return_value={"flutterVersion": "a"})
    def test_native_inputs_invalidate_only_relevant_builds(self, _sdk):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            subprocess.run(["git", "init", "-q"], cwd=root, check=True)
            subprocess.run(["git", "-c", "user.name=Test", "-c", "user.email=test@example.com",
                            "commit", "-q", "--allow-empty", "-m", "init"], cwd=root, check=True)

            for platform in ("macos", "ios"):
                before = compute_source_fingerprint(root, platform)
                for key in ("RUSTFLAGS", "CARGO_ENCODED_RUSTFLAGS", "VIZOR_RUST_TOOLCHAIN",
                            "CARGO_PROFILE_DEV_OPT_LEVEL", "DEVELOPER_DIR", "SDKROOT", "ARCHS",
                            "IPHONEOS_DEPLOYMENT_TARGET" if platform == "ios" else "MACOSX_DEPLOYMENT_TARGET"):
                    with self.subTest(platform=platform, key=key), patch.dict(os.environ, {key: "changed"}):
                        self.assertNotEqual(before, compute_source_fingerprint(root, platform))
                other_target = "MACOSX_DEPLOYMENT_TARGET" if platform == "ios" else "IPHONEOS_DEPLOYMENT_TARGET"
                with patch.dict(os.environ, {other_target: "changed", "CARGO_BUILD_JOBS": "8",
                                             "VIZOR_E2E_LWD_PORT": "23456", "CARGO_TARGET_DIR": "/tmp/build"}):
                    self.assertEqual(before, compute_source_fingerprint(root, platform))

    def test_sdk_identity_uses_cargokit_toolchain_and_target_sdk(self):
        flutter = json.dumps(dict(flutterVersion="f", frameworkRevision="r",
                                  engineRevision="e", dartSdkVersion="d"))

        def version(cmd, **kwargs):
            return flutter if cmd[0] == "fvm" else " ".join(cmd)

        with patch.object(subprocess, "check_output", side_effect=version), patch.dict(os.environ, {
            "RUSTUP_TOOLCHAIN": "nightly", "VIZOR_RUST_TOOLCHAIN": "",
        }):
            mac = cache.sdk_identity(runner.ROOT, "macos")
            self.assertEqual(mac["rustc"], "rustup run stable rustc -vV")
            self.assertEqual(mac["xcode"], "xcodebuild -version")
            self.assertEqual(mac["sdk"], "xcrun --sdk macosx --show-sdk-build-version")
            os.environ["VIZOR_RUST_TOOLCHAIN"] = "1.97.1"
            ios = cache.sdk_identity(runner.ROOT, "ios")
            self.assertEqual(ios["rustc"], "rustup run 1.97.1 rustc -vV")
            self.assertEqual(ios["sdk"], "xcrun --sdk iphonesimulator --show-sdk-build-version")

    def test_missing_tool_cannot_reuse_an_unverified_bundle(self):
        with patch.object(cache, "sdk_identity", side_effect=FileNotFoundError("rustup")), \
                redirect_stderr(io.StringIO()):
            first = compute_source_fingerprint(runner.ROOT)
            self.assertNotEqual(first, compute_source_fingerprint(runner.ROOT))

    def test_skip_build_requires_valid_matching_stamp(self):
        with tempfile.TemporaryDirectory() as tmp:
            app = Path(tmp) / "Runner.app"
            app.mkdir()
            stamp = app.parent / "stamp.json"
            for content in (None, "{", "null", '{"build_key":"other"}'):
                if content is not None:
                    stamp.write_text(content)
                with self.assertRaisesRegex(ValueError, "matching build stamp"):
                    should_skip_prebuilt_build(
                        app_path=app, stamp_path=stamp, build_key="k",
                        force_build=False, skip_build=True,
                    )

    def test_failed_publish_keeps_previous_bundle_and_stamp_together(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(cache, "ROOT", Path(tmp)):
            src = Path(tmp) / "Vizor.app"
            src.mkdir()
            binary = src / "app"
            binary.write_text("v1")
            app = _cached_profile_app("macos", "default", "key")
            self.assertNotEqual(app, _cached_profile_app("macos", "default", "other"))
            def publish():
                return cache.publish_bundle(src, app, "key", target="suite.dart", bundle_id="lane1")

            first = publish()
            binary.write_text("v2")
            with patch.object(cache, "write_build_stamp", side_effect=OSError("disk full")):
                with self.assertRaisesRegex(OSError, "disk full"):
                    publish()
            self.assertTrue(app.samefile(first))
            self.assertEqual((app / "app").read_text(), "v1")
            self.assertEqual(json.loads((app.parent / "stamp.json").read_text())["build_key"], "key")
            second = publish()
            self.assertTrue(app.samefile(second))
            self.assertEqual((app / "app").read_text(), "v2")
            self.assertEqual((first / "app").read_text(), "v1")

    def test_flutter_dispatch_exactly_matches_phases(self):
        for platform, target in (("macos", runner.SUITE_TARGET), ("ios", runner.IOS_SUITE_TARGET)):
            expected = []
            for spec in SCENARIOS.values():
                if spec.platform == platform:
                    expected.extend([step.scenario_id for step in spec.steps] or [spec.name])
            source = (runner.ROOT / target).read_text()
            actual = re.findall(r"case ['\"]([^'\"]+)['\"]:", source)
            self.assertCountEqual(actual, expected)
            self.assertEqual(len(set(expected)), len(expected))



class BackendContractTest(unittest.TestCase):
    def test_wrapper_selection_and_backend_override(self):
        scripts = runner.ROOT / "scripts/e2e"
        with tempfile.TemporaryDirectory() as tmp:
            interpreter = Path(tmp) / "python3"
            interpreter.write_text('#!/bin/bash\nprintf "%s\\n" "$@"\n')
            interpreter.chmod(0o755)
            env = dict(os.environ, PATH=f"{tmp}:{os.environ['PATH']}")
            env.pop("E2E_BACKENDS", None)
            for platform, prefix in (("macos", "flutter-macos-regtest-"),
                                     ("ios", "flutter-ios-regtest-mobile-")):
                expected = {}
                for key in SCENARIOS:
                    if not key.startswith(f"flutter.{platform}."):
                        continue
                    name = key.split(".")[-1]
                    if name == "payment-link-restart":
                        name = "payment-link"
                    elif name in ("gift-card-competition", "gift-card-response-loss"):
                        name = "gift-card-outcomes"
                    expected.setdefault(name, []).append(key)
                expected["full"] = [f"flutter.{platform}"]
                for name, keys in expected.items():
                    wrapper = scripts / f"{prefix}{name}.sh"
                    result = subprocess.check_output([wrapper, "--quiet"], env=env, text=True)
                    self.assertEqual(result.splitlines(), [
                        "scripts/e2e/e2e_runner.py", "--backends", "zakura", *keys, "--quiet",
                    ])
            env["E2E_BACKENDS"] = "zebra,zakura"
            rust = subprocess.check_output([runner.ROOT / "run-regtest-rust-tests.sh"], env=env, text=True)
            self.assertEqual(rust.splitlines()[-2:], ["zebra,zakura", "rust"])

    def test_screenshot_tools_fund_private_chain_and_pass_mobile_defines(self):
        entry = runpy.run_path(str(runner.ROOT / "scripts/e2e/screenshot-driver.py"))["main"]
        for tour, filename in (("screenshot-tour", "screenshot_tour"),
                               ("send-screenshots", "send_screenshot")):
            with ExitStack() as stack:
                root = Path(stack.enter_context(tempfile.TemporaryDirectory()))
                stack.enter_context(patch.object(sys, "argv", [
                    "screenshot-driver.py", tour, "--backends", "zebra", "--port", "0",
                    "--udid", "test-sim", "--quiet",
                ]))
                stack.enter_context(patch.dict(os.environ, E2E_SCREENSHOT_DIR=str(root),
                                              E2E_CONFIRMING_BLOCKS="10"))
                command = stack.enter_context(patch.object(subprocess, "run"))
                chain = MagicMock()
                chain.return_value.__enter__.return_value = regtest_chain.Zebra.schedule.environment()
                driver = MagicMock()
                driver.return_value.lwd_port = "23456"
                stack.enter_context(patch.dict(entry.__globals__, {
                    "ROOT": root, "chain": chain, "DualBackendFunder": driver,
                    "build_funder": lambda **kwargs: ("mock-funder", 0),
                }))
                entry()
                self.assertIs(chain.call_args.args[0], regtest_chain.Zebra)
                chain.return_value.__exit__.assert_called_once()
                driver.return_value.fund_confirmed_zatoshi.assert_called_once_with(
                    runner.SCENARIOS["flutter.ios.payment-link-round-trip"].payments[0][0],
                    125_000_000, 10,
                )
                args = command.call_args.args[0]
                self.assertIn(f"integration_test/regtest_mobile_{filename}_test.dart", args)
                for define in ("VIZOR_FORM_FACTOR=mobile", "ZCASH_DEFAULT_NETWORK=regtest",
                               "ZCASH_E2E_LIGHTWALLETD_URL=http://127.0.0.1:23456",
                               "ZCASH_REGTEST_IRONWOOD_ACTIVATION_HEIGHT=500",
                               "ZCASH_REGTEST_NU7_ACTIVATION_HEIGHT=1000"):
                    self.assertIn(f"--dart-define={define}", args)

    def test_all_ignored_rust_cases_registered(self):
        for target in {target for target, _ in RUST_CASES.values()}:
            source = (runner.ROOT / "rust/tests" / f"{target}.rs").read_text()
            tests = re.findall(r"#\[ignore[^\n]*\]\s*fn (\w+)\(", source)
            self.assertCountEqual(tests, [name for t, name in RUST_CASES.values() if t == target])

    def test_reject_unrelated_expiry_and_reorg(self):
        driver = regtest_chain.DualBackendFunder({
            "VIZOR_E2E_BACKEND": "zakura", "VIZOR_E2E_RPC_PORT": "1", "VIZOR_E2E_LWD_PORT": "2",
        }, "funder")
        with patch.object(driver, "_empty_branch") as mine:
            with self.assertRaises(ValueError):
                driver.mine_to_expiry("wrong", 125)
            with patch.object(regtest_chain, "rpc", side_effect=[105, {"tx": ["miner", "a" * 64]}]):
                with self.assertRaisesRegex(ValueError, "do not match"):
                    driver.replace_claim_branch(100, ["b" * 64])
            mine.assert_not_called()

    def test_activation_validation(self):
        schedule = regtest_chain.ActivationSchedule
        for args in ((500, 499), (500, 1000, 999, 1200), (500, 1000, 1100, 1099),
                     (500, 1000, 1200), (500, 1000, 1200, 2**32)):
            with self.assertRaises(ValueError):
                schedule(*args)
        for backend in regtest_chain.BACKENDS:
            with self.assertRaisesRegex(ValueError, "NU8/PQ"):
                schedule(500, 1000, 1000, 1000).validate_backend(backend)
        with self.assertRaises(ValueError):
            schedule(500).validate_backend("zebra")
        with self.assertRaises(ValueError):
            schedule(2, 500).validate_backend("zakura")

    def test_zebra_node_schedule_and_clean_parent_environment(self):
        dirty = dict.fromkeys(regtest_chain.Zebra.schedule.environment(), "123")
        with patch.dict(os.environ, dirty), tempfile.TemporaryDirectory() as tmp:
            env = runner._base_env(False)
            self.assertTrue(dirty.keys().isdisjoint(env))
            regtest_chain.Zebra.start(lambda *args: None, env, Path(tmp))
            pinned = regtest_chain.ActivationSchedule.from_node(Path(tmp) / "zebrad.toml")
            self.assertEqual(pinned, regtest_chain.ActivationSchedule(500, 1000))
            self.assertEqual(regtest_chain.Zakura.schedule, regtest_chain.ActivationSchedule(2))

    @unittest.skipUnless(shutil.which("docker"), "Docker CLI required to render Compose files")
    def test_compose_paths_and_overlays(self):
        root = runner.ROOT
        configs = root / "docker/regtest"
        self.assertEqual({path.name for path in configs.iterdir()},
                         {"compose.zakura.yml", "compose.zebra.yml", "zakura.toml"})
        for name, service, sources in (
            ("zebra", "zebra", [".nu7-regtest/zebrad.toml", "scripts/nu7-regtest/lightwalletd-zcash.conf"]),
            ("zakura", "zakura", ["docker/regtest/zakura.toml"]),
        ):
            with self.subTest(name=name):
                cmd = ["docker", "compose"]
                cmd.extend(["-f", configs / f"compose.{name}.yml", "config", "--format", "json"])
                env = os.environ.copy()
                env.pop("NU7_REGTEST_ZEBRA_CONFIG", None)
                env.pop("ZAKURA_REGTEST_CONFIG", None)
                env.pop("ZAKURA_REGTEST_LIGHTWALLETD_PORT", None)
                services = json.loads(subprocess.check_output(cmd, env=env))["services"]
                self.assertEqual(set(services), {service, "lightwalletd"})
                mounts = {Path(v["source"]) for svc in services.values()
                          for v in svc.get("volumes", []) if v["type"] == "bind"}
                for source in sources:
                    self.assertIn(root / source, mounts)
                if name == "zakura":
                    override = root / ".regtest-logs/private/zakura.toml"
                    env.update(ZAKURA_REGTEST_CONFIG=str(override), ZAKURA_REGTEST_LIGHTWALLETD_PORT="43210")
                    services = json.loads(subprocess.check_output(cmd, env=env))["services"]
                    mount = services["zakura"]["volumes"][0]
                    self.assertEqual(Path(mount["source"]), override)
                    self.assertTrue(mount["read_only"])
                    port = services["lightwalletd"]["ports"][0]
                    self.assertEqual((port["host_ip"], str(port["published"])), ("127.0.0.1", "43210"))


class SuiteResultTest(unittest.TestCase):
    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        root = Path(stack.enter_context(tempfile.TemporaryDirectory()))
        self.report = root / "reports" / "result.json"
        stack.enter_context(redirect_stdout(io.StringIO()))
        stack.enter_context(redirect_stderr(io.StringIO()))

        def stub(name, **kwargs):
            return stack.enter_context(patch.object(runner, name, **kwargs))

        stub("ROOT", new=root)
        stub("FLAVOR_OVERRIDES_PATH", new=root / "FlavorOverrides.xcconfig")
        stub("ensure_pub_ready", return_value=0)
        stub("build_funder", return_value=("mock-funder", 0))
        self.build_rust = stub("build_rust_test_binaries", return_value=(
            {target: target for target, _ in RUST_CASES.values()}, 0
        ))
        self.build_app = stub("build_prebuilt_app", return_value={
            "app_path": str(root / "Vizor.app"), "build_s": 0,
            "skipped": True, "relinked_rust": False,
        })
        self.proxy = stub("LaneProxy").return_value.__enter__.return_value
        stub("DualBackendFunder")
        stub("read_sccache_stats", return_value={})
        stub("fund_payments")
        self.chain = stub("chain")
        self.chain.return_value.__enter__.return_value = {
            **regtest_chain.Zakura.schedule.environment(), "VIZOR_E2E_LWD_PORT": "1", "VIZOR_E2E_RPC_PORT": "2"
        }
        self.command = stub("run_logged_command", return_value=(0.1, "ok"))

    def invoke(self, *args):
        code = runner.main(["--report-json", str(self.report), *args])
        return code, json.loads(self.report.read_text())

    def test_continue_runs_next_backend_but_returns_failure_in_every_mode(self):
        for mode, scenario in (
            ("prebuilt", "flutter.macos.multi-account-send"),
            ("legacy", "flutter.macos.multi-account-send"),
            ("prebuilt", "rust.receive.sync"),
        ):
            with self.subTest(mode=mode, scenario=scenario):
                self.command.side_effect = [RuntimeError("first failed"), (0.1, "ok")]
                code, report = self.invoke(
                    "--mode", mode, "--continue-on-error", "--backends", "zakura,zebra", scenario
                )
                self.assertEqual(code, 1)
                first, second = report["cases"]
                self.assertEqual(first["status"], "failed")
                self.assertEqual(first["error"], "first failed")
                self.assertEqual(second["status"], "passed")
                self.assertNotEqual(first["compose_project"], second["compose_project"])

    def test_continue_on_error_recovers_from_chain_setup_timeout(self):
        endpoints = {
            **regtest_chain.Zakura.schedule.environment(),
            "VIZOR_E2E_LWD_PORT": "1",
            "VIZOR_E2E_RPC_PORT": "2",
        }
        for mode, scenario in (
            ("prebuilt", "flutter.macos.multi-account-send"),
            ("legacy", "flutter.macos.multi-account-send"),
            ("prebuilt", "rust.receive.sync"),
        ):
            with self.subTest(mode=mode, scenario=scenario):
                self.chain.return_value.__enter__.side_effect = [
                    TimeoutError("node readiness timeout"),
                    endpoints,
                ]
                code, report = self.invoke(
                    "--mode", mode, "--continue-on-error", "--backends", "zakura,zebra", scenario
                )
                self.assertEqual(code, 1)
                first, second = report["cases"]
                self.assertEqual(first["status"], "timed_out")
                self.assertEqual(first["error"], "node readiness timeout")
                self.assertEqual(second["status"], "passed")
                self.assertNotEqual(first["compose_project"], second["compose_project"])

    def test_continued_rust_failure_survives_passing_flutter_section(self):
        self.command.side_effect = [subprocess.TimeoutExpired("test", 1), (0.1, "ok")]
        code, report = self.invoke(
            "--continue-on-error", "rust.receive.sync", "flutter.macos.multi-account-send"
        )
        self.assertEqual(code, 1)
        rust, flutter = report["suites"]
        self.assertEqual(rust["cases"][0]["status"], "timed_out")
        self.assertEqual(flutter["cases"][0]["status"], "passed")

    def test_timeout_preserves_completed_cases_and_stops_by_default(self):
        self.command.side_effect = [(0.1, "ok"), subprocess.TimeoutExpired("test", 1)]
        code, report = self.invoke("rust.receive.sync", "rust.send.basic", "rust.send.second-account")
        self.assertEqual(code, 1)
        self.assertEqual([c["status"] for c in report["cases"]], ["passed", "timed_out"])
        self.assertIn("case_total_s", report["cases"][1]["timings"])
        self.assertEqual(self.chain.return_value.__exit__.call_count, 2)

    def test_interrupt_stops_even_when_continuing_and_preserves_both_sections(self):
        self.command.side_effect = [(0.1, "ok"), KeyboardInterrupt()]
        code, report = self.invoke(
            "--continue-on-error", "rust.receive.sync", "flutter.macos.multi-account-send",
            "flutter.macos.import-sync",
        )
        self.assertEqual(code, 130)
        rust, flutter = report["suites"]
        self.assertEqual(rust["cases"][0]["status"], "passed")
        self.assertEqual(flutter["cases"][0]["status"], "interrupted")
        self.assertEqual(self.command.call_count, 2)

    def test_build_failure_preserves_previous_suite(self):
        self.build_app.side_effect = RuntimeError("build failed")
        code, report = self.invoke("rust.receive.sync", "flutter.macos.multi-account-send")
        self.assertEqual(code, 1)
        rust, flutter = report["suites"]
        self.assertEqual(rust["cases"][0]["status"], "passed")
        self.assertEqual(flutter["error"], "build failed")
        self.assertEqual(flutter["cases"], [])

    def test_gift_options_reach_prebuilt_app_and_custom_simulator(self):
        with patch.dict(os.environ, SIMULATOR_UDID="test-udid"), patch.object(
            runner, "dedicated_ios_simulator"
        ) as simulator:
            code, _ = self.invoke("flutter.ios.payment-link-round-trip",
                                  "--dart-define=GIFT_CARD_E2E_AMOUNT_MODE=usd-max")
        self.assertEqual(code, 0)
        simulator.assert_called_once_with(lane=0, explicit_udid="test-udid")
        self.assertEqual(self.build_app.call_args.kwargs["gift_amount"], "GIFT_CARD_E2E_AMOUNT_MODE=usd-max")

    def test_legacy_rejects_unsupported_cases_before_any_build(self):
        for case in ("flutter.ios.create-sync", "flutter.macos.payment-link-restart",
                     "flutter.macos.fallback-endpoint", "flutter.macos.shield-transparent"):
            with self.assertRaises(SystemExit) as caught:
                self.invoke("--mode", "legacy", "rust.receive.sync", case)
            self.assertEqual(caught.exception.code, 2)
        self.build_rust.assert_not_called()
        self.chain.assert_not_called()

    def test_zebra_schedule_forwarded_to_both_consumers(self):
        schedule = regtest_chain.Zebra.schedule.environment()
        self.chain.return_value.__enter__.return_value.update(schedule)
        with patch.dict(os.environ, dict.fromkeys(schedule, "123")):
            code, _ = self.invoke("--backends", "zebra", "rust.receive.sync", "flutter.macos.import-sync")
        self.assertEqual(code, 0)
        env = self.command.call_args_list[0].kwargs["env"]
        config = self.proxy.configure_run.call_args.kwargs
        for key, value in schedule.items():
            self.assertEqual(env[key], value)
            self.assertEqual(config[key.removeprefix("VIZOR_E2E_").lower() + "_height"], int(value))

    def test_empty_backends_rejected_before_build(self):
        for backends in ("", " , "):
            with self.assertRaises(SystemExit) as caught:
                self.invoke("--backends", backends, "rust")
            self.assertEqual(caught.exception.code, 2)
        self.build_rust.assert_not_called()

    def test_overlapping_groups_keep_first_occurrence_and_project_is_unique_per_run(self):
        args = ("--backends", "zakura,zakura", "rust.receive.sync", "rust", "rust.multi-account")
        code, report = self.invoke(*args)
        self.assertEqual(code, 0)
        self.assertEqual([c["scenario"] for c in report["cases"]],
                         list(dict.fromkeys(["rust.receive.sync", *RUST_CASES])))
        projects = [c["compose_project"] for c in report["cases"]]
        self.assertEqual(len(set(projects)), len(RUST_CASES))
        _, other = self.invoke("--lane", "1", "rust.receive.sync")
        self.assertNotIn(other["cases"][0]["compose_project"], projects)
        self.assertEqual(self.chain.call_args.kwargs["project"], other["cases"][0]["compose_project"])


class ComposeOwnershipTest(unittest.TestCase):
    project = "vizor-" + "a" * 32 + "-1"

    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        self.directory = Path(stack.enter_context(tempfile.TemporaryDirectory()))
        self.inspect = stack.enter_context(patch.object(subprocess, "check_output", return_value=""))
        self.run_compose = stack.enter_context(patch.object(subprocess, "run"))
        self.run_compose.return_value.stdout = "127.0.0.1:23456"
        stack.enter_context(patch.object(regtest_chain, "rpc", return_value=1))
        stack.enter_context(patch.object(regtest_chain, "wait_synced"))

    def chain(self):
        return regtest_chain.chain(regtest_chain.Zakura, self.directory, project=self.project)

    def commands(self):
        commands = [call.args[0] for call in self.run_compose.call_args_list]
        for cmd in commands:
            self.assertEqual(cmd[:4], ["docker", "compose", "-p", self.project])
        return [cmd[6:] for cmd in commands]

    def test_all_compose_operations_use_the_case_project(self):
        with self.chain():
            pass
        self.assertEqual([cmd[0] for cmd in self.commands()],
                         ["up", "port", "up", "port", "logs", "down"])
        self.assertEqual(self.commands()[-1], ["down", "--volumes"])

    def test_private_ironwood_schedule_bootstraps_both_backends_at_two(self):
        schedule = regtest_chain.ActivationSchedule(500, 520)
        upgrades = {"a": {"name": "NU6.3", "activationheight": 500},
                    "b": {"name": "NU7", "activationheight": 520}}
        for backend in regtest_chain.BACKENDS.values():
            with self.subTest(name=backend.name), patch.object(backend, "start"), patch.object(backend, "bootstrap") as boot:
                regtest_chain.rpc.side_effect = [0, {"upgrades": upgrades}, []]
                with regtest_chain.chain(backend, self.directory, project=self.project,
                                         ironwood_schedule=schedule) as endpoints:
                    self.assertEqual(endpoints["VIZOR_E2E_NU63"], "500")
                    self.assertEqual(endpoints["VIZOR_E2E_NU7"], "520")
                    regtest_chain.rpc.assert_called_with("23456", "generate", 2)
                boot.assert_not_called()

    def test_signer_schedule_rejects_mismatched_daemon_before_mining(self):
        regtest_chain.rpc.side_effect = [0, {"upgrades": {}}]
        with self.assertRaisesRegex(RuntimeError, "unexpected activation heights"):
            with regtest_chain.chain(regtest_chain.Zakura, self.directory, project=self.project,
                                     ironwood_schedule=regtest_chain.ActivationSchedule(500, 520)):
                self.fail("mismatched node reached the test")
        self.assertEqual(self.commands()[-1], ["down", "--volumes"])
        self.assertEqual(regtest_chain.rpc.call_count, 2)

    def test_zakura_config_is_private_and_fork_changes_only_coinbase(self):
        env = {"ZAKURA_REGTEST_CONFIG": "stale", "ZAKURA_REGTEST_LIGHTWALLETD_PORT": "43210"}
        node = regtest_chain.Zakura
        node.start(lambda *args: None, env, self.directory)
        self.assertEqual(env, {})
        for miner in (False, True):
            schedule = regtest_chain.ActivationSchedule(500, 1000)
            node.start(lambda *args: None, env, self.directory, schedule=schedule, miner_only=miner)
            config = Path(env["ZAKURA_REGTEST_CONFIG"])
            self.assertEqual(config.parent, self.directory.resolve())
            self.assertEqual(regtest_chain.ActivationSchedule.from_node(config), schedule)
            self.assertEqual(regtest_chain.MINER_ADDRESS in config.read_text(), not miner)
        self.assertEqual(node.schedule, regtest_chain.ActivationSchedule(2))
        for schedule in (regtest_chain.ActivationSchedule(2), regtest_chain.ActivationSchedule(499, 520),
                         regtest_chain.ActivationSchedule(500, 500)):
            with self.assertRaisesRegex(ValueError, "Orchard signer"):
                schedule.validate_backend("zakura", ironwood=True)

    def test_empty_branch_miner_never_bootstraps_or_starts_lightwalletd(self):
        with self.assertRaisesRegex(RuntimeError, "interrupted copy"):
            with regtest_chain.chain(regtest_chain.Zakura, self.directory,
                                     project=self.project, miner_only=True) as endpoints:
                self.assertEqual(endpoints, {"VIZOR_E2E_RPC_PORT": "23456"})
                raise RuntimeError("interrupted copy")
        self.assertEqual(self.commands(), [
            ["up", "-d", "zakura"], ["port", "zakura", "18232"],
            ["logs", "--no-color"], ["down", "--volumes"],
        ])

    def test_refuse_existing_resources_without_start_or_cleanup(self):
        for position in range(3):
            self.inspect.side_effect = [""] * position + ["foreign-id"]
            with self.assertRaisesRegex(RuntimeError, "already owns"):
                with self.chain():
                    self.fail("must not adopt existing resources")
            self.run_compose.assert_not_called()

    def test_start_failure_before_up_never_calls_down(self):
        with patch.object(regtest_chain.Zakura, "start", side_effect=ValueError("bad config")):
            with self.assertRaisesRegex(ValueError, "bad config"):
                with self.chain():
                    self.fail("must not start")
        self.run_compose.assert_not_called()

    def test_teardown_failure_cannot_hide_interrupt(self):
        def run(command, **kwargs):
            if command[6] == "down":
                raise subprocess.CalledProcessError(1, command)
            return subprocess.CompletedProcess(command, 0, stdout="127.0.0.1:23456")

        self.run_compose.side_effect = run
        with redirect_stderr(io.StringIO()) as errors:
            with self.assertRaises(KeyboardInterrupt):
                with self.chain():
                    raise KeyboardInterrupt()
        self.assertIn(self.project, errors.getvalue())
        with self.assertRaises(subprocess.CalledProcessError):
            with self.chain():
                pass

    def test_partial_up_failure_still_cleans_only_this_project(self):
        self.run_compose.side_effect = [
            subprocess.CalledProcessError(1, "up"),
            subprocess.CompletedProcess(["logs"], 0),
            subprocess.CompletedProcess(["down"], 0),
        ]
        with self.assertRaises(subprocess.CalledProcessError):
            with self.chain():
                self.fail("must not yield endpoints")
        self.assertEqual(self.commands(), [
            ["up", "-d", "zakura"], ["logs", "--no-color"], ["down", "--volumes"]
        ])


if __name__ == "__main__":
    unittest.main()
