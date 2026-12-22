"""Unit tests for the prebuilt E2E lane proxy and runner helpers."""

from __future__ import annotations

from contextlib import ExitStack, redirect_stderr, redirect_stdout
import io
import json
import os
import re
import shutil
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import threading
import unittest
from unittest.mock import patch
from urllib.request import urlopen

sys.path.insert(0, str(Path(__file__).resolve().parent))

import e2e_build_cache as cache
import e2e_fast_runner as runner
import regtest_chain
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
                         "assets/sample.webp", "pubspec.yaml", "pubspec.lock"):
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
            for field in ("flutterVersion", "dartSdkVersion"):
                prior = compute_source_fingerprint(root)
                sdk.return_value[field] = "updated"
                self.assertNotEqual(prior, compute_source_fingerprint(root))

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
        for name, service, sources in (
            ("zcashd", "zcashd", [".regtest/zcashd", "scripts/regtest/zcash.conf"]),
            ("zcashd-expiry", "zcashd", ["scripts/regtest/zcash-expiry.conf"]),
            ("ironwood", "zcashd", [".ironwood-regtest/zcashd", "scripts/ironwood-regtest/zcash.conf"]),
            ("zebra", "zebra", [".nu7-regtest/zebrad.toml", "scripts/nu7-regtest/lightwalletd-zcash.conf"]),
            ("zakura", "zakura", ["docker/regtest/zakura.toml"]),
        ):
            with self.subTest(name=name):
                cmd = ["docker", "compose"]
                if name == "zcashd-expiry":
                    cmd.extend(["-f", configs / "compose.zcashd.yml"])
                cmd.extend(["-f", configs / f"compose.{name}.yml", "config", "--format", "json"])
                env = os.environ.copy()
                env.pop("NU7_REGTEST_ZEBRA_CONFIG", None)
                services = json.loads(subprocess.check_output(cmd, env=env))["services"]
                self.assertEqual(set(services), {service, "lightwalletd"})
                mounts = {Path(v["source"]) for svc in services.values()
                          for v in svc.get("volumes", []) if v["type"] == "bind"}
                for source in sources:
                    self.assertIn(root / source, mounts)
                if name == "zcashd-expiry":
                    self.assertIn("-conf=/etc/zcash/zcash-expiry.conf", services[service]["command"])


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
