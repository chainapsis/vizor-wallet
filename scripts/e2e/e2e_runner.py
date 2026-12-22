#!/usr/bin/env python3
"""Dual-backend (Zakura + Zebra) Flutter macOS E2E runner with prebuilt binary reuse.

Design:
  - Fixed E2E entrypoint: `integration_test/regtest_suite_runner_test.dart`
  - Fixed per-lane loopback proxies (`LaneProxy`) forwarding to dynamic Docker
    Compose lightwalletd & RPC ports, plus a local `/config` server passing
    per-run scenario & consensus activation heights (Zakura NU6.3=2, Zebra NU6.3=500).
  - Builds `Vizor.app` ONCE via `fvm flutter build macos --debug --no-pub`, then
    executes N (scenario, backend) runs via `fvm flutter drive --no-pub
    --use-application-binary=build/macos/Build/Products/Debug/Vizor.app`.
  - Preserves `--mode=legacy` (`fvm flutter test`) for apples-to-apples profiling.
  - Excludes preset/fallback endpoint scenarios from the pooled proxy path.
"""

from __future__ import annotations

import argparse
from contextlib import contextmanager, ExitStack
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import uuid

from e2e_build_cache import (
    _cached_profile_app,
    compute_build_key,
    compute_source_fingerprint,
    publish_bundle,
    should_skip_prebuilt_build,
    write_build_stamp,
)
from e2e_scenarios import (
    EXACT_PAYMENT_CASES, PhaseStep, RUST_CASES, SCENARIOS, ScenarioSpec,
    validate_legacy_eligibility, validate_proxy_eligibility,
)
from e2e_lane_proxy import DynamicTcpForwarder, LanePorts, LaneProxy, funding_server
from regtest_chain import BACKENDS, ROOT, DualBackendFunder, chain, fund_payments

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
) -> tuple[float, str]:
    t0 = time.monotonic()
    with log_path.open("w") as log:
        process = subprocess.Popen(
            command,
            env=env,
            cwd=ROOT,
            stdout=log,
            stderr=subprocess.STDOUT,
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
    if status != 0 or not all(marker in output for marker in success_markers):
        tail = "\n".join(output.splitlines()[-40:])
        raise RuntimeError(
            f"command failed (exit={status}), see {log_path}\n--- log tail ---\n{tail}"
        )
    return elapsed, output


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

    if platform == "ios":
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
        env=_base_env(quiet),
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


def _failure_status(error: BaseException) -> str:
    if isinstance(error, KeyboardInterrupt):
        return "interrupted"
    if isinstance(error, (TimeoutError, subprocess.TimeoutExpired)):
        return "timed_out"
    return "failed"


def _error_summary(error: BaseException) -> str:
    return (str(error).strip() or type(error).__name__).splitlines()[0]


class SuiteRun:
    """Keep the in-progress report available even if setup or teardown fails."""

    def __init__(self, mode: str, *, continue_on_error: bool):
        self.mode = mode
        self.run_id = uuid.uuid4().hex
        self.directory = ROOT / ".regtest-logs" / f"suite-{mode}-{self.run_id}"
        self.continue_on_error = continue_on_error
        self.cases: list[dict] = []
        self.report = {"mode": mode, "run_id": self.run_id, "cases": self.cases}

    def run_case(self, backend: str, scenario: str, action, **metadata) -> None:
        directory = self.directory / f"{backend}-{scenario.replace('.', '_')}"
        project = f"vizor-{self.run_id}-{len(self.cases) + 1}"
        timings: dict[str, float] = {}
        entry = {
            "scenario": scenario,
            "backend": backend,
            "log_dir": str(directory),
            "compose_project": project,
            "timings": timings,
            **metadata,
        }
        self.cases.append(entry)
        started = time.monotonic()
        try:
            print(f"[{self.mode}] running {scenario} on {backend} ({directory})", flush=True)
            directory.mkdir(mode=0o700)
            with chain(BACKENDS[backend], directory, project=project, timings=timings) as endpoints:
                action(directory, endpoints, entry)
        except (Exception, SystemExit, KeyboardInterrupt) as exc:
            entry.update(status=_failure_status(exc), error=_error_summary(exc))
            if isinstance(exc, KeyboardInterrupt) or not self.continue_on_error:
                raise
            print(str(exc), file=sys.stderr, flush=True)
        else:
            entry["status"] = "passed"
        finally:
            timings["case_total_s"] = round(time.monotonic() - started, 3)
            tag = "PASS" if entry.get("status") == "passed" else "FAIL"
            print(
                f"[{self.mode}] {tag} {scenario} ({backend}) "
                + " ".join(f"{key}={value}s" for key, value in timings.items()),
                flush=True,
            )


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
    suite.report["pub_s"] = ensure_pub_ready(quiet=quiet)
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

    with _maybe_override():
        for platform, profile in needed_builds:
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

        with _maybe_ios_sim() as active_ios_udid, LaneProxy(ports) as proxy:
            for backend_name in backends:
                for spec in scenarios:
                    bkey = f"{spec.platform}:{spec.build_profile}"
                    app_binary = Path(str(builds_by_key[bkey]["app_path"]))
                    device_id = active_ios_udid if spec.platform == "ios" else "macos"
                    steps = spec.steps or (
                        PhaseStep(spec.name, success_markers=spec.success_markers),
                    )
                    def _run_prebuilt_case(case_dir, endpoints, entry):
                        timings = entry["timings"]
                        driver = DualBackendFunder(endpoints, funder)
                        if spec.payments:
                            t_fund = time.monotonic()
                            for address, amount in spec.payments:
                                driver.fund_confirmed_zatoshi(address, amount)
                            timings["funding_s"] = round(time.monotonic() - t_fund, 3)
                        if spec.pre_mine_blocks > 0:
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
                                drive_cmd = [
                                    *_quiet_prefix(quiet),
                                    "fvm",
                                    "flutter",
                                    "drive",
                                    "--no-pub",
                                    "-d",
                                    str(device_id),
                                    "--driver=test_driver/integration_test.dart",
                                    f"--use-application-binary={app_binary.relative_to(ROOT)}",
                                ]
                                log_name = (
                                    "wallet.log"
                                    if len(steps) == 1
                                    else f"wallet-step{idx + 1}.log"
                                )
                                step_s, output = run_logged_command(
                                    drive_cmd,
                                    case_dir / log_name,
                                    env=drive_env,
                                    timeout=1200,
                                    success_markers=step.success_markers,
                                )
                                if spec.name == "flutter.macos.gift-card-tracking":
                                    _collect_tracking_images(output, backend_name if len(backends) > 1 else None)
                                total_app_run_s += step_s
                                if step.post_mine_blocks > 0:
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
    funder, suite.report["funder_build_s"] = build_funder(quiet=quiet)
    for backend_name in backends:
        for spec in scenarios:
            def _run_legacy_case(case_dir, endpoints, entry):
                timings = entry["timings"]
                scc_before = read_sccache_stats()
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
                    wallet_s, output = run_logged_command(
                        cmd,
                        case_dir / "wallet.log",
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


def run_rust_suite(
    suite: SuiteRun,
    *,
    case_names: list[str],
    backends: list[str],
    quiet: bool,
) -> None:
    funder: str | None = None
    funder_build_s = 0.0
    if "zakura" in backends or any(name in EXACT_PAYMENT_CASES for name in case_names):
        funder, funder_build_s = build_funder(quiet=quiet)

    targets = {RUST_CASES[name][0] for name in case_names}
    binaries, rust_build_s = build_rust_test_binaries(targets, quiet=quiet)
    print(f"[rust] built {len(binaries)} test bin(s) in {rust_build_s}s", flush=True)

    suite.report.update(funder_build_s=funder_build_s, rust_build_s=rust_build_s)
    for backend_name in backends:
        for case_name in case_names:
            target, test_fn = RUST_CASES[case_name]
            def _run_rust_case(case_dir, endpoints, entry):
                with ExitStack() as stack:
                    env = _base_env(quiet)
                    env.update(endpoints)
                    if funder is not None:
                        env["VIZOR_E2E_FUNDER"] = funder
                    if case_name in EXACT_PAYMENT_CASES:
                        driver = DualBackendFunder(endpoints, funder)
                        env["VIZOR_E2E_FUNDING_PORT"] = str(stack.enter_context(funding_server(driver)))
                    test_s, _ = run_logged_command(
                        [binaries[target], "--ignored", "--exact", test_fn, "--nocapture"],
                        case_dir / "wallet.log",
                        env=env,
                        timeout=600,
                        success_markers=("test result: ok. 1 passed;",),
                    )
                    entry["timings"]["test_run_s"] = test_s

            suite.run_case(backend_name, case_name, _run_rust_case)


def _write_report(path: Path, rendered: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = tempfile.NamedTemporaryFile(dir=path.parent, mode="w", delete=False)
    try:
        with tmp:
            tmp.write(rendered + "\n")
        Path(tmp.name).replace(path)
    finally:
        Path(tmp.name).unlink(missing_ok=True)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--mode",
        choices=("prebuilt", "legacy"),
        default="prebuilt",
        help="prebuilt reuses one Vizor.app via flutter drive; legacy runs flutter test per case.",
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
    parser.add_argument("--list", action="store_true")
    parser.add_argument(
        "scenarios",
        nargs="*",
        default=["flutter.macos.multi-account-send"],
    )
    args = parser.parse_args(argv)

    if args.list:
        print(*RUST_CASES.keys(), *SCENARIOS.keys(), sep="\n")
        return 0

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
        elif name == "rust.multi-account":
            expanded.extend(k for k in RUST_CASES if k.startswith("rust.multi-account."))
        elif name == "flutter.macos":
            expanded.extend(k for k in SCENARIOS if k.startswith("flutter.macos."))
        elif name == "flutter.ios":
            expanded.extend(k for k in SCENARIOS if k.startswith("flutter.ios."))
        elif name == "all":
            expanded.extend(RUST_CASES.keys())
            expanded.extend(SCENARIOS.keys())
        else:
            expanded.append(name)

    expanded = list(dict.fromkeys(expanded))
    rust_selected = [n for n in expanded if n in RUST_CASES]
    flutter_selected: list[ScenarioSpec] = []
    for name in expanded:
        if name in RUST_CASES:
            continue
        if name not in SCENARIOS:
            raise SystemExit(
                f"unknown scenario: {name} (expected one of {', '.join([*RUST_CASES, *SCENARIOS])})"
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

    sections: list[dict] = []

    def execute(mode, runner, **kwargs):
        suite = SuiteRun(mode, continue_on_error=args.continue_on_error)
        sections.append(suite.report)
        started = time.monotonic()
        try:
            suite.directory.mkdir(mode=0o700, parents=True)
            runner(suite, backends=backends, quiet=args.quiet, **kwargs)
        except (Exception, SystemExit, KeyboardInterrupt) as exc:
            suite.report.update(status=_failure_status(exc), error=_error_summary(exc))
            raise
        finally:
            suite.report["suite_total_s"] = round(time.monotonic() - started, 3)

    exit_code = 0
    try:
        if rust_selected:
            execute("rust", run_rust_suite, case_names=rust_selected)
        if flutter_selected:
            if args.mode == "prebuilt":
                execute(
                    "prebuilt", run_prebuilt_suite, scenarios=flutter_selected,
                    lane=args.lane, force_build=args.force_build, skip_build=args.skip_build,
                    keep_override=args.keep_override, ios_udid=args.ios_udid,
                    gift_amount=args.gift_amount,
                )
            else:
                execute("legacy", run_legacy_suite, scenarios=flutter_selected)
    except KeyboardInterrupt:
        exit_code = 130
    except (Exception, SystemExit) as exc:
        print(str(exc), file=sys.stderr)
        exit_code = 1
    finally:
        report = sections[0] if len(sections) == 1 else {"suites": sections}
        rendered = json.dumps(report, indent=2)
        if args.report_json:
            _write_report(args.report_json, rendered)
        print(rendered, flush=True)

    failed = any(case["status"] != "passed" for s in sections for case in s["cases"])
    return exit_code or int(failed)


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, signal.default_int_handler)
    raise SystemExit(main())
