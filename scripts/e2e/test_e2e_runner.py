"""Unit tests for the prebuilt E2E lane proxy and runner helpers."""

from __future__ import annotations

from contextlib import ExitStack, redirect_stderr, redirect_stdout
import io
import json
import os
import plistlib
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
    run_logged_command,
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
    def test_macos_drive_uses_source_times_even_when_output_is_buffered(self):
        output = (
            "flutter: [regtest-drive] appMain us=1798010002200000\r\n"
            "[regtest-drive] driverMain us=1798010002000000\n"
            "flutter: [regtest-drive] tearDownAll us=1798010006000000\n"
            "[regtest-drive] driverResult us=1798010006150125\n"
            "[regtest-drive] driverResult us=1798010006300000 private\n"
        )
        result = runner._drive_intervals(output, 1798010000000000, 6.5)
        self.assertEqual(result, {
            "launch_to_driver_ms": 2000, "driver_to_app_ms": 200, "app_ms": 3800,
            "teardown_to_result_ms": 150.125, "result_to_exit_ms": 349.875,
        })
        self.assertEqual(sum(result.values()), 6500)

    def test_macos_drive_rejects_ambiguous_markers_and_never_fills_gaps(self):
        start = 1798010000000000
        driver = "[regtest-drive] driverMain us=1798010001000000\n"
        app = "flutter: [regtest-drive] appMain us=1798010002000000\n"
        self.assertEqual(runner._drive_intervals("", start, 10), {})
        self.assertEqual(runner._drive_intervals(app, start, 10), {})
        self.assertEqual(runner._drive_intervals(driver + driver, start, 10), {})
        self.assertEqual(runner._drive_intervals(driver + app, start, 1.5), {})
        self.assertEqual(runner._drive_intervals(driver, start + 2000000, None), {})

    def test_flutter_step_names_match_the_dart_enum(self):
        source = (runner.ROOT / "integration_test/support/regtest_progress.dart").read_text()
        steps = source.split("enum RegtestStep {", 1)[1].split("}", 1)[0]
        self.assertEqual({s.strip() for s in steps.split(",") if s.strip()}, runner._FLUTTER_STEPS)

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

    def test_native_arch_override_is_scoped_to_ios_prebuilds(self):
        with ExitStack() as stack:
            stack.enter_context(patch.dict(os.environ))
            os.environ.pop("XCODE_XCCONFIG_FILE", None)
            stack.enter_context(patch.object(runner, "compute_source_fingerprint", return_value="source"))
            stack.enter_context(patch.object(runner, "read_sccache_stats", return_value={}))
            stack.enter_context(patch.object(runner, "publish_bundle"))
            build = stack.enter_context(patch.object(runner, "run_logged_command", return_value=(1.0, "")))

            def build_env(platform, profile="default"):
                runner.build_prebuilt_app(
                    platform=platform, ports=LanePorts.for_lane(0), bundle_id="test",
                    build_profile=profile, quiet=True, force_build=True, skip_build=False,
                    log_dir=runner.ROOT,
                )
                return build.call_args.kwargs["env"]

            for profile in ("default", "no_lwd_override"):
                env = build_env("ios", profile)
                self.assertIn("--simulator", build.call_args.args[0])
                self.assertIn("--dart-define=VIZOR_FORM_FACTOR=mobile", build.call_args.args[0])
                path = Path(env["XCODE_XCCONFIG_FILE"])
                self.assertEqual(path, runner.ROOT / "ios/Flutter/E2ESimulator.xcconfig")
                self.assertIn("ARCHS[sdk=iphonesimulator*][config=Debug] = $(NATIVE_ARCH_ACTUAL)",
                              path.read_text())
            self.assertNotIn("XCODE_XCCONFIG_FILE", os.environ)
            self.assertNotIn("XCODE_XCCONFIG_FILE", build_env("macos"))
            os.environ["XCODE_XCCONFIG_FILE"] = "/custom.xcconfig"
            self.assertEqual(build_env("ios")["XCODE_XCCONFIG_FILE"], "/custom.xcconfig")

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
        self.assertEqual(len(RUST_CASES), 21)
        self.assertEqual(len(macos), 23)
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
            for path in ("ios/Podfile", "ios/Flutter/E2ESimulator.xcconfig", "macos/Podfile",
                         "rust_builder/cargokit/build.dart",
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

            config = root / "custom.xcconfig"
            ios = compute_source_fingerprint(root, "ios")
            macos = compute_source_fingerprint(root, "macos")
            with patch.dict(os.environ, {"XCODE_XCCONFIG_FILE": str(config)}):
                config.write_text("ARCHS = arm64\n")
                arm = compute_source_fingerprint(root, "ios")
                self.assertNotEqual(ios, arm)
                config.write_text("ARCHS = x86_64\n")
                self.assertNotEqual(arm, compute_source_fingerprint(root, "ios"))
                self.assertEqual(macos, compute_source_fingerprint(root, "macos"))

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

    def test_vault_wrapper_forwards_only_the_requested_mode_and_cases(self):
        with tempfile.TemporaryDirectory() as tmp:
            interpreter = Path(tmp) / "python3"
            interpreter.write_text('#!/bin/bash\nprintf "%s\\n" "$@"\n')
            interpreter.chmod(0o755)
            env = dict(os.environ, PATH=f"{tmp}:{os.environ['PATH']}", E2E_BACKENDS="zebra")
            script = runner.ROOT / "scripts/vault-e2e/run.sh"
            base = ["scripts/e2e/e2e_runner.py", "--backends", "zebra", "--vault-mode"]
            cli = subprocess.check_output([script, "--vault-mode", "cli"], env=env, text=True)
            self.assertEqual(cli.splitlines(), [*base, "cli", "vault"])
            tree = Path(tmp) / "Vault checkout"
            tree.mkdir()
            gui = subprocess.check_output([
                script, "--local-vault", tree, "--vault-mode", "gui", "--", "vault.tex", "vault.bonsai"
            ], env=env, text=True)
            self.assertEqual(gui.splitlines(), [
                *base, "gui", "--local-vault", str(tree.resolve()), "vault.tex", "vault.bonsai"
            ])

    def test_vault_wrapper_rejects_ambiguous_lanes(self):
        script = runner.ROOT / "scripts/vault-e2e/run.sh"
        for options in (["--legacy"], ["--ffi"], ["--flutter"], ["--png"], ["--", "rust"]):
            with self.subTest(options=options):
                result = subprocess.run([script, "--vault-mode", "gui", *options], capture_output=True)
                self.assertEqual(result.returncode, 2)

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
            registered = [name for t, name in RUST_CASES.values() if t == target]
            if target == "sapling_regtest_migration":
                # Both policies run the same test binary and entrypoint.
                self.assertEqual(registered, tests * 2)
            else:
                self.assertCountEqual(tests, registered)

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

    def test_sapling_fixture_pins_private_config_and_checks_actual_freeze(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)
            for freeze in (60, None):
                fixture = regtest_chain.SaplingZebra(40, freeze)
                env = dict(os.environ, SAPLING_REGTEST_ZEBRA_CONFIG="/stale",
                           SAPLING_REGTEST_FREEZE_HEIGHT="98", SAPLING_REGTEST_RPC_PORT="48332")
                start = MagicMock()
                fixture.start(start, env, directory)
                start.assert_called_once_with("zebra", "lightwalletd")
                self.assertEqual(env["SAPLING_REGTEST_RPC_PORT"], "0")
                self.assertEqual(env["SAPLING_REGTEST_LIGHTWALLETD_PORT"], "0")
                config = Path(env["SAPLING_REGTEST_ZEBRA_CONFIG"])
                self.assertEqual(config, directory.resolve() / "zebrad.toml")
                data = regtest_chain.tomllib.loads(config.read_text())
                heights = data["network"]["testnet_parameters"]["activation_heights"]
                self.assertEqual([heights[k] for k in ("NU6.3", "NU7", "NU8")], [2, 3, 40])
                policy = data.get("consensus", {}).get("shielded_pool_freeze_heights", {})
                self.assertEqual(policy.get("sapling"), freeze)
                info = {"upgrades": {n: {"name": n, "activationheight": h} for n, h in heights.items()}}
                if freeze:
                    info["shieldedPoolFreezes"] = {"sapling": {"height": freeze}}
                with patch.object(regtest_chain, "rpc", return_value=info) as rpc:
                    fixture.bootstrap(start, "1234")
                    rpc.assert_called_with("1234", "generate", 2)
                    info["shieldedPoolFreezes"] = {"sapling": {"height": 99}}
                    with self.assertRaisesRegex(RuntimeError, "Unexpected Sapling schedule"):
                        fixture.bootstrap(start, "1234")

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
                         {"compose.zakura.yml", "compose.zebra.yml", "compose.sapling.yml", "zakura.toml"})
        for name, service, sources in (
            ("zebra", "zebra", [".nu7-regtest/zebrad.toml", "scripts/nu7-regtest/lightwalletd-zcash.conf"]),
            ("zakura", "zakura", ["docker/regtest/zakura.toml"]),
            ("sapling", "zebra", [".sapling-regtest/zebrad.toml", "scripts/sapling-regtest/lightwalletd-zcash.conf"]),
        ):
            with self.subTest(name=name):
                cmd = ["docker", "compose"]
                cmd.extend(["-f", configs / f"compose.{name}.yml", "config", "--format", "json"])
                env = os.environ.copy()
                env.pop("NU7_REGTEST_ZEBRA_CONFIG", None)
                env.pop("SAPLING_REGTEST_ZEBRA_CONFIG", None)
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

    @unittest.skipUnless(shutil.which("docker"), "Docker CLI required to render Compose files")
    def test_macos_zebra_preserves_state_volumes_and_selects_only_requested_services(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)
            env = os.environ.copy()
            regtest_chain.Zebra.start(lambda *services: None, env, directory)
            cmd = ["docker", "compose", "-p", "vizor-test", "-f", regtest_chain.Zebra.compose_file,
                   "config", "--format", "json"]
            original = subprocess.check_output(cmd, env=env)
            for services in (["zebra"], ["zebra", "lightwalletd"]):
                with self.subTest(services=services):
                    path, copies = regtest_chain._prepare_config_copies(
                        json.loads(original), services, directory)
                    self.assertEqual([service for service, _, _ in copies], services)
                    self.assertEqual(copies[0][1], directory / "zebrad.toml")
                    cmd[5] = path
                    model = json.loads(subprocess.check_output(cmd, env=env))
                    for service, volume in (("zebra", "zebra-state"), ("lightwalletd", "lightwalletd-data")):
                        mounts = model["services"][service]["volumes"]
                        self.assertEqual([v["source"] for v in mounts if v["type"] == "volume"], [volume])
                        self.assertEqual(any(v["type"] == "bind" for v in mounts), service not in services)
                    self.assertEqual(model["services"]["lightwalletd"]["network_mode"], "service:zebra")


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
        self.compile_driver = stub("_compile_desktop_driver", return_value=0.75)
        contents = root / "Vizor.app/Contents"
        self.executable = contents / "MacOS/Vizor"
        self.executable.parent.mkdir(parents=True)
        self.executable.touch(mode=0o755)
        (contents / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": "com.keplr.vizor.e2e.lane0",
            "CFBundleExecutable": "Vizor",
        }))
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

    def vault_command(self, command, log_path, **kwargs):
        host = "scripts/vault-e2e/build-host.sh"
        if host in command:
            index = command.index(host)
            stage = Path(command[index + 1])
            mode = command[index + 2]
            peer = "VIZOR_VAULT_GUI" if mode == "gui" else "VIZOR_VAULT_SIM"
            (stage / "host.json").write_text(json.dumps({
                peer: "test-peer", "WALLET_TEST_BIN": "fixture", "VIZOR_WALLET_FFI": "library",
            }))
        return 0.1, "ok"

    def test_vault_list_includes_every_case_once(self):
        output = io.StringIO()
        with redirect_stdout(output):
            self.assertEqual(runner.main(["--list"]), 0)
        names = output.getvalue().splitlines()
        self.assertEqual(len(names), len(set(names)))
        self.assertIn("flutter.macos.vault-network", names)
        self.assertEqual([n for n in names if n.startswith("vault.")], [
            "vault.connect", "vault.orchard", "vault.ironwood", "vault.bonsai",
            "vault.tex", "vault.gift-card", "vault.recovery",
        ])
        self.command.assert_not_called()

    def test_vault_cli_default_uses_pin_without_chain_or_inherited_peer(self):
        self.command.side_effect = self.vault_command
        with patch.dict(os.environ, VIZOR_VAULT_GUI="other", VIZOR_VAULT_SIM="other",
                        VIZOR_VAULT_QR_PEER="legacy", RUST_LOG="trace", VIZOR_VAULT_CHECKOUT="source"):
            code, report = self.invoke("--quiet", "vault.connect")
        self.assertEqual((code, report["vault_mode"], report["planned_count"]), (0, "cli", 1))
        self.chain.assert_not_called()
        self.build_app.assert_not_called()
        build, test = self.command.call_args_list
        cmd = build.args[0]
        self.assertEqual(cmd[:4], ["nice", "-n", "10", "scripts/vault-e2e/build-host.sh"])
        self.assertEqual(cmd[5:], ["cli"])
        self.assertFalse(Path(cmd[4]).exists())
        self.assertEqual(build.kwargs["success_markers"], ("authority: peer signs",))
        env = test.kwargs["env"]
        self.assertEqual(env["VIZOR_VAULT_SIM"], "test-peer")
        self.assertEqual(env["VIZOR_VAULT_CHECKOUT"], "source")
        for key in ("VIZOR_VAULT_GUI", "VIZOR_VAULT_QR_PEER", "RUST_LOG"):
            self.assertNotIn(key, env)
        self.assertEqual(test.kwargs["success_markers"], ("[cli] vault.connect verified", "All tests passed"))
        case, = report["cases"]
        self.assertNotIn("compose_project", case)
        self.assertEqual(case["stage"]["name"], "vault_exchange")

    @patch.object(sys, "platform", "darwin")
    def test_vault_gui_passes_local_tree_without_cli_fallback(self):
        self.command.side_effect = self.vault_command
        tree = self.report.parent / "trusted checkout"
        for file in ("scripts/vault-gui.py", "simulator/lib/main.dart", "crates/vizor-vault-simulator/Cargo.toml"):
            (tree / file).parent.mkdir(parents=True)
            (tree / file).touch()
        with patch.dict(os.environ, VIZOR_VAULT_SIM="unused", VAULT_DEVICE_TEST_BINARY="override"):
            code, report = self.invoke("--local-vault", str(tree), "--vault-mode", "gui", "vault.tex")
        self.assertEqual((code, report["vault_mode"]), (0, "gui"))
        build, test = self.command.call_args_list
        self.assertEqual(build.args[0][-2:], ["gui", str(tree.resolve())])
        env = test.kwargs["env"]
        self.assertEqual(env["VIZOR_VAULT_GUI"], "test-peer")
        self.assertNotIn("VIZOR_VAULT_SIM", env)
        self.assertNotIn("VAULT_DEVICE_TEST_BINARY", env)
        self.assertEqual(test.kwargs["success_markers"], ("[gui] vault.tex verified", "All tests passed"))

    def test_vault_mode_alone_selects_all_simulator_cases(self):
        self.command.side_effect = self.vault_command
        code, report = self.invoke("--vault-mode", "cli")
        self.assertEqual(code, 0)
        self.assertEqual([c["scenario"] for c in report["cases"]], list(runner.VAULT_CASES))
        self.chain.assert_not_called()

    def test_vault_combined_group_runs_guard_on_both_nodes_and_one_signing_matrix(self):
        self.command.side_effect = self.vault_command
        code, report = self.invoke("--backends", "zakura,zebra", "vault.tex", "flutter.macos.vault",
                                   "vault", "flutter.macos.vault-network")
        self.assertEqual(code, 0)
        nodes, signer = report["suites"]
        self.assertEqual([(c["backend"], c["scenario"]) for c in nodes["cases"]], [
            ("zakura", "flutter.macos.vault-network"), ("zebra", "flutter.macos.vault-network"),
        ])
        self.assertEqual(self.chain.call_count, 2)
        self.assertEqual(signer["planned_count"], 7)
        self.assertEqual(signer["cases"][0]["scenario"], "vault.tex")
        self.assertEqual({c["backend"] for c in signer["cases"]}, {"testnet-fixture"})
        self.assertEqual({c["scenario"] for c in signer["cases"]}, set(runner.VAULT_CASES))
        self.assertEqual(self.command.call_count, 2 + 1 + 7)

    def test_all_plans_vault_even_after_early_failure(self):
        self.build_rust.side_effect = RuntimeError("build failure")
        code, report = self.invoke("--backends", "zakura,zebra", "all")
        self.assertEqual(code, 1)
        rust, flutter, vault = report["suites"]
        self.assertEqual([s["planned_count"] for s in (rust, flutter, vault)], [40, 64, 7])
        self.assertEqual(vault["status"], "not_run")
        self.assertEqual(len(vault["not_run"]), 7)
        self.command.assert_not_called()

    def test_vault_invalid_options_fail_before_any_build(self):
        for args in (("--vault-mode", "other", "vault"), ("--mode", "legacy", "vault"),
                     ("--vault-mode", "cli", "rust"), ("--local-vault", "missing", "vault")):
            with self.subTest(args=args), self.assertRaises(SystemExit):
                self.invoke(*args)
        self.build_rust.assert_not_called()
        self.command.assert_not_called()

    @patch.object(sys, "platform", "linux")
    def test_vault_gui_requires_macos_but_cli_can_run_on_linux(self):
        with self.assertRaises(SystemExit):
            self.invoke("--vault-mode", "gui", "flutter.macos.vault")
        self.build_app.assert_not_called()
        self.command.assert_not_called()
        self.command.side_effect = self.vault_command
        self.assertEqual(self.invoke("--vault-mode", "cli", "vault.orchard")[0], 0)

    @patch.object(sys, "platform", "darwin")
    def test_vault_gui_rejects_cli_only_checkout_before_node_setup(self):
        tree = self.report.parent
        crate = tree / "crates/vizor-vault-simulator/Cargo.toml"
        crate.parent.mkdir(parents=True)
        crate.touch()
        with self.assertRaises(SystemExit):
            self.invoke("--vault-mode", "gui", "--local-vault", str(tree), "flutter.macos.vault")
        self.chain.assert_not_called()
        self.command.assert_not_called()

    def test_vault_authority_failure_aborts_before_flutter(self):
        # A successful build that skipped the authority check is not usable.
        def unchecked(cmd, log, **kwargs):
            return run_logged_command([sys.executable, "-c", "print('built')"], log, **kwargs)

        self.command.side_effect = unchecked
        code, report = self.invoke("--continue-on-error", "vault")
        self.assertEqual((code, self.command.call_count), (1, 1))
        self.assertEqual(report["first_failure"]["stage"]["name"], "vault_build")
        self.assertIn("authority: peer signs", report["first_failure"]["error"])
        self.assertEqual(len(report["not_run"]), 7)
        self.assertFalse(Path(self.command.call_args.args[0][1]).exists())

    @patch.object(sys, "platform", "darwin")
    def test_vault_gui_rejects_skipped_or_cli_only_success(self):
        for output in ("All tests passed!", "[cli] vault.connect verified\nAll tests passed!"):
            with self.subTest(output=output):
                def run(cmd, log, **kwargs):
                    if "VIZOR_VAULT_CASE" not in kwargs["env"]:
                        return self.vault_command(cmd, log, **kwargs)
                    return run_logged_command([sys.executable, "-c", f"print({output!r})"], log, **kwargs)

                self.command.side_effect = run
                code, report = self.invoke("--vault-mode", "gui", "vault.connect", "vault.bonsai")
                self.assertEqual(code, 1)
                self.assertEqual(report["first_failure"]["stage"]["name"], "vault_exchange")
                self.assertIn("[gui] vault.connect verified", report["first_failure"]["error"])
                self.assertEqual([c["scenario"] for c in report["not_run"]], ["vault.bonsai"])

    def test_vault_continue_records_first_timeout_and_runs_next_case(self):
        def run(cmd, log, **kwargs):
            if kwargs["env"].get("VIZOR_VAULT_CASE") == "vault.connect":
                raise subprocess.TimeoutExpired(["sensitive-input"], 20)
            return self.vault_command(cmd, log, **kwargs)

        self.command.side_effect = run
        code, report = self.invoke("--continue-on-error", "vault.connect", "vault.bonsai")
        self.assertEqual(code, 1)
        self.assertEqual([c["status"] for c in report["cases"]], ["timed_out", "passed"])
        self.assertEqual(report["first_failure"]["scenario"], "vault.connect")
        self.assertNotIn("sensitive-input", json.dumps(report))
        self.assertFalse(Path(self.command.call_args_list[0].args[0][1]).exists())

    def test_sapling_runs_only_on_zebra_and_uses_published_ports(self):
        params = self.report.parent.parent
        for name in ("sapling-spend.params", "sapling-output.params"):
            (params / name).touch()
        with patch.dict(os.environ, {"SAPLING_PARAMS_DIR": str(params),
                                     "SAPLING_REGTEST_FREEZE_HEIGHT": "75",
                                     "SAPLING_REGTEST_RPC_URL": "http://127.0.0.1:48332"}):
            code, report = self.invoke("--backends", "zakura,zebra", "rust.sapling", "rust.sapling.open")
            self.assertEqual(code, 0)
            self.assertEqual(report["planned_count"], 2)
            self.assertEqual([(c["backend"], c["scenario"]) for c in report["cases"]],
                             [("zebra", "rust.sapling.freeze"), ("zebra", "rust.sapling.open")])
            self.assertEqual([c.args[0].freeze for c in self.chain.call_args_list], [75, None])
            self.assertEqual(self.build_rust.call_args.args, ({"sapling_regtest_migration"},))
            self.build_rust.assert_called_once()
            env = self.command.call_args.kwargs["env"]
            self.assertEqual(env["REGTEST_SAPLING_PARAMS_DIR"], str(params.resolve()))
            self.assertEqual(env["SAPLING_REGTEST_RPC_URL"], "http://127.0.0.1:2")
            self.assertEqual(env["SAPLING_REGTEST_LIGHTWALLETD_URL"], "http://127.0.0.1:1")
            code, report = self.invoke("--backends", "zakura,zebra", "rust")
            self.assertEqual((code, report["planned_count"], len(report["cases"])), (0, 40, 40))
            self.assertEqual(sum(c["backend"] == "zakura" for c in report["cases"]), 19)

    def test_sapling_rejects_unsupported_backend_and_missing_params(self):
        with self.assertRaises(SystemExit):
            self.invoke("--backends", "zakura", "rust.sapling.freeze")
        with patch.dict(os.environ, {"SAPLING_PARAMS_DIR": str(self.report.parent / "missing")}):
            code, report = self.invoke("--backends", "zebra", "rust.sapling")
        self.assertEqual(code, 1)
        self.assertEqual(report["first_failure"]["stage"]["name"], "sapling_params")
        self.assertEqual(len(report["not_run"]), 2)
        self.chain.assert_not_called()
        self.build_rust.assert_not_called()

    def test_desktop_reuses_one_kernel_across_restart_and_backends(self):
        code, report = self.invoke("--quiet", "--backends", "zakura,zebra",
                                   "flutter.macos.payment-link-restart")
        self.assertEqual(code, 0)
        self.compile_driver.assert_called_once()
        kernel = self.compile_driver.call_args.args[0]
        self.assertFalse(kernel.parent.exists())
        self.assertEqual(report["desktop_driver_build_s"], 0.75)
        self.assertEqual(self.command.call_count, 4)
        for call in self.command.call_args_list:
            self.assertEqual(call.args[0], ["nice", "-n", "10", str(self.executable)])
            self.assertEqual(call.kwargs["desktop_driver"],
                             ["nice", "-n", "10", "fvm", "dart", str(kernel)])
            self.assertIn("[regtest-drive] driverResult us=", call.kwargs["success_markers"])

    def test_wrong_desktop_bundle_stops_before_chain_setup(self):
        code, report = self.invoke("--lane", "1", "flutter.macos.tex-send")
        self.assertEqual(code, 1)
        self.assertIn("com.keplr.vizor.e2e.lane1", report["error"])
        self.chain.assert_not_called()
        self.command.assert_not_called()

    def test_kernel_compile_failure_cleans_up_and_stops_before_chain_setup(self):
        self.compile_driver.side_effect = RuntimeError("compile failed")
        code, report = self.invoke("flutter.macos.tex-send")
        self.assertEqual(code, 1)
        self.assertEqual(report["first_failure"]["stage"]["name"], "desktop_driver_build")
        self.assertFalse(self.compile_driver.call_args.args[0].parent.exists())
        self.chain.assert_not_called()

    @patch.object(runner.time, "time_ns", return_value=1798010000000000000)
    def test_mac_driver_timing_is_scoped_to_each_launch_and_survives_timeout(self, _clock):
        scenario = "flutter.macos.payment-link-restart"

        def drive(command, log_path, **kwargs):
            self.assertEqual(kwargs["env"]["VIZOR_E2E_DRIVE_TIMING"], "1")
            if log_path.name == "wallet-step2.log":
                log_path.write_text("[regtest-drive] driverMain us=1798010000300000\n"
                                    "flutter: [regtest-drive] appMain us=1798010000500000\n")
                raise subprocess.TimeoutExpired(command, 1200)
            return 3.0, "[regtest-drive] driverMain us=1798010000100000\n"

        self.command.side_effect = drive
        code, report = self.invoke("--backends", "zakura", scenario)
        self.assertEqual(code, 1)
        case = report["cases"][0]
        self.assertEqual(case["status"], "timed_out")
        self.assertEqual(case["flutter_drive"], [
            {"phase": scenario + ".prepare", "launch_to_driver_ms": 100},
            {"phase": scenario + ".resume", "launch_to_driver_ms": 300, "driver_to_app_ms": 200},
        ])
        self.assertNotIn("1798010000", json.dumps(case["flutter_drive"]))

    def test_legacy_run_does_not_enable_macos_drive_timing(self):
        self.command.return_value = (1, "[regtest-drive] driverMain us=1798010000100000\n")
        code, report = self.invoke("--mode", "legacy", "--backends", "zakura",
                                   "flutter.macos.multi-account-send")
        self.assertEqual(code, 0)
        self.assertNotIn("VIZOR_E2E_DRIVE_TIMING", self.command.call_args.kwargs["env"])
        self.assertNotIn("flutter_drive", report["cases"][0])

    def test_flutter_steps_are_ordered_and_preserved_across_launch_timeout(self):
        scenario = "flutter.macos.payment-link-restart"

        def drive(command, log_path, **kwargs):
            if log_path.name == "wallet-step2.log":
                log_path.write_text("flutter: [regtest-timing] step=runtimeSetup elapsed_ms=12\n"
                                    "flutter: [regtest-timing] step=private elapsed_ms=99\n"
                                    "[regtest-timing] step=send elapsed_ms=42 private\n")
                raise subprocess.TimeoutExpired(command, 1200)
            return 0.2, ("flutter: [regtest-timing] step=runtimeSetup elapsed_ms=8\r\n"
                         "[regtest-timing] step=firstImport elapsed_ms=110\n"
                         "[regtest-timing] step=firstImport elapsed_ms=20\n")

        self.command.side_effect = drive
        code, report = self.invoke("--backends", "zakura", scenario)
        self.assertEqual(code, 1)
        case = report["cases"][0]
        self.assertEqual(case["status"], "timed_out")
        self.assertEqual(case["flutter_steps"], [
            {"phase": scenario + ".prepare", "step": "runtimeSetup", "elapsed_ms": 8},
            {"phase": scenario + ".prepare", "step": "firstImport", "elapsed_ms": 110},
            {"phase": scenario + ".prepare", "step": "firstImport", "elapsed_ms": 20},
            {"phase": scenario + ".resume", "step": "runtimeSetup", "elapsed_ms": 12},
        ])

    def test_live_report_tracks_phase_and_keeps_first_failure_across_invocations(self):
        scenario = "flutter.macos.payment-link-restart"
        snapshots = []

        def drive(command, log_path, **kwargs):
            path = log_path.parent.parent / "report.json"
            snapshots.append(json.loads(path.read_text()))
            if log_path.name == "wallet-step2.log":
                raise RuntimeError("resume failed\nprivate log tail")
            return 0.1, "ok"

        self.command.side_effect = drive
        code, report = self.invoke("--continue-on-error", "--backends", "zakura,zebra", scenario)
        self.assertEqual(code, 1)
        self.assertEqual(report["planned_count"], 2)
        self.assertEqual(report["not_run"], [])
        self.assertEqual(report["status"], "failed")
        self.assertEqual(snapshots[1]["cases"][0]["status"], "running")
        self.assertEqual(snapshots[1]["cases"][0]["stage"]["phase"], scenario + ".resume")
        self.assertEqual(snapshots[1]["not_run"], [{"backend": "zebra", "scenario": scenario}])
        first = report["first_failure"]
        self.assertEqual(snapshots[2]["first_failure"], first)
        self.assertEqual(first["backend"], "zakura")
        self.assertEqual(first["stage"]["log"], "wallet-step2.log")
        self.assertNotIn("private log tail", json.dumps(report))
        original = Path(report["cases"][0]["log_dir"]).parent / "report.json"
        self.command.side_effect = None
        code, rerun = self.invoke(scenario)
        self.assertEqual(code, 0)
        self.assertNotEqual(report["run_id"], rerun["run_id"])
        self.assertEqual(json.loads(original.read_text()), report)

    def test_unstarted_sections_remain_in_the_plan(self):
        self.build_rust.side_effect = subprocess.CalledProcessError(2, ["build", "private-arg"])
        code, report = self.invoke("rust.receive.sync", "flutter.macos.import-sync")
        self.assertEqual(code, 1)
        rust, flutter = report["suites"]
        self.assertEqual(rust["first_failure"]["stage"]["name"], "rust_build")
        self.assertEqual(rust["not_run"][0]["scenario"], "rust.receive.sync")
        self.assertEqual(flutter["status"], "not_run")
        self.assertEqual(flutter["not_run"][0]["scenario"], "flutter.macos.import-sync")
        self.assertNotIn("private-arg", json.dumps(report))
        self.build_app.assert_not_called()

    def test_empty_result_cannot_pass(self):
        with patch.object(runner, "run_rust_suite"):
            code, report = self.invoke("rust.receive.sync")
        self.assertEqual(code, 1)
        self.assertEqual(report["status"], "failed")
        self.assertEqual(len(report["not_run"]), 1)

    def test_first_attempt_cannot_be_replaced_in_same_suite(self):
        def duplicate(suite, **kwargs):
            for _ in range(2):
                suite.run_case("zakura", "rust.receive.sync", self.command)

        self.command.side_effect = [TimeoutError("first"), (0.1, "ok")]
        with patch.object(runner, "run_rust_suite", side_effect=duplicate):
            code, report = self.invoke("--continue-on-error", "rust.receive.sync")
        self.assertEqual(code, 1)
        self.assertEqual(self.command.call_count, 1)
        self.assertEqual(report["first_failure"]["status"], "timed_out")
        self.assertEqual(len(report["cases"]), 1)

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
        self.compile_driver.assert_not_called()
        self.assertIsNone(self.command.call_args.kwargs["desktop_driver"])
        self.assertIn("drive", self.command.call_args.args[0])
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
        shared = [name for name in RUST_CASES if name not in runner.SAPLING_CASES]
        self.assertEqual([c["scenario"] for c in report["cases"]],
                         list(dict.fromkeys(["rust.receive.sync", *shared])))
        projects = [c["compose_project"] for c in report["cases"]]
        self.assertEqual(len(set(projects)), 19)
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
        # Exercise the original bind-mount path independently of the test host.
        stack.enter_context(patch.object(regtest_chain, "_COPY_CONFIGS", False))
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

    def _port_replies(self, *replies):
        ports = iter(replies)

        def compose(command, **kwargs):
            value = next(ports) if command[6] == "port" else ""
            return subprocess.CompletedProcess(command, 0, stdout=value)

        self.run_compose.side_effect = compose

    @patch.object(regtest_chain.time, "sleep")
    def test_recheck_only_unresolved_port_without_restarting_chain(self, sleep):
        self._port_replies("invalid IP:0", "127.0.0.1:12345", "127.0.0.1:0", "127.0.0.1:23456")
        with self.chain() as endpoints:
            self.assertEqual(endpoints["VIZOR_E2E_RPC_PORT"], "12345")
            self.assertEqual(endpoints["VIZOR_E2E_LWD_PORT"], "23456")
        self.assertEqual(sleep.call_count, 2)
        self.assertEqual([cmd[0] for cmd in self.commands()],
                         ["up", "port", "port", "up", "port", "port", "logs", "down"])

    @patch.object(regtest_chain.time, "sleep")
    def test_unresolved_port_is_bounded_and_tears_down(self, sleep):
        self._port_replies(*(["invalid IP:0"] * 5))
        with self.assertRaisesRegex(RuntimeError, "unresolved port"):
            with self.chain():
                self.fail("chain started")
        self.assertEqual(sleep.call_count, 4)
        self.assertEqual(self.commands()[-1], ["down", "--volumes"])

    @patch.object(regtest_chain.time, "sleep")
    def test_reject_unexpected_bindings_immediately(self, sleep):
        for invalid in ("0.0.0.0:1234", "192.0.2.1:1234", "127.0.0.1:65536",
                        "127.0.0.1:1234\n0.0.0.0:1234", "invalid IP:bad"):
            with self.subTest(invalid=invalid):
                self._port_replies(invalid)
                with self.assertRaisesRegex(RuntimeError, "unexpected bind address"):
                    with self.chain():
                        self.fail("chain started")
                self.assertEqual(self.commands()[-1], ["down", "--volumes"])
        sleep.assert_not_called()

    @patch.object(regtest_chain, "_COPY_CONFIGS", True)
    def test_macos_copies_only_private_config_before_starting_zakura(self):
        self.addCleanup(os.umask, os.umask(0o077))
        config = self.directory / "zakura.toml"
        model = {"services": {"zakura": {"volumes": [
            {"type": "bind", "source": str(config), "target": "/config/zakurad.toml",
             "read_only": True},
        ]}}}
        (self.directory / "unrelated").touch()
        staged = []

        def compose(command, **kwargs):
            if command[6] == "config":
                self.assertEqual(command[5], regtest_chain.Zakura.compose_file)
                self.assertEqual(Path(kwargs["env"]["ZAKURA_REGTEST_CONFIG"]), config.resolve())
                return subprocess.CompletedProcess(command, 0, stdout=json.dumps(model))
            self.assertEqual(command[5], self.directory / "compose.json")
            if command[6] == "cp":
                folder = Path(command[7])
                staged.append(folder)
                self.assertEqual(command[8], "zakura:/")
                self.assertEqual(folder.name, "config")
                self.assertEqual(folder.parent.stat().st_mode & 0o077, 0)
                self.assertEqual(folder.stat().st_mode & 0o777, 0o755)
                self.assertEqual(list(folder.iterdir()), [folder / "zakurad.toml"])
                copied = folder / "zakurad.toml"
                self.assertEqual(copied.read_bytes(), config.read_bytes())
                self.assertEqual(copied.stat().st_mode & 0o777, 0o444)
            return subprocess.CompletedProcess(command, 0, stdout="127.0.0.1:23456")

        self.run_compose.side_effect = compose
        regtest_chain.rpc.side_effect = [0, {"upgrades": {
            "a": {"name": "NU6.3", "activationheight": 500},
            "b": {"name": "NU7", "activationheight": 520},
        }}, []]
        with regtest_chain.chain(regtest_chain.Zakura, self.directory, project=self.project,
                                 ironwood_schedule=regtest_chain.ActivationSchedule(500, 520)):
            self.assertFalse(staged[0].exists())
        self.assertEqual([c[0] for c in self.commands()],
                         ["config", "create", "cp", "start", "port", "up", "port", "logs", "down"])
        self.assertEqual(self.commands()[5], ["up", "-d", "lightwalletd"])

    @patch.object(regtest_chain, "_COPY_CONFIGS", True)
    def test_macos_copy_failure_captures_diagnostics_and_removes_created_resources(self):
        model = {"services": {"zakura": {"volumes": [
            {"type": "bind", "source": str(regtest_chain.Zakura.compose_file.with_name("zakura.toml")),
             "target": "/config/zakurad.toml", "read_only": True},
        ]}}}
        stages = []

        def compose(command, **kwargs):
            if command[6] == "cp":
                raise subprocess.CalledProcessError(1, command)
            return subprocess.CompletedProcess(command, 0, stdout=json.dumps(model))

        self.run_compose.side_effect = compose
        with self.assertRaises(subprocess.CalledProcessError):
            with regtest_chain.chain(regtest_chain.Zakura, self.directory, project=self.project,
                                     on_stage=lambda name, **kw: stages.append((name, kw))):
                self.fail("failed copy must not start a node")
        self.assertEqual(stages[-1], ("compose_copy", {"service": "zakura"}))
        self.assertEqual([c[0] for c in self.commands()], ["config", "create", "cp", "logs", "down"])
        self.assertEqual(self.commands()[-1], ["down", "--volumes"])
        self.assertTrue((self.directory / "compose-events.log").exists())

    @patch.object(regtest_chain, "_COPY_CONFIGS", True)
    def test_macos_refuses_writable_config_before_create(self):
        mount = {"type": "bind", "target": "/config/zakurad.toml", "read_only": False}
        self.run_compose.return_value.stdout = json.dumps({"services": {"zakura": {"volumes": [mount]}}})
        with self.assertRaisesRegex(ValueError, "read-only config"):
            with self.chain():
                self.fail("must not start")
        self.assertEqual(self.commands(), [["config", "--format", "json"]])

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

    def test_failure_is_on_disk_before_chain_cleanup(self):
        suite = runner.SuiteReport(self.directory, "rust", ["zakura"], ["rust.receive.sync"])
        snapshots = []

        def compose(command, **kwargs):
            if command[6] == "logs":
                snapshots.append(json.loads(suite.path.read_text()))
            if command[6] == "down":
                raise subprocess.CalledProcessError(1, command)
            return subprocess.CompletedProcess(command, 0, stdout="127.0.0.1:23456")

        self.run_compose.side_effect = compose
        with redirect_stderr(io.StringIO()), self.assertRaisesRegex(TimeoutError, "history"):
            with suite.running(), suite.case("zakura", "rust.receive.sync") as (directory, entry):
                with regtest_chain.chain(regtest_chain.Zakura, directory, project=entry["compose_project"],
                                         on_stage=suite.stage, on_failure=suite.record_failure):
                    suite.stage("rust_test")
                    raise TimeoutError("history")
        self.assertEqual(snapshots[0]["first_failure"]["stage"]["name"], "rust_test")
        self.assertEqual(snapshots[0]["first_failure"], suite.report["first_failure"])
        self.assertEqual(suite.cases[0]["status"], "timed_out")

    def test_start_timeout_captures_only_project_metadata_before_cleanup(self):
        events = []

        def inspect(command, **kwargs):
            if "--format" in command:
                self.assertIn(f"label=com.docker.compose.project={self.project}", command)
                self.assertLessEqual(kwargs["timeout"], 3)
                events.append(command[1])
                if command[1] == "events":
                    raise subprocess.TimeoutExpired(command, 3)
                return "node created"
            return ""

        def compose(command, **kwargs):
            events.append(command[6])
            if command[6] == "up":
                raise subprocess.TimeoutExpired(command, 180)
            return subprocess.CompletedProcess(command, 0)

        self.inspect.side_effect = inspect
        self.run_compose.side_effect = compose
        stages = []
        with redirect_stderr(io.StringIO()), self.assertRaises(subprocess.TimeoutExpired) as raised:
            with regtest_chain.chain(regtest_chain.Zakura, self.directory, project=self.project,
                                     on_stage=lambda name, **kw: stages.append((name, kw))):
                self.fail("must not yield endpoints")
        self.assertEqual(raised.exception.timeout, 180)
        self.assertEqual(stages[-1], ("compose_up", {"services": ["zakura"]}))
        self.assertEqual(events, ["up", "container", "events", "logs", "down"])
        self.assertEqual((self.directory / "compose-containers.log").read_text(), "node created")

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
