#!/usr/bin/env python3
"""Dual-backend (Zakura + Zebra) Flutter macOS E2E runner with prebuilt binary reuse.

Design:
  - Fixed E2E entrypoint: `integration_test/regtest_suite_runner_test.dart`
  - Fixed per-lane loopback proxies (`LaneProxy`) forwarding to dynamic Docker
    Compose lightwalletd & RPC ports, plus a local `/config` server passing
    per-run scenario & consensus activation heights (Zakura NU6.3=2, Zebra NU6.3=500).
  - Reuses prebuilt apps. Desktop launches the executable and a suite-local Dart
    kernel directly. iOS Simulator uses Flutter drive.
  - Preserves `--mode=legacy` (`fvm flutter test`) for apples-to-apples profiling.
  - Excludes preset/fallback endpoint scenarios from the pooled proxy path.
  - Runs Vault signer cases once against a private Testnet fixture. The
    Regtest network guard still runs against each selected node.
"""

from __future__ import annotations

import argparse
from contextlib import contextmanager, ExitStack
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time

from e2e_build_cache import (
    _cached_profile_app,
    compute_build_key,
    compute_source_fingerprint,
    publish_bundle,
    should_skip_prebuilt_build,
    write_build_stamp,
)
from e2e_desktop import run_desktop
from e2e_report import SuiteReport, write_report
from e2e_scenarios import (
    EXACT_PAYMENT_CASES, PhaseStep, RUST_CASES, SAPLING_CASES, SCENARIOS, VAULT_CASES, ScenarioSpec,
    validate_legacy_eligibility, validate_proxy_eligibility,
)
from e2e_lane_proxy import DynamicTcpForwarder, LanePorts, LaneProxy, funding_server
from regtest_chain import BACKENDS, ROOT, DualBackendFunder, SaplingZebra, chain, fund_payments

SUITE_TARGET = "integration_test/regtest_suite_runner_test.dart"
IOS_SUITE_TARGET = "integration_test/regtest_mobile_suite_runner_test.dart"
PREBUILT_APP = ROOT / "build/macos/Build/Products/Debug/Vizor.app"
IOS_PREBUILT_APP = ROOT / "build/ios/iphonesimulator/Runner.app"
FLAVOR_OVERRIDES_PATH = ROOT / "macos/Runner/Configs/FlavorOverrides.xcconfig"


def _quiet_prefix(quiet: bool) -> list[str]:
    return ["nice", "-n", "10"] if quiet else []


def _base_env(quiet: bool) -> dict[str, str]:
    env = os.environ.copy()
    for name in ("NU63", "NU7", "NU8", "PQ", "FUNDER", "FUNDING_PORT"):
        env.pop(f"VIZOR_E2E_{name}", None)
    if quiet:
        env.setdefault("CARGO_BUILD_JOBS", "2")
    return env


def read_sccache_stats() -> dict[str, int]:
    try:
        output = subprocess.check_output(
            ["sccache", "--show-stats"], text=True, stderr=subprocess.DEVNULL
        )
    except (OSError, subprocess.CalledProcessError):
        return {}
    stats: dict[str, int] = {}
    for key, label in (
        ("requests", "Compile requests"),
        ("executed", "Compile requests executed"),
        ("hits", "Cache hits"),
        ("misses", "Cache misses"),
    ):
        match = re.search(rf"^{re.escape(label)}\s+(\d+)\s*$", output, re.MULTILINE)
        if match:
            stats[key] = int(match.group(1))
    return stats


def diff_sccache_stats(before: dict[str, int], after: dict[str, int]) -> dict[str, int]:
    if not before or not after:
        return {}
    return {k: after.get(k, 0) - before.get(k, 0) for k in ("requests", "executed", "hits", "misses")}


def sync_flavor_override(
    path: Path,
    bundle_id: str,
) -> tuple[bool, str | None]:
    """Idempotently write FlavorOverrides.xcconfig only when content differs.

    Returns (existed_before, previous_content). Avoiding unnecessary rewrites
    prevents Xcode Info.plist/codesign invalidation across consecutive runs.
    """
    desired = f"PRODUCT_BUNDLE_IDENTIFIER = {bundle_id}\n"
    if path.exists():
        previous = path.read_text()
        if previous == desired:
            return True, previous
        path.write_text(desired)
        return True, previous
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(desired)
    return False, None


@contextmanager
def flavor_override_guard(
    path: Path,
    bundle_id: str,
    *,
    keep_override: bool = False,
):
    existed_before, previous = sync_flavor_override(path, bundle_id)
    try:
        yield
    finally:
        if not keep_override:
            if existed_before:
                if previous is not None and (not path.exists() or path.read_text() != previous):
                    path.write_text(previous)
            elif path.exists():
                path.unlink()


def build_funder(*, quiet: bool) -> tuple[str, float]:
    t0 = time.monotonic()
    cmd = [
        *_quiet_prefix(quiet),
        "cargo",
        "build",
        "--locked",
        "--manifest-path",
        "rust/Cargo.toml",
        "--message-format=json-render-diagnostics",
        "--example",
        "regtest_ironwood_funder",
    ]
    output = subprocess.check_output(cmd, cwd=ROOT, env=_base_env(quiet), text=True)
    elapsed = round(time.monotonic() - t0, 3)
    for line in output.splitlines():
        item = json.loads(line)
        if item.get("executable") and item["target"]["name"] == "regtest_ironwood_funder":
            return item["executable"], elapsed
    raise RuntimeError("Cargo did not produce regtest_ironwood_funder")


def run_logged_command(
    command: list[str],
    log_path: Path,
    *,
    env: dict[str, str],
    timeout: int = 1200,
    success_markers: tuple[str, ...] = (),
    desktop_driver: list[str] | None = None,
) -> tuple[float, str]:
    t0 = time.monotonic()
    with log_path.open("w") as log:
        if desktop_driver is not None:
            status = run_desktop(
                command, desktop_driver, env=env, cwd=ROOT, log=log, timeout=timeout
            )
        else:
            process = subprocess.Popen(
                command, env=env, cwd=ROOT, stdout=log, stderr=subprocess.STDOUT,
                start_new_session=True,
            )
            try:
                status = process.wait(timeout=timeout)
            except BaseException:
                try:
                    os.killpg(process.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                process.wait()
                raise
    elapsed = round(time.monotonic() - t0, 3)
    output = log_path.read_text()
    missing = [marker for marker in success_markers if marker not in output]
    if status != 0 or missing:
        reason = f"exit={status}" if status else f"missing success markers={missing}"
        tail = "\n".join(output.splitlines()[-40:])
        raise RuntimeError(
            f"command failed ({reason}), see {log_path}\n--- log tail ---\n{tail}"
        )
    return elapsed, output


# Keep arbitrary wallet log content out of the report, including on failure.
_FLUTTER_STEPS = frozenset("""
    runtimeSetup walletCleanup appBootstrap firstImport initialBalance openAddAccount
    additionalImport prepareSend send pendingReceipt minePayment confirmedReceipt
    fundRefund refundReady shield confirmShield
""".split())
_FLUTTER_TIMING = re.compile(
    r"^(?:flutter: )?\[regtest-timing\] step=([a-zA-Z]+) elapsed_ms=([0-9]{1,10})\r?$",
    re.MULTILINE,
)


_DRIVE_MARKER = re.compile(
    r"^(?:flutter: )?\[regtest-drive\] (driverMain|appMain|tearDownAll|driverResult) us=([0-9]{16})\r?$",
    re.MULTILINE,
)


def _drive_intervals(output, start_us, elapsed):
    """Use source timestamps, since the driver and app logs can arrive out of order."""
    marks = {"launch": start_us}
    for name, stamp in _DRIVE_MARKER.findall(output):
        if name in marks:
            return {}  # Ambiguous launch, e.g. multiple app isolates.
        marks[name] = int(stamp)
    if elapsed is not None:
        marks["exit"] = start_us + round(elapsed * 1_000_000)
    boundaries = ("launch", "driverMain", "appMain", "tearDownAll", "driverResult", "exit")
    stamps = [marks[name] for name in boundaries if name in marks]
    if stamps != sorted(stamps):
        return {}
    fields = ("launch_to_driver_ms", "driver_to_app_ms", "app_ms",
              "teardown_to_result_ms", "result_to_exit_ms")
    return {
        field: round((marks[right] - marks[left]) / 1000, 3)
        for field, left, right in zip(fields, boundaries[:-1], boundaries[1:], strict=True)
        if left in marks and right in marks
    }


def _run_flutter_command(command, log_path, *, entry, phase, desktop_driver=None, **kwargs):
    """Preserve completed intervals in launch order, even on a driver timeout."""
    output = ""
    elapsed = None
    if desktop_driver is not None:
        kwargs["env"] = {**kwargs["env"], "VIZOR_E2E_DRIVE_TIMING": "1"}
        kwargs["success_markers"] += ("[regtest-drive] driverResult us=",)
        start_us = time.time_ns() // 1000
    try:
        elapsed, output = run_logged_command(command, log_path, desktop_driver=desktop_driver, **kwargs)
        return elapsed, output
    except BaseException:
        try:
            output = log_path.read_text(errors="replace")
        except OSError:
            pass  # The process may have failed before opening its log.
        raise
    finally:
        if desktop_driver is not None:
            intervals = _drive_intervals(output, start_us, elapsed)
            if intervals:
                entry.setdefault("flutter_drive", []).append({"phase": phase, **intervals})
        for step, ms in _FLUTTER_TIMING.findall(output):
            if step in _FLUTTER_STEPS:
                entry.setdefault("flutter_steps", []).append(
                    {"phase": phase, "step": step, "elapsed_ms": int(ms)}
                )


def detect_rust_relink(build_output: str) -> bool:
    return bool(
        re.search(
            r"Ld\s+.*Vizor\.app/Contents/MacOS/Vizor|Running\s+lipo|Creating\s+universal\s+binary",
            build_output,
        )
    )


def ensure_pub_ready(*, quiet: bool) -> float:
    pkg_cfg = ROOT / ".dart_tool/package_config.json"
    manifests = [ROOT / p for p in ("pubspec.yaml", "pubspec.lock", "pubspec_overrides.yaml", ".fvmrc")]
    if pkg_cfg.is_file() and all(
        not path.exists() or path.stat().st_mtime_ns <= pkg_cfg.stat().st_mtime_ns
        for path in manifests
    ):
        return 0.0
    t0 = time.monotonic()
    subprocess.run(
        [*_quiet_prefix(quiet), "fvm", "flutter", "pub", "get"],
        cwd=ROOT,
        env=_base_env(quiet),
        check=True,
    )
    return round(time.monotonic() - t0, 3)


@contextmanager
def dedicated_ios_simulator(*, lane: int, explicit_udid: str | None = None):
    """Yield a dedicated iOS simulator UDID without touching other user simulators."""
    if explicit_udid:
        yield explicit_udid
        return

    sim_name = f"vizor-e2e-mobile-lane{lane}"
    devices_json = json.loads(
        subprocess.check_output(
            ["xcrun", "simctl", "list", "devices", "available", "--json"],
            text=True,
        )
    )
    udid: str | None = None
    already_booted = False
    for devices in devices_json.get("devices", {}).values():
        for dev in devices:
            if dev.get("name") == sim_name and dev.get("isAvailable"):
                udid = dev["udid"]
                already_booted = dev.get("state") == "Booted"
                break
        if udid:
            break

    if udid is None:
        runtimes_json = json.loads(
            subprocess.check_output(
                ["xcrun", "simctl", "list", "runtimes", "available", "--json"],
                text=True,
            )
        )
        ios_runtimes = [
            r for r in runtimes_json.get("runtimes", []) if r.get("platform") == "iOS"
        ]
        if not ios_runtimes:
            raise RuntimeError("No available iOS simulator runtime found.")
        runtime_id = ios_runtimes[-1]["identifier"]
        udid = subprocess.check_output(
            [
                "xcrun",
                "simctl",
                "create",
                sim_name,
                "com.apple.CoreSimulator.SimDeviceType.iPhone-17",
                runtime_id,
            ],
            text=True,
        ).strip()
        print(f"[ios-sim] created dedicated simulator {sim_name} ({udid})", flush=True)

    if not already_booted:
        subprocess.run(["xcrun", "simctl", "boot", udid], check=False)
        subprocess.run(["xcrun", "simctl", "bootstatus", udid, "-b"], check=True)
        print(f"[ios-sim] booted {sim_name} ({udid})", flush=True)

    try:
        yield udid
    finally:
        if not already_booted:
            subprocess.run(["xcrun", "simctl", "shutdown", udid], check=False)
            print(f"[ios-sim] shut down {sim_name} ({udid})", flush=True)


def build_prebuilt_app(
    *,
    platform: str,
    ports: LanePorts,
    bundle_id: str,
    build_profile: str,
    quiet: bool,
    force_build: bool,
    skip_build: bool,
    log_dir: Path,
    gift_amount: str | None = None,
) -> dict[str, object]:
    target = IOS_SUITE_TARGET if platform == "ios" else SUITE_TARGET
    built_app = IOS_PREBUILT_APP if platform == "ios" else PREBUILT_APP
    defines = [
        "ZCASH_DEFAULT_NETWORK=regtest",
        "VIZOR_PAYMENT_LINK_REGTEST_ENABLED=true",
        "VIZOR_DEEPLINK_BASE_URL=" + os.getenv("VIZOR_DEEPLINK_BASE_URL", "https://link-dev.vizor.cash"),
        f"ZCASH_E2E_ZCASHD_RPC_URL={ports.rpc_url}",
        f"ZCASH_E2E_CONTROL_URL={ports.control_url}",
        f"ZCASH_E2E_DRIVER_URL={ports.driver_url}",
    ]
    if platform == "ios":
        defines.append("VIZOR_FORM_FACTOR=mobile")
    else:
        defines.append("VIZOR_E2E_HIDDEN_WINDOW=" + os.getenv("VIZOR_E2E_HIDDEN_WINDOW", "true"))
        defines.append("ZCASH_E2E_FIRST_UNLOCK_MNEMONIC_KEYCHAIN=true")

    if gift_amount:
        defines.append(gift_amount)
    if build_profile == "default":
        defines.append(f"ZCASH_E2E_LIGHTWALLETD_URL={ports.lwd_url}")
    elif build_profile != "no_lwd_override":
        raise ValueError(f"unknown build_profile: {build_profile}")

    build_key = compute_build_key(
        target=target,
        bundle_id=bundle_id if platform == "macos" else "ios-sim",
        defines=defines,
        source_fingerprint=compute_source_fingerprint(ROOT, platform),
    )
    cached_app = _cached_profile_app(platform, build_profile, build_key)
    if should_skip_prebuilt_build(
        app_path=cached_app,
        stamp_path=cached_app.parent / "stamp.json",
        build_key=build_key,
        force_build=force_build,
        skip_build=skip_build,
    ):
        return {
            "platform": platform,
            "profile": build_profile,
            "app_path": str(cached_app.resolve()),
            "skipped": True,
            "build_s": 0.0,
            "relinked_rust": False,
            "build_key": build_key[:12],
        }

    build_env = _base_env(quiet)
    if platform == "ios":
        # Scope the generic simulator build to the native slice for Runner and Pods.
        # Keep explicit Xcode overrides supplied by the caller.
        if not build_env.get("XCODE_XCCONFIG_FILE"):
            build_env["XCODE_XCCONFIG_FILE"] = str(ROOT / "ios/Flutter/E2ESimulator.xcconfig")
        cmd = [
            *_quiet_prefix(quiet),
            "fvm",
            "flutter",
            "build",
            "ios",
            "--simulator",
            "--debug",
            "--no-pub",
            f"--target={target}",
            *[f"--dart-define={d}" for d in defines],
        ]
    else:
        cmd = [
            *_quiet_prefix(quiet),
            "fvm",
            "flutter",
            "build",
            "macos",
            "--debug",
            "--no-pub",
            f"--target={target}",
            *[f"--dart-define={d}" for d in defines],
        ]
    log_path = log_dir / f"prebuilt-build-{platform}-{build_profile}.log"
    scc_before = read_sccache_stats()
    elapsed, output = run_logged_command(
        cmd,
        log_path,
        env=build_env,
        timeout=1800,
    )
    scc_after = read_sccache_stats()
    cached_app = publish_bundle(
        built_app, cached_app, build_key,
        target=target,
        bundle_id=bundle_id if platform == "macos" else "ios-sim",
    )
    return {
        "platform": platform,
        "profile": build_profile,
        "app_path": str(cached_app.resolve()),
        "skipped": False,
        "build_s": elapsed,
        "relinked_rust": detect_rust_relink(output),
        "sccache_delta": diff_sccache_stats(scc_before, scc_after),
        "build_key": build_key[:12],
        "log": str(log_path),
    }


class SuiteRun(SuiteReport):
    def __init__(self, mode, backends, scenarios, *, continue_on_error):
        super().__init__(
            ROOT, mode, backends, scenarios,
            include=lambda backend, name: name not in SAPLING_CASES or backend == "zebra",
        )
        self.continue_on_error = continue_on_error

    def run_case(self, backend: str, scenario: str, action, *, with_chain=True, **metadata) -> None:
        attempts = len(self.cases)
        try:
            with self.case(backend, scenario, with_chain=with_chain, **metadata) as (directory, entry):
                if not with_chain:
                    action(directory, None, entry)
                    return
                fixture = BACKENDS[backend]
                if scenario in SAPLING_CASES:
                    fixture = SaplingZebra.from_env(frozen=SAPLING_CASES[scenario])
                with chain(fixture, directory, project=entry["compose_project"],
                           timings=entry["timings"], on_stage=self.stage,
                           on_failure=self.record_failure) as endpoints:
                    self.stage("case_setup")
                    action(directory, endpoints, entry)
        except (Exception, SystemExit) as exc:
            if not self.continue_on_error or len(self.cases) == attempts:
                raise
            print(str(exc), file=sys.stderr, flush=True)


def _collect_tracking_images(output: str, backend: str | None) -> None:
    dest = ROOT / ".regtest-logs" / "gift-card-tracking"
    if backend:
        dest /= backend
    marker = "[gift-card-tracking-screenshot] "
    for line in output.splitlines():
        if marker not in line:
            continue
        image = Path(line.partition(marker)[2].strip())
        if (image.parent.name == "gift_card_tracking_e2e_screenshots"
                and image.suffix == ".png" and image.is_file()):
            dest.mkdir(parents=True, exist_ok=True)
            shutil.copy2(image, dest / image.name)


def _macos_executable(bundle: Path, bundle_id: str) -> Path:
    contents = bundle / "Contents"
    with (contents / "Info.plist").open("rb") as stream:
        info = plistlib.load(stream)
    if info.get("CFBundleIdentifier") != bundle_id:
        raise RuntimeError(f"Expected E2E bundle {bundle_id} at {bundle}")
    name = info["CFBundleExecutable"]
    executable = contents / "MacOS" / name
    if Path(name).name != name or not executable.is_file() or not os.access(executable, os.X_OK):
        raise RuntimeError(f"Invalid macOS E2E executable in {bundle}")
    return executable


def _compile_desktop_driver(kernel: Path, *, quiet: bool, log_dir: Path) -> float:
    elapsed, _ = run_logged_command(
        [*_quiet_prefix(quiet), "fvm", "dart", "compile", "kernel", "--no-link-platform",
         "-o", str(kernel), "test_driver/integration_test.dart"],
        log_dir / "desktop-driver-build.log", env=_base_env(quiet), timeout=120,
    )
    return elapsed


def run_prebuilt_suite(
    suite: SuiteRun,
    *,
    scenarios: list[ScenarioSpec],
    backends: list[str],
    lane: int,
    quiet: bool,
    force_build: bool,
    skip_build: bool,
    keep_override: bool,
    ios_udid: str | None = None,
    gift_amount: str | None = None,
) -> None:
    for spec in scenarios:
        validate_proxy_eligibility(spec.name, build_profile=spec.build_profile)

    ports = LanePorts.for_lane(lane)
    bundle_id = f"com.keplr.vizor.e2e.lane{lane}"
    suite.stage("flutter_pub")
    suite.report["pub_s"] = ensure_pub_ready(quiet=quiet)
    suite.stage("build_funder")
    funder, suite.report["funder_build_s"] = build_funder(quiet=quiet)
    builds_by_key: dict[str, dict[str, object]] = {}
    suite.report["builds"] = builds_by_key
    needed_builds = list(
        dict.fromkeys((spec.platform, spec.build_profile) for spec in scenarios)
    )
    needs_macos = any(spec.platform == "macos" for spec in scenarios)
    needs_ios = any(spec.platform == "ios" for spec in scenarios)

    @contextmanager
    def _maybe_override():
        if needs_macos:
            with flavor_override_guard(
                FLAVOR_OVERRIDES_PATH, bundle_id, keep_override=keep_override
            ):
                yield
        else:
            yield

    @contextmanager
    def _maybe_ios_sim():
        if needs_ios:
            with dedicated_ios_simulator(lane=lane, explicit_udid=ios_udid) as udid:
                yield udid
        else:
            yield None

    with _maybe_override(), ExitStack() as resources:
        desktop_driver = None
        if needs_macos:
            suite.stage("desktop_driver_build")
            temp = resources.enter_context(tempfile.TemporaryDirectory(dir=suite.directory))
            kernel = Path(temp) / "driver.dill"
            suite.report["desktop_driver_build_s"] = _compile_desktop_driver(
                kernel, quiet=quiet, log_dir=suite.directory
            )
            desktop_driver = [*_quiet_prefix(quiet), "fvm", "dart", str(kernel)]

        for platform, profile in needed_builds:
            suite.stage("flutter_build", platform=platform, profile=profile)
            build_info = build_prebuilt_app(
                platform=platform,
                ports=ports,
                bundle_id=bundle_id,
                build_profile=profile,
                quiet=quiet,
                force_build=force_build,
                skip_build=skip_build,
                log_dir=suite.directory,
                gift_amount=gift_amount,
            )
            builds_by_key[f"{platform}:{profile}"] = build_info
            print(
                f"[prebuilt:{platform}:{profile}] build_s={build_info['build_s']} "
                f"skipped={build_info['skipped']} relinked_rust={build_info['relinked_rust']}",
                flush=True,
            )

        suite.stage("lane_setup")
        with _maybe_ios_sim() as active_ios_udid, LaneProxy(ports) as proxy:
            for backend_name in backends:
                for spec in scenarios:
                    bkey = f"{spec.platform}:{spec.build_profile}"
                    app_binary = Path(str(builds_by_key[bkey]["app_path"]))
                    if spec.platform == "macos":
                        drive_cmd = [*_quiet_prefix(quiet), str(_macos_executable(app_binary, bundle_id))]
                        driver_cmd = desktop_driver
                    else:
                        drive_cmd = [
                            *_quiet_prefix(quiet), "fvm", "flutter", "drive", "--no-pub",
                            "-d", str(active_ios_udid), "--driver=test_driver/integration_test.dart",
                            f"--use-application-binary={app_binary.relative_to(ROOT)}",
                        ]
                        driver_cmd = None
                    steps = spec.steps or (
                        PhaseStep(spec.name, success_markers=spec.success_markers),
                    )
                    def _run_prebuilt_case(case_dir, endpoints, entry):
                        timings = entry["timings"]
                        driver = DualBackendFunder(endpoints, funder)
                        if spec.payments:
                            suite.stage("funding")
                            t_fund = time.monotonic()
                            for address, amount in spec.payments:
                                driver.fund_confirmed_zatoshi(address, amount)
                            timings["funding_s"] = round(time.monotonic() - t_fund, 3)
                        if spec.pre_mine_blocks > 0:
                            suite.stage("pre_mine")
                            driver.mine(spec.pre_mine_blocks)

                        fallback_forwarder: DynamicTcpForwarder | None = None
                        if spec.bind_default_fallback_port:
                            fallback_forwarder = DynamicTcpForwarder(9067)
                            fallback_forwarder.set_target(
                                "127.0.0.1", int(endpoints["VIZOR_E2E_LWD_PORT"])
                            )
                            fallback_forwarder.start()

                        total_app_run_s = 0.0
                        try:
                            for idx, step in enumerate(steps):
                                suite.stage("configure", phase=step.scenario_id)
                                proxy.configure_run(
                                    scenario=step.scenario_id,
                                    backend=backend_name,
                                    lwd_upstream_port=int(endpoints["VIZOR_E2E_LWD_PORT"]),
                                    rpc_upstream_port=int(endpoints["VIZOR_E2E_RPC_PORT"]),
                                    nu63_height=int(endpoints["VIZOR_E2E_NU63"]),
                                    nu7_height=int(endpoints["VIZOR_E2E_NU7"]),
                                    nu8_height=int(endpoints["VIZOR_E2E_NU8"]),
                                    pq_height=int(endpoints["VIZOR_E2E_PQ"]),
                                    birthday_height=spec.birthday_height,
                                    driver=driver if spec.uses_driver else None,
                                    extra=dict(spec.extra_config),
                                )
                                drive_env = _base_env(quiet)
                                drive_env.update(dict(spec.extra_env))
                                log_name = (
                                    "wallet.log"
                                    if len(steps) == 1
                                    else f"wallet-step{idx + 1}.log"
                                )
                                suite.stage("flutter_drive", phase=step.scenario_id, log=log_name)
                                step_s, output = _run_flutter_command(
                                    drive_cmd,
                                    case_dir / log_name,
                                    entry=entry, phase=step.scenario_id,
                                    desktop_driver=driver_cmd,
                                    env=drive_env,
                                    timeout=1200,
                                    success_markers=step.success_markers,
                                )
                                if spec.name == "flutter.macos.gift-card-tracking":
                                    _collect_tracking_images(output, backend_name if len(backends) > 1 else None)
                                total_app_run_s += step_s
                                if step.post_mine_blocks > 0:
                                    suite.stage("post_mine", phase=step.scenario_id)
                                    driver.mine(step.post_mine_blocks)
                            timings["app_run_s"] = round(total_app_run_s, 3)
                        finally:
                            proxy.clear_run()
                            if fallback_forwarder is not None:
                                fallback_forwarder.stop()

                    suite.run_case(
                        backend_name,
                        spec.name,
                        _run_prebuilt_case,
                        platform=spec.platform,
                        build_profile=spec.build_profile,
                    )


def run_legacy_suite(
    suite: SuiteRun,
    *,
    scenarios: list[ScenarioSpec],
    backends: list[str],
    quiet: bool,
) -> None:
    suite.stage("build_funder")
    funder, suite.report["funder_build_s"] = build_funder(quiet=quiet)
    for backend_name in backends:
        for spec in scenarios:
            def _run_legacy_case(case_dir, endpoints, entry):
                timings = entry["timings"]
                scc_before = read_sccache_stats()
                suite.stage("funding")
                fund_payments(endpoints, funder, spec.payments, timings=timings)
                cmd = [
                    *_quiet_prefix(quiet),
                    "fvm",
                    "flutter",
                    "test",
                    spec.legacy_test_file,
                    "-d",
                    "macos",
                    "--reporter",
                    "expanded",
                    "--dart-define=ZCASH_DEFAULT_NETWORK=regtest",
                    "--dart-define=VIZOR_E2E_HIDDEN_WINDOW=true",
                    "--dart-define=ZCASH_E2E_FIRST_UNLOCK_MNEMONIC_KEYCHAIN=true",
                    f"--dart-define=ZCASH_E2E_BIRTHDAY_HEIGHT={spec.birthday_height}",
                    f"--dart-define=ZCASH_REGTEST_IRONWOOD_ACTIVATION_HEIGHT={endpoints['VIZOR_E2E_NU63']}",
                    f"--dart-define=ZCASH_REGTEST_NU7_ACTIVATION_HEIGHT={endpoints['VIZOR_E2E_NU7']}",
                    f"--dart-define=ZCASH_E2E_LIGHTWALLETD_URL=http://127.0.0.1:{endpoints['VIZOR_E2E_LWD_PORT']}",
                    f"--dart-define=ZCASH_E2E_ZCASHD_RPC_URL=http://127.0.0.1:{endpoints['VIZOR_E2E_RPC_PORT']}",
                ]
                with flavor_override_guard(
                    FLAVOR_OVERRIDES_PATH,
                    "com.keplr.vizor.e2e.send",
                    keep_override=False,
                ):
                    suite.stage("flutter_test", log="wallet.log")
                    wallet_s, output = _run_flutter_command(
                        cmd,
                        case_dir / "wallet.log",
                        entry=entry, phase=spec.name,
                        env=_base_env(quiet),
                        timeout=1200,
                        success_markers=spec.success_markers,
                    )
                timings["wallet_total_s"] = wallet_s
                entry["relinked_rust"] = detect_rust_relink(output)
                entry["sccache_delta"] = diff_sccache_stats(scc_before, read_sccache_stats())

            suite.run_case(backend_name, spec.name, _run_legacy_case)


def build_rust_test_binaries(targets: set[str], *, quiet: bool) -> tuple[dict[str, str], float]:
    """Build all requested Rust regtest binaries in a single cargo invocation."""
    t0 = time.monotonic()
    cmd = [
        *_quiet_prefix(quiet),
        "cargo",
        "build",
        "--locked",
        "--manifest-path",
        "rust/Cargo.toml",
        "--features",
        "regtest-tests",
        "--message-format=json-render-diagnostics",
    ]
    for target in sorted(targets):
        cmd.extend(["--test", target])
    output = subprocess.check_output(cmd, cwd=ROOT, env=_base_env(quiet), text=True)
    elapsed = round(time.monotonic() - t0, 3)
    binaries: dict[str, str] = {}
    for line in output.splitlines():
        item = json.loads(line)
        if item.get("executable") and item["target"]["name"] in targets:
            binaries[item["target"]["name"]] = item["executable"]
    missing = targets - set(binaries)
    if missing:
        raise RuntimeError(f"Cargo did not produce test binaries: {sorted(missing)}")
    return binaries, elapsed


def run_rust_suite(suite: SuiteRun, *, quiet: bool) -> None:
    funder: str | None = None
    funder_build_s = 0.0
    plan = [(case["backend"], case["scenario"]) for case in suite.pending]
    targets = {RUST_CASES[name][0] for _, name in plan}
    if "sapling_regtest_migration" in targets:
        suite.stage("sapling_params")
        params = Path(os.getenv("SAPLING_PARAMS_DIR") or os.getenv("REGTEST_SAPLING_PARAMS_DIR")
                      or Path.home() / ".zcash-params").resolve()
        for filename in ("sapling-spend.params", "sapling-output.params"):
            if not (params / filename).is_file():
                raise FileNotFoundError(f"missing {params / filename}")

    if any(backend == "zakura" or name in EXACT_PAYMENT_CASES for backend, name in plan):
        suite.stage("build_funder")
        funder, funder_build_s = build_funder(quiet=quiet)

    suite.stage("rust_build")
    binaries, rust_build_s = build_rust_test_binaries(targets, quiet=quiet)
    print(f"[rust] built {len(binaries)} test bin(s) in {rust_build_s}s", flush=True)

    suite.report.update(funder_build_s=funder_build_s, rust_build_s=rust_build_s)
    for backend_name, case_name in plan:
        target, test_fn = RUST_CASES[case_name]

        def _run_rust_case(case_dir, endpoints, entry):
            with ExitStack() as stack:
                env = _base_env(quiet)
                env.update(endpoints)
                if funder is not None:
                    env["VIZOR_E2E_FUNDER"] = funder
                if case_name in SAPLING_CASES:
                    env.update(
                        SAPLING_REGTEST_RPC_URL=f"http://127.0.0.1:{endpoints['VIZOR_E2E_RPC_PORT']}",
                        SAPLING_REGTEST_LIGHTWALLETD_URL=f"http://127.0.0.1:{endpoints['VIZOR_E2E_LWD_PORT']}",
                        REGTEST_SAPLING_PARAMS_DIR=str(params),
                    )
                if case_name in EXACT_PAYMENT_CASES:
                    driver = DualBackendFunder(endpoints, funder)
                    env["VIZOR_E2E_FUNDING_PORT"] = str(stack.enter_context(funding_server(driver)))
                suite.stage("rust_test", log="wallet.log")
                test_s, _ = run_logged_command(
                    [binaries[target], "--ignored", "--exact", test_fn, "--nocapture"],
                    case_dir / "wallet.log",
                    env=env,
                    timeout=600,
                    success_markers=("test result: ok. 1 passed;",),
                )
                entry["timings"]["test_run_s"] = test_s

        suite.run_case(backend_name, case_name, _run_rust_case)


def run_vault_suite(suite: SuiteRun, *, quiet: bool, vault_mode: str, local_vault: Path | None) -> None:
    """Run the same Wallet FFI flow against either external signer."""
    suite.report["vault_mode"] = vault_mode
    suite.stage("flutter_pub")
    suite.report["pub_s"] = ensure_pub_ready(quiet=quiet)
    env = _base_env(quiet)
    for key in ("RUST_LOG", "RUST_BACKTRACE", "VIZOR_VAULT_GUI", "VIZOR_VAULT_QR_PEER",
                "VIZOR_VAULT_SIM", "VIZOR_VAULT_E2E_OPTICAL", "VAULT_FLUTTER_SOCKET",
                "VAULT_DEVICE_TEST_BINARY", "WALLET_TEST_BIN", "VIZOR_WALLET_FFI", "VIZOR_VAULT_CASE"):
        env.pop(key, None)
    env["VIZOR_VAULT_MODE"] = vault_mode
    with tempfile.TemporaryDirectory(dir=suite.directory) as temp:
        stage = Path(temp)
        suite.stage("vault_build")
        cmd = [*_quiet_prefix(quiet), "scripts/vault-e2e/build-host.sh", str(stage), vault_mode]
        if local_vault:
            cmd.append(str(local_vault.resolve()))
        suite.report["build_s"], _ = run_logged_command(
            cmd, suite.directory / "build.log", env=env, timeout=2400,
            success_markers=("authority: peer signs",),
        )
        host = json.loads((stage / "host.json").read_text())
        peer = "VIZOR_VAULT_GUI" if vault_mode == "gui" else "VIZOR_VAULT_SIM"
        for key in ("WALLET_TEST_BIN", "VIZOR_WALLET_FFI", peer):
            env[key] = host[key]

        def exchange(directory, _endpoints, entry):
            name = entry["scenario"]
            suite.stage("vault_exchange", log="wallet.log")
            elapsed, _ = run_logged_command(
                [*_quiet_prefix(quiet), "fvm", "flutter", "test", "--no-pub",
                 "--reporter", "expanded", "test/features/send/vault_e2e_test.dart"],
                directory / "wallet.log", env={**env, "VIZOR_VAULT_CASE": name},
                success_markers=(f"[{vault_mode}] {name} verified", "All tests passed"),
            )
            entry["timings"]["test_run_s"] = elapsed

        for case in list(suite.pending):
            suite.run_case(case["backend"], case["scenario"], exchange,
                           with_chain=False, vault_mode=vault_mode)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--mode",
        choices=("prebuilt", "legacy"),
        default="prebuilt",
        help="prebuilt reuses compiled test apps; legacy runs flutter test per case.",
    )
    parser.add_argument(
        "--backends",
        default="zakura",
        help="Comma-separated backends to run (zakura,zebra).",
    )
    parser.add_argument(
        "--lane",
        type=int,
        default=0,
        help="Fixed lane index for loopback proxy ports and bundle identifier.",
    )
    parser.add_argument(
        "--quiet",
        action="store_true",
        default=os.environ.get("VIZOR_E2E_QUIET", "") == "1",
        help="Run builds/tests with nice -n 10 and CARGO_BUILD_JOBS=2.",
    )
    build_flags = parser.add_mutually_exclusive_group()
    build_flags.add_argument("--force-build", action="store_true")
    build_flags.add_argument("--skip-build", action="store_true")
    parser.add_argument("--keep-override", action="store_true")
    parser.add_argument(
        "--continue-on-error", action="store_true",
        help="Run the remaining cases after a failure, still exiting with status 1.",
    )
    parser.add_argument("--ios-udid", default=os.getenv("SIMULATOR_UDID") or None, help="Explicit iOS simulator UDID.")
    parser.add_argument("--dart-define", dest="gift_amount", choices=[
        "GIFT_CARD_E2E_AMOUNT_MODE=" + mode for mode in ("zec", "usd", "usd-max")
    ])
    parser.add_argument("--report-json", type=Path)
    parser.add_argument("--vault-mode", choices=("cli", "gui"),
                        help="Vault peer for vault.* cases: CLI (default) or offscreen macOS GUI.")
    parser.add_argument("--local-vault", type=Path, help="Use a trusted local Vault tree instead of the pin.")
    parser.add_argument("--list", action="store_true")
    parser.add_argument(
        "scenarios",
        nargs="*",
        help="Scenario or group (vault, flutter.macos.vault, rust, flutter.macos, flutter.ios, all).",
    )
    args = parser.parse_args(argv)

    if args.list:
        print(*RUST_CASES.keys(), *SCENARIOS.keys(), *VAULT_CASES, sep="\n")
        return 0

    vault_options = args.vault_mode or args.local_vault
    if not args.scenarios:
        args.scenarios = ["vault" if vault_options else "flutter.macos.multi-account-send"]

    backends = list(dict.fromkeys(b.strip() for b in args.backends.split(",") if b.strip()))
    if not backends:
        parser.error("--backends requires at least one backend")
    for b in backends:
        if b not in BACKENDS:
            raise SystemExit(f"unknown backend: {b} (expected one of {', '.join(BACKENDS)})")

    # Expand convenience group prefixes ("rust", "rust.multi-account", "flutter.macos").
    expanded: list[str] = []
    for name in args.scenarios:
        if name == "rust":
            expanded.extend(RUST_CASES.keys())
        elif name == "rust.sapling":
            expanded.extend(SAPLING_CASES)
        elif name == "rust.multi-account":
            expanded.extend(k for k in RUST_CASES if k.startswith("rust.multi-account."))
        elif name == "flutter.macos":
            expanded.extend(k for k in SCENARIOS if k.startswith("flutter.macos."))
            if vault_options:
                expanded.extend(VAULT_CASES)
        elif name == "flutter.ios":
            expanded.extend(k for k in SCENARIOS if k.startswith("flutter.ios."))
        elif name == "vault":
            expanded.extend(VAULT_CASES)
        elif name == "flutter.macos.vault":
            expanded.append("flutter.macos.vault-network")
            expanded.extend(VAULT_CASES)
        elif name == "all":
            expanded.extend(RUST_CASES.keys())
            expanded.extend(SCENARIOS.keys())
            expanded.extend(VAULT_CASES)
        else:
            expanded.append(name)

    if "zebra" not in backends:
        if any(name == "rust.sapling" or name in SAPLING_CASES for name in args.scenarios):
            parser.error("Sapling migration requires --backends zebra")
    expanded = list(dict.fromkeys(expanded))
    rust_selected = [n for n in expanded if n in RUST_CASES]
    vault_selected = [n for n in expanded if n in VAULT_CASES]
    flutter_selected: list[ScenarioSpec] = []
    for name in expanded:
        if name in RUST_CASES or name in VAULT_CASES:
            continue
        if name not in SCENARIOS:
            raise SystemExit(
                f"unknown scenario: {name} (expected one of {', '.join([*RUST_CASES, *SCENARIOS, *VAULT_CASES])})"
            )
        spec = SCENARIOS[name]
        if args.mode == "legacy":
            try:
                validate_legacy_eligibility(spec)
            except ValueError as exc:
                parser.error(str(exc))
        flutter_selected.append(spec)

    if args.gift_amount and args.mode != "prebuilt":
        parser.error("Gift amount modes require --mode prebuilt")
    if not vault_selected and vault_options:
        parser.error("--vault-mode and --local-vault require a Vault simulator scenario")
    if vault_selected and args.mode == "legacy":
        parser.error("Vault simulation does not support --mode legacy")
    if args.vault_mode == "gui" and sys.platform != "darwin":
        parser.error("Vault GUI requires macOS 14 or later")
    if args.local_vault and not (args.local_vault / "crates/vizor-vault-simulator/Cargo.toml").is_file():
        parser.error("--local-vault must name a Vault checkout with vizor-vault-simulator")
    if args.vault_mode == "gui" and args.local_vault and not all(
        (args.local_vault / path).is_file() for path in ("simulator/lib/main.dart", "scripts/vault-gui.py")
    ):
        parser.error("Vault GUI requires simulator/ and scripts/vault-gui.py in --local-vault")

    # Plan every section up front so an early failure cannot hide omissions.
    suites = []
    if rust_selected:
        suites.append((SuiteRun("rust", backends, rust_selected, continue_on_error=args.continue_on_error),
                       run_rust_suite, {}))
    if flutter_selected:
        suite = SuiteRun(args.mode, backends, [spec.name for spec in flutter_selected],
                         continue_on_error=args.continue_on_error)
        options = {"scenarios": flutter_selected, "backends": backends}
        if args.mode == "prebuilt":
            options.update(lane=args.lane, force_build=args.force_build, skip_build=args.skip_build,
                           keep_override=args.keep_override, ios_udid=args.ios_udid, gift_amount=args.gift_amount)
        suites.append((suite, run_prebuilt_suite if args.mode == "prebuilt" else run_legacy_suite, options))
    if vault_selected:
        suite = SuiteRun("vault", ["testnet-fixture"], vault_selected,
                         continue_on_error=args.continue_on_error)
        suites.append((suite, run_vault_suite, {
            "vault_mode": args.vault_mode or "cli", "local_vault": args.local_vault,
        }))

    sections = [s.report for s, _, _ in suites]
    exit_code = 0
    try:
        for suite, run, options in suites:
            print(f"[{suite.mode}] live report: {suite.path}", flush=True)
            with suite.running():
                run(suite, quiet=args.quiet, **options)
    except KeyboardInterrupt:
        exit_code = 130
    except (Exception, SystemExit) as exc:
        print(str(exc), file=sys.stderr)
        exit_code = 1
    finally:
        report = sections[0] if len(sections) == 1 else {"suites": sections}
        rendered = json.dumps(report, indent=2)
        if args.report_json:
            write_report(args.report_json, rendered)
        print(rendered, flush=True)

    failed = not sections or any(s["status"] != "passed" for s in sections)
    return exit_code or int(failed)


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, signal.default_int_handler)
    raise SystemExit(main())
