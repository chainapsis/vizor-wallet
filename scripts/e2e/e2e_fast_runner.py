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
from contextlib import contextmanager
from dataclasses import dataclass
import hashlib
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import time
import uuid

from e2e_lane_proxy import DynamicTcpForwarder, LanePorts, LaneProxy
from regtest_chain import BACKENDS, ROOT, DualBackendFunder, chain, fund_payments

SUITE_TARGET = "integration_test/regtest_suite_runner_test.dart"
IOS_SUITE_TARGET = "integration_test/regtest_mobile_suite_runner_test.dart"
PREBUILT_APP = ROOT / "build/macos/Build/Products/Debug/Vizor.app"
PREBUILT_CACHE_DIR = ROOT / "build/macos/e2e-cache"
IOS_PREBUILT_APP = ROOT / "build/ios/iphonesimulator/Runner.app"
IOS_PREBUILT_CACHE_DIR = ROOT / "build/ios/e2e-cache"
BUILD_STAMP_PATH = ROOT / "build/macos/.e2e_prebuilt_stamp.json"
FLAVOR_OVERRIDES_PATH = ROOT / "macos/Runner/Configs/FlavorOverrides.xcconfig"


@dataclass(frozen=True)
class PhaseStep:
    scenario_id: str
    success_markers: tuple[str, ...] = ("All tests passed",)
    post_mine_blocks: int = 0


@dataclass(frozen=True)
class ScenarioSpec:
    name: str
    legacy_test_file: str
    payments: tuple[tuple[str, int], ...]
    success_markers: tuple[str, ...]
    platform: str = "macos"  # "macos" or "ios"
    birthday_height: int = 2
    build_profile: str = "default"  # "default" or "no_lwd_override"
    uses_driver: bool = False
    bind_default_fallback_port: bool = False
    pre_mine_blocks: int = 0
    steps: tuple[PhaseStep, ...] = ()
    extra_config: tuple[tuple[str, object], ...] = ()
    extra_env: tuple[tuple[str, str], ...] = ()


FIRST_ACCOUNT_UA = (
    "uregtest1nu0qx0nca0ncpshm5x47ldc90835m2fy3gjuh3empp5js9qanzjwxppsw7x07a2ec3z52ute7d7f0z68ez90"
    "qlagx5ankjm4eyd6l90p"
)
FIRST_ACCOUNT_TADDR = "tmL2r9VUGJgdCmUig5XRf8ADwGDyq1twkpq"
SECOND_ACCOUNT_TEX = "texregtest1q906juazxn7clrs5ruy8z6s8ct2fs49zzdkdug"

SCENARIOS: dict[str, ScenarioSpec] = {
    "flutter.macos.multi-account-send": ScenarioSpec(
        name="flutter.macos.multi-account-send",
        legacy_test_file="integration_test/regtest_multi_account_send_test.dart",
        payments=((FIRST_ACCOUNT_UA, 125_000_000), (FIRST_ACCOUNT_TADDR, 75_000_000)),
        success_markers=("first account sent activity matched", "All tests passed"),
        birthday_height=2,
    ),
    "flutter.macos.import-sync": ScenarioSpec(
        name="flutter.macos.import-sync",
        legacy_test_file="integration_test/regtest_import_sync_test.dart",
        payments=(
            (
                "uregtest1ykjd398elks624qyz0d0vffn6vpqkl6atp2wsr9795eql4kw47hwlffxyyfakv0l2twj635fpmxmeu3tzyrfhf5s9eg9ea8gsa0srdfwjudp3fs0qaaqxvkxr364a8vjy3y9vglm7lf8rs0vsev9p5mzky52rq4wkr5lhc842vuf5lhn",
                125_000_000,
            ),
            ("tmPTcChwqcza88W1mydzwkZ25C9qQm3ugiM", 75_000_000),
        ),
        success_markers=("transparent balance matched", "All tests passed"),
        birthday_height=2,
    ),
    "flutter.macos.payment-uri-send": ScenarioSpec(
        name="flutter.macos.payment-uri-send",
        legacy_test_file="integration_test/regtest_payment_uri_send_test.dart",
        payments=((FIRST_ACCOUNT_UA, 125_000_000),),
        success_markers=("first account sent activity matched", "All tests passed"),
        birthday_height=2,
    ),
    "flutter.macos.payment-uri-locked-send": ScenarioSpec(
        name="flutter.macos.payment-uri-locked-send",
        legacy_test_file="integration_test/regtest_payment_uri_locked_send_test.dart",
        payments=((FIRST_ACCOUNT_UA, 125_000_000),),
        success_markers=("first account sent activity matched", "All tests passed"),
        birthday_height=2,
    ),
    "flutter.macos.payment-request-round-trip": ScenarioSpec(
        name="flutter.macos.payment-request-round-trip",
        legacy_test_file="integration_test/regtest_payment_request_round_trip_test.dart",
        payments=((FIRST_ACCOUNT_UA, 125_000_000),),
        success_markers=("received memo matched the requested message", "All tests passed"),
        birthday_height=2,
    ),
    "flutter.macos.payment-link-round-trip": ScenarioSpec(
        name="flutter.macos.payment-link-round-trip",
        legacy_test_file="integration_test/regtest_payment_link_round_trip_test.dart",
        payments=((FIRST_ACCOUNT_UA, 125_000_000),),
        success_markers=("payment-link round trip completed", "All tests passed"),
        birthday_height=2,
    ),
    "flutter.macos.shield-transparent": ScenarioSpec(
        name="flutter.macos.shield-transparent",
        legacy_test_file="integration_test/regtest_shield_transparent_test.dart",
        payments=(),
        success_markers=("All tests passed",),
        birthday_height=2,
        uses_driver=True,
    ),
    "flutter.macos.mempool-receive-history": ScenarioSpec(
        name="flutter.macos.mempool-receive-history",
        legacy_test_file="integration_test/regtest_mempool_receive_history_test.dart",
        payments=(),
        success_markers=("All tests passed",),
        birthday_height=2,
        uses_driver=True,
    ),
    "flutter.macos.mempool-during-sync": ScenarioSpec(
        name="flutter.macos.mempool-during-sync",
        legacy_test_file="integration_test/regtest_mempool_receive_history_test.dart",
        payments=(),
        success_markers=("All tests passed",),
        birthday_height=2,
        uses_driver=True,
        pre_mine_blocks=300,
        extra_env=(
            ("ZCASH_E2E_SYNC_BATCH_SIZE", "50"),
            ("ZCASH_E2E_SYNC_BATCH_DELAY_MS", "750"),
        ),
    ),
    "flutter.macos.tex-send": ScenarioSpec(
        name="flutter.macos.tex-send",
        legacy_test_file="integration_test/regtest_tex_send_test.dart",
        payments=((FIRST_ACCOUNT_UA, 125_000_000),),
        success_markers=("returned TEX funds detected and shielded", "All tests passed"),
        birthday_height=2,
        uses_driver=True,
        extra_config=(("tex_address", SECOND_ACCOUNT_TEX),),
        extra_env=(("ZCASH_E2E_EPHEMERAL_CHECKS_DUE_NOW", "1"),),
    ),
    "flutter.macos.payment-link-restart": ScenarioSpec(
        name="flutter.macos.payment-link-restart",
        legacy_test_file="integration_test/regtest_payment_link_restart_prepare_test.dart",
        payments=((FIRST_ACCOUNT_UA, 125_000_000),),
        success_markers=("both retained claims recovered and deleted after restart", "All tests passed"),
        birthday_height=2,
        steps=(
            PhaseStep(
                "flutter.macos.payment-link-restart.prepare",
                success_markers=("two Receiving Gift Cards prepared for process restart", "All tests passed"),
                post_mine_blocks=6,
            ),
            PhaseStep(
                "flutter.macos.payment-link-restart.resume",
                success_markers=("both retained claims recovered and deleted after restart", "All tests passed"),
            ),
        ),
    ),
    "flutter.macos.gift-card-tracking": ScenarioSpec(
        name="flutter.macos.gift-card-tracking",
        legacy_test_file="integration_test/regtest_gift_card_tracking_prepare_test.dart",
        payments=((FIRST_ACCOUNT_UA, 125_000_000),),
        success_markers=("All tests passed",),
        birthday_height=2,
        steps=(
            PhaseStep(
                "flutter.macos.gift-card-tracking.prepare",
                success_markers=("All tests passed",),
                post_mine_blocks=200,
            ),
            PhaseStep(
                "flutter.macos.gift-card-tracking.resume",
                success_markers=("All tests passed",),
            ),
        ),
    ),
    "flutter.macos.payment-link-batch-restart": ScenarioSpec(
        name="flutter.macos.payment-link-batch-restart",
        legacy_test_file="integration_test/regtest_payment_link_batch_restart_prepare_test.dart",
        payments=((FIRST_ACCOUNT_UA, 125_000_000),),
        success_markers=("batch restart recovered", "All tests passed"),
        birthday_height=2,
        build_profile="no_lwd_override",
        steps=(
            PhaseStep(
                "flutter.macos.payment-link-batch-restart.prepare",
                success_markers=("batch restart prepared", "All tests passed"),
                post_mine_blocks=6,
            ),
            PhaseStep(
                "flutter.macos.payment-link-batch-restart.resume",
                success_markers=("batch restart recovered", "All tests passed"),
            ),
        ),
    ),
    "flutter.macos.shield-transparent-retry": ScenarioSpec(
        name="flutter.macos.shield-transparent-retry",
        legacy_test_file="integration_test/regtest_shield_transparent_retry_test.dart",
        payments=(),
        success_markers=("All tests passed",),
        birthday_height=2,
        build_profile="no_lwd_override",
        uses_driver=True,
        extra_config=(("start_fallback_proxy_on_9067", True),),
    ),
    "flutter.macos.fallback-endpoint": ScenarioSpec(
        name="flutter.macos.fallback-endpoint",
        legacy_test_file="integration_test/regtest_fallback_endpoint_test.dart",
        payments=((FIRST_ACCOUNT_UA, 125_000_000),),
        success_markers=("shielded balance synced through fallback", "All tests passed"),
        birthday_height=2,
        build_profile="no_lwd_override",
        extra_config=(("start_fallback_proxy_on_9067", True),),
    ),
    "flutter.macos.custom-endpoint-no-fallback": ScenarioSpec(
        name="flutter.macos.custom-endpoint-no-fallback",
        legacy_test_file="integration_test/regtest_custom_endpoint_no_fallback_test.dart",
        payments=(),
        success_markers=("custom endpoint failed without fallback toast", "All tests passed"),
        birthday_height=2,
        build_profile="no_lwd_override",
    ),
    "flutter.macos.sync-startup-stall-recovery": ScenarioSpec(
        name="flutter.macos.sync-startup-stall-recovery",
        legacy_test_file="integration_test/regtest_sync_startup_stall_recovery_test.dart",
        payments=(),
        success_markers=("stalled UTXO stream recovered on the healthy retry", "All tests passed"),
        birthday_height=2,
        build_profile="no_lwd_override",
    ),
    "flutter.ios.create-sync": ScenarioSpec(
        name="flutter.ios.create-sync",
        legacy_test_file="integration_test/regtest_mobile_create_sync_test.dart",
        payments=(),
        success_markers=("sync completed", "All tests passed"),
        platform="ios",
        birthday_height=2,
    ),
    "flutter.ios.import-sync": ScenarioSpec(
        name="flutter.ios.import-sync",
        legacy_test_file="integration_test/regtest_mobile_import_sync_test.dart",
        payments=((FIRST_ACCOUNT_UA, 125_000_000),),
        success_markers=("All tests passed",),
        platform="ios",
        birthday_height=2,
    ),
    "flutter.ios.account-management": ScenarioSpec(
        name="flutter.ios.account-management",
        legacy_test_file="integration_test/regtest_mobile_account_management_test.dart",
        payments=(),
        success_markers=("new passcode authorized last-account reset", "All tests passed"),
        platform="ios",
        birthday_height=2,
    ),
    "flutter.ios.multi-account-send": ScenarioSpec(
        name="flutter.ios.multi-account-send",
        legacy_test_file="integration_test/regtest_mobile_multi_account_send_test.dart",
        payments=((FIRST_ACCOUNT_UA, 125_000_000),),
        success_markers=("first account sent activity matched", "All tests passed"),
        platform="ios",
        birthday_height=2,
    ),
    "flutter.ios.mempool-receive": ScenarioSpec(
        name="flutter.ios.mempool-receive",
        legacy_test_file="integration_test/regtest_mobile_mempool_receive_test.dart",
        payments=((FIRST_ACCOUNT_UA, 125_000_000),),
        success_markers=("All tests passed",),
        platform="ios",
        birthday_height=2,
        uses_driver=True,
    ),
    "flutter.ios.payment-uri-send": ScenarioSpec(
        name="flutter.ios.payment-uri-send",
        legacy_test_file="integration_test/regtest_mobile_payment_uri_send_test.dart",
        payments=((FIRST_ACCOUNT_UA, 125_000_000),),
        success_markers=("first account sent activity matched", "All tests passed"),
        platform="ios",
        birthday_height=2,
    ),
    "flutter.ios.payment-link-round-trip": ScenarioSpec(
        name="flutter.ios.payment-link-round-trip",
        legacy_test_file="integration_test/regtest_mobile_payment_link_round_trip_test.dart",
        payments=((FIRST_ACCOUNT_UA, 125_000_000),),
        success_markers=("mobile payment-link round trip completed", "All tests passed"),
        platform="ios",
        birthday_height=2,
    ),
    "flutter.ios.fallback-endpoint": ScenarioSpec(
        name="flutter.ios.fallback-endpoint",
        legacy_test_file="integration_test/regtest_mobile_fallback_endpoint_test.dart",
        payments=((FIRST_ACCOUNT_UA, 125_000_000),),
        success_markers=("shielded balance synced through fallback", "All tests passed"),
        platform="ios",
        birthday_height=2,
        build_profile="no_lwd_override",
        extra_config=(("start_fallback_proxy_on_9067", True),),
    ),
}

RUST_CASES: dict[str, tuple[str, str]] = {
    "rust.send.basic": ("regtest_send", "funded_wallet_can_send_to_second_wallet"),
    "rust.send.second-account": ("regtest_send", "imported_second_account_can_send_using_its_own_seed"),
    "rust.receive.sync": ("regtest_receive_sync", "create_wallet_receives_funds_and_syncs_balance"),
    "rust.import.historical-birthday": (
        "regtest_import",
        "import_wallet_with_historical_birthday_recovers_existing_funds",
    ),
    "rust.import.future-birthday": (
        "regtest_import",
        "import_wallet_with_future_birthday_does_not_rescan_old_receive",
    ),
    "rust.multi-account.orphaned-range": (
        "regtest_multi_account",
        "sync_start_rescues_wallet_stuck_by_orphaned_historical_scan_range",
    ),
    "rust.multi-account.deleted-range": (
        "regtest_multi_account",
        "sync_completes_when_deleted_account_left_scanned_range_below_birthday",
    ),
    "rust.multi-account.late-add-history-future": (
        "regtest_multi_account",
        "adding_second_account_after_tip_sync_recovers_historical_and_future_funds",
    ),
    "rust.multi-account.tip-birthday-history": (
        "regtest_multi_account",
        "late_added_account_with_tip_birthday_still_recovers_historical_funds",
    ),
    "rust.multi-account.two-before-sync": (
        "regtest_multi_account",
        "two_new_accounts_added_before_single_sync_are_both_recovered",
    ),
    "rust.multi-account.preserve-history": (
        "regtest_multi_account",
        "existing_account_history_is_unchanged_when_new_account_is_added",
    ),
    "rust.multi-account.isolated-balances": (
        "regtest_multi_account",
        "multi_account_sync_keeps_balances_isolated_per_account",
    ),
    "rust.multi-account.idempotent-sync": (
        "regtest_multi_account",
        "repeated_sync_is_idempotent_for_multi_account_wallet",
    ),
}

DISALLOWED_PROXY_PATTERNS = ("preset", "fallback")


def validate_proxy_eligibility(scenario_name: str, *, build_profile: str = "default") -> None:
    if build_profile == "no_lwd_override":
        return
    lowered = scenario_name.lower()
    for token in DISALLOWED_PROXY_PATTERNS:
        if token in lowered:
            raise ValueError(
                f"Scenario '{scenario_name}' exercises {token} endpoint behavior "
                "and must not run with ZCASH_E2E_LIGHTWALLETD_URL override "
                "(use build_profile='no_lwd_override')."
            )


def _quiet_prefix(quiet: bool) -> list[str]:
    return ["nice", "-n", "10"] if quiet else []


def _base_env(quiet: bool) -> dict[str, str]:
    env = os.environ.copy()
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


def compute_source_fingerprint(root: Path) -> str:
    """Fast fingerprint of HEAD + dirty/untracked tracked-tree state (~20ms).

    Ensures prebuilt app reuse never silently runs a stale binary after a
    Dart/Rust/macOS edit, while allowing 0s build skip when the tree is unchanged.
    """
    h = hashlib.sha256()
    try:
        head = subprocess.check_output(
            ["git", "rev-parse", "HEAD"], cwd=root, text=True, stderr=subprocess.DEVNULL
        ).strip()
        status = subprocess.check_output(
            [
                "git",
                "status",
                "--porcelain=v1",
                "-uall",
                "--",
                "lib",
                "integration_test",
                "rust/src",
                "rust/Cargo.toml",
                "rust/Cargo.lock",
                "macos",
                "pubspec.lock",
            ],
            cwd=root,
            text=True,
            stderr=subprocess.DEVNULL,
        )
    except (OSError, subprocess.CalledProcessError):
        return f"no-git-{time.time_ns()}"

    h.update(head.encode("utf-8"))
    h.update(b"\0")
    for line in sorted(status.splitlines()):
        # Ignore FlavorOverrides.xcconfig itself; bundle_id is already in build_key.
        rel = line[3:].strip()
        if rel == "macos/Runner/Configs/FlavorOverrides.xcconfig":
            continue
        h.update(line.encode("utf-8"))
        h.update(b"\0")
        file_path = root / rel
        if file_path.is_file():
            st = file_path.stat()
            h.update(f"{st.st_size}:{st.st_mtime_ns}".encode("utf-8"))
            h.update(b"\0")
    return h.hexdigest()


def compute_build_key(
    *,
    target: str,
    bundle_id: str,
    defines: list[str],
    source_fingerprint: str = "",
) -> str:
    payload = json.dumps(
        {
            "target": target,
            "bundle_id": bundle_id,
            "defines": sorted(defines),
            "source_fingerprint": source_fingerprint,
        },
        sort_keys=True,
    ).encode("utf-8")
    return hashlib.sha256(payload).hexdigest()


def should_skip_prebuilt_build(
    *,
    app_path: Path,
    stamp_path: Path,
    build_key: str,
    force_build: bool,
    skip_build: bool,
) -> bool:
    if force_build:
        return False
    if not app_path.exists():
        if skip_build:
            raise FileNotFoundError(f"--skip-build set, but {app_path} does not exist")
        return False
    if skip_build:
        return True
    if not stamp_path.exists():
        return False
    try:
        stamp = json.loads(stamp_path.read_text())
    except (OSError, json.JSONDecodeError):
        return False
    return stamp.get("build_key") == build_key


def write_build_stamp(stamp_path: Path, build_key: str, *, target: str, bundle_id: str) -> None:
    stamp_path.parent.mkdir(parents=True, exist_ok=True)
    stamp_path.write_text(
        json.dumps(
            {
                "build_key": build_key,
                "target": target,
                "bundle_id": bundle_id,
                "built_at": time.time(),
            },
            indent=2,
        )
        + "\n"
    )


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
        raise SystemExit(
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
    if pkg_cfg.exists():
        return 0.0
    t0 = time.monotonic()
    subprocess.run(
        [*_quiet_prefix(quiet), "fvm", "flutter", "pub", "get"],
        cwd=ROOT,
        env=_base_env(quiet),
        check=True,
    )
    return round(time.monotonic() - t0, 3)


def _cached_profile_app(platform: str, profile: str) -> Path:
    # Keep the original .app basename ("Runner.app" / "Vizor.app") because
    # Flutter's iOS simulator log stream predicate matches processImagePath
    # against the .app directory name rather than CFBundleExecutable.
    if platform == "ios":
        return IOS_PREBUILT_CACHE_DIR / profile / "Runner.app"
    return PREBUILT_CACHE_DIR / profile / "Vizor.app"


def _cached_profile_stamp(platform: str, profile: str) -> Path:
    if platform == "ios":
        return IOS_PREBUILT_CACHE_DIR / f".e2e_prebuilt_stamp_{profile}.json"
    return PREBUILT_CACHE_DIR / f".e2e_prebuilt_stamp_{profile}.json"


def _copy_app_bundle_cow(src: Path, dst: Path) -> None:
    dst.parent.mkdir(parents=True, exist_ok=True)
    if dst.exists():
        subprocess.run(["rm", "-rf", str(dst)], check=True)
    # APFS clonefile copy (-cR) is instantaneous and consumes zero extra disk.
    res = subprocess.run(["cp", "-cR", str(src), str(dst)], capture_output=True)
    if res.returncode != 0:
        subprocess.run(["cp", "-R", str(src), str(dst)], check=True)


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
) -> dict[str, object]:
    target = IOS_SUITE_TARGET if platform == "ios" else SUITE_TARGET
    built_app = IOS_PREBUILT_APP if platform == "ios" else PREBUILT_APP
    defines = [
        "ZCASH_DEFAULT_NETWORK=regtest",
        "VIZOR_PAYMENT_LINK_REGTEST_ENABLED=true",
        "VIZOR_DEEPLINK_BASE_URL=https://link-dev.vizor.cash",
        f"ZCASH_E2E_ZCASHD_RPC_URL={ports.rpc_url}",
        f"ZCASH_E2E_CONTROL_URL={ports.control_url}",
        f"ZCASH_E2E_DRIVER_URL={ports.driver_url}",
    ]
    if platform == "ios":
        defines.append("VIZOR_FORM_FACTOR=mobile")
    else:
        defines.append("VIZOR_E2E_HIDDEN_WINDOW=true")
        defines.append("ZCASH_E2E_FIRST_UNLOCK_MNEMONIC_KEYCHAIN=true")

    if build_profile == "default":
        defines.append(f"ZCASH_E2E_LIGHTWALLETD_URL={ports.lwd_url}")
    elif build_profile != "no_lwd_override":
        raise ValueError(f"unknown build_profile: {build_profile}")

    cached_app = _cached_profile_app(platform, build_profile)
    cached_stamp = _cached_profile_stamp(platform, build_profile)
    build_key = compute_build_key(
        target=target,
        bundle_id=bundle_id if platform == "macos" else "ios-sim",
        defines=defines,
        source_fingerprint=compute_source_fingerprint(ROOT),
    )
    if should_skip_prebuilt_build(
        app_path=cached_app,
        stamp_path=cached_stamp,
        build_key=build_key,
        force_build=force_build,
        skip_build=skip_build,
    ):
        return {
            "platform": platform,
            "profile": build_profile,
            "app_path": str(cached_app),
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
    _copy_app_bundle_cow(built_app, cached_app)
    write_build_stamp(
        cached_stamp,
        build_key,
        target=target,
        bundle_id=bundle_id if platform == "macos" else "ios-sim",
    )
    return {
        "platform": platform,
        "profile": build_profile,
        "app_path": str(cached_app),
        "skipped": False,
        "build_s": elapsed,
        "relinked_rust": detect_rust_relink(output),
        "sccache_delta": diff_sccache_stats(scc_before, scc_after),
        "build_key": build_key[:12],
        "log": str(log_path),
    }


def run_prebuilt_suite(
    *,
    scenarios: list[ScenarioSpec],
    backends: list[str],
    lane: int,
    quiet: bool,
    force_build: bool,
    skip_build: bool,
    keep_override: bool,
    continue_on_error: bool = False,
    ios_udid: str | None = None,
) -> dict[str, object]:
    for spec in scenarios:
        validate_proxy_eligibility(spec.name, build_profile=spec.build_profile)

    ports = LanePorts.for_lane(lane)
    bundle_id = f"com.keplr.vizor.e2e.lane{lane}"
    session_dir = ROOT / ".regtest-logs" / f"suite-prebuilt-{uuid.uuid4().hex[:10]}"
    session_dir.mkdir(mode=0o700, parents=True)

    t_suite = time.monotonic()
    pub_s = ensure_pub_ready(quiet=quiet)
    funder, funder_build_s = build_funder(quiet=quiet)

    results: list[dict[str, object]] = []
    builds_by_key: dict[str, dict[str, object]] = {}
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
                log_dir=session_dir,
            )
            builds_by_key[f"{platform}:{profile}"] = build_info
            print(
                f"[prebuilt:{platform}:{profile}] build_s={build_info['build_s']} "
                f"skipped={build_info['skipped']} relinked_rust={build_info['relinked_rust']}",
                flush=True,
            )

        with _maybe_ios_sim() as active_ios_udid, LaneProxy(ports) as proxy:
            for backend_name in backends:
                backend = BACKENDS[backend_name]
                for spec in scenarios:
                    case_dir = session_dir / f"{backend_name}-{spec.name.replace('.', '_')}"
                    case_dir.mkdir(mode=0o700, parents=True)
                    timings: dict[str, float] = {}
                    t_case = time.monotonic()
                    bkey = f"{spec.platform}:{spec.build_profile}"
                    app_binary = Path(str(builds_by_key[bkey]["app_path"]))
                    device_id = active_ios_udid if spec.platform == "ios" else "macos"
                    steps = spec.steps or (
                        PhaseStep(spec.name, success_markers=spec.success_markers),
                    )
                    print(
                        f"[prebuilt:{bkey}] running {spec.name} "
                        f"({len(steps)} step(s)) on {backend_name} ({case_dir})",
                        flush=True,
                    )
                    status = "passed"
                    error_msg: str | None = None
                    with chain(backend, case_dir, timings=timings) as endpoints:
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
                                    nu7_height=int(endpoints.get("VIZOR_E2E_NU7", 0xFFFFFFFF)),
                                    nu8_height=int(endpoints.get("VIZOR_E2E_NU8", 0xFFFFFFFF)),
                                    pq_height=int(endpoints.get("VIZOR_E2E_PQ", 0xFFFFFFFF)),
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
                                step_s, _ = run_logged_command(
                                    drive_cmd,
                                    case_dir / log_name,
                                    env=drive_env,
                                    timeout=1200,
                                    success_markers=step.success_markers,
                                )
                                total_app_run_s += step_s
                                if step.post_mine_blocks > 0:
                                    driver.mine(step.post_mine_blocks)
                            timings["app_run_s"] = round(total_app_run_s, 3)
                        except SystemExit as exc:
                            status = "failed"
                            error_msg = str(exc)
                            if not continue_on_error:
                                raise
                        finally:
                            proxy.clear_run()
                            if fallback_forwarder is not None:
                                fallback_forwarder.stop()
                    timings["case_total_s"] = round(time.monotonic() - t_case, 3)
                    tag = "PASS" if status == "passed" else "FAIL"
                    print(
                        f"[prebuilt:{bkey}] {tag} {spec.name} ({backend_name}) "
                        f"app_run={timings.get('app_run_s', 0)}s case_total={timings['case_total_s']}s "
                        f"chain={round(timings.get('compose_up_s',0)+timings.get('node_ready_s',0)+timings.get('chain_bootstrap_s',0)+timings.get('lwd_sync_s',0), 2)}s "
                        f"funding={timings.get('funding_s',0)}s teardown={timings.get('teardown_s',0)}s",
                        flush=True,
                    )
                    entry: dict[str, object] = {
                        "scenario": spec.name,
                        "backend": backend_name,
                        "platform": spec.platform,
                        "build_profile": spec.build_profile,
                        "status": status,
                        "log_dir": str(case_dir),
                        "timings": timings,
                    }
                    if error_msg is not None:
                        entry["error"] = error_msg.splitlines()[0]
                    results.append(entry)

    return {
        "mode": "prebuilt",
        "pub_s": pub_s,
        "funder_build_s": funder_build_s,
        "builds": builds_by_key,
        "cases": results,
        "suite_total_s": round(time.monotonic() - t_suite, 3),
    }


def run_legacy_suite(
    *,
    scenarios: list[ScenarioSpec],
    backends: list[str],
    quiet: bool,
) -> dict[str, object]:
    """Runs traditional per-case `fvm flutter test` with ephemeral ports for A/B profiling."""
    session_dir = ROOT / ".regtest-logs" / f"suite-legacy-{uuid.uuid4().hex[:10]}"
    session_dir.mkdir(mode=0o700, parents=True)

    t_suite = time.monotonic()
    funder, funder_build_s = build_funder(quiet=quiet)
    results: list[dict[str, object]] = []

    for backend_name in backends:
        backend = BACKENDS[backend_name]
        for spec in scenarios:
            case_dir = session_dir / f"{backend_name}-{spec.name.replace('.', '_')}"
            case_dir.mkdir(mode=0o700, parents=True)
            timings: dict[str, float] = {}
            t_case = time.monotonic()
            print(f"[legacy] running {spec.name} on {backend_name} ({case_dir})", flush=True)
            scc_before = read_sccache_stats()
            with chain(backend, case_dir, timings=timings) as endpoints:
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
                relinked = detect_rust_relink(output)
            scc_after = read_sccache_stats()
            timings["case_total_s"] = round(time.monotonic() - t_case, 3)
            print(
                f"[legacy] PASS {spec.name} ({backend_name}) "
                f"wallet_total={timings['wallet_total_s']}s case_total={timings['case_total_s']}s "
                f"chain={round(timings.get('compose_up_s',0)+timings.get('node_ready_s',0)+timings.get('chain_bootstrap_s',0)+timings.get('lwd_sync_s',0), 2)}s "
                f"funding={timings.get('funding_s',0)}s teardown={timings.get('teardown_s',0)}s",
                flush=True,
            )
            results.append(
                {
                    "scenario": spec.name,
                    "backend": backend_name,
                    "log_dir": str(case_dir),
                    "relinked_rust": relinked,
                    "sccache_delta": diff_sccache_stats(scc_before, scc_after),
                    "timings": timings,
                }
            )

    return {
        "mode": "legacy",
        "funder_build_s": funder_build_s,
        "cases": results,
        "suite_total_s": round(time.monotonic() - t_suite, 3),
    }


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
    *,
    case_names: list[str],
    backends: list[str],
    quiet: bool,
) -> dict[str, object]:
    session_dir = ROOT / ".regtest-logs" / f"suite-rust-{uuid.uuid4().hex[:10]}"
    session_dir.mkdir(mode=0o700, parents=True)
    t_suite = time.monotonic()

    funder: str | None = None
    funder_build_s = 0.0
    if "zakura" in backends:
        funder, funder_build_s = build_funder(quiet=quiet)

    targets = {RUST_CASES[name][0] for name in case_names}
    binaries, rust_build_s = build_rust_test_binaries(targets, quiet=quiet)
    print(f"[rust] built {len(binaries)} test bin(s) in {rust_build_s}s", flush=True)

    results: list[dict[str, object]] = []
    for backend_name in backends:
        backend = BACKENDS[backend_name]
        for case_name in case_names:
            target, test_fn = RUST_CASES[case_name]
            case_dir = session_dir / f"{backend_name}-{case_name.replace('.', '_')}"
            case_dir.mkdir(mode=0o700, parents=True)
            timings: dict[str, float] = {}
            t_case = time.monotonic()
            print(f"[rust] running {case_name} on {backend_name} ({case_dir})", flush=True)
            with chain(backend, case_dir, timings=timings) as endpoints:
                env = _base_env(quiet)
                env.update(endpoints)
                if funder is not None:
                    env["VIZOR_E2E_FUNDER"] = funder
                test_s, _ = run_logged_command(
                    [binaries[target], "--ignored", "--exact", test_fn, "--nocapture"],
                    case_dir / "wallet.log",
                    env=env,
                    timeout=600,
                    success_markers=("test result: ok. 1 passed;",),
                )
                timings["test_run_s"] = test_s
            timings["case_total_s"] = round(time.monotonic() - t_case, 3)
            print(
                f"[rust] PASS {case_name} ({backend_name}) "
                f"test_run={timings['test_run_s']}s case_total={timings['case_total_s']}s",
                flush=True,
            )
            results.append(
                {
                    "scenario": case_name,
                    "backend": backend_name,
                    "log_dir": str(case_dir),
                    "timings": timings,
                }
            )

    return {
        "mode": "rust",
        "funder_build_s": funder_build_s,
        "rust_build_s": rust_build_s,
        "cases": results,
        "suite_total_s": round(time.monotonic() - t_suite, 3),
    }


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
    parser.add_argument("--force-build", action="store_true")
    parser.add_argument("--skip-build", action="store_true")
    parser.add_argument("--keep-override", action="store_true")
    parser.add_argument("--continue-on-error", action="store_true")
    parser.add_argument("--ios-udid", default=None, help="Explicit iOS simulator UDID.")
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

    backends = [b.strip() for b in args.backends.split(",") if b.strip()]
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

    rust_selected = [n for n in expanded if n in RUST_CASES]
    flutter_selected: list[ScenarioSpec] = []
    for name in expanded:
        if name in RUST_CASES:
            continue
        if name not in SCENARIOS:
            raise SystemExit(
                f"unknown scenario: {name} (expected one of {', '.join([*RUST_CASES, *SCENARIOS])})"
            )
        flutter_selected.append(SCENARIOS[name])

    sections: list[dict[str, object]] = []
    if rust_selected:
        sections.append(
            run_rust_suite(
                case_names=rust_selected,
                backends=backends,
                quiet=args.quiet,
            )
        )
    if flutter_selected:
        if args.mode == "prebuilt":
            sections.append(
                run_prebuilt_suite(
                    scenarios=flutter_selected,
                    backends=backends,
                    lane=args.lane,
                    quiet=args.quiet,
                    force_build=args.force_build,
                    skip_build=args.skip_build,
                    keep_override=args.keep_override,
                    continue_on_error=args.continue_on_error,
                    ios_udid=args.ios_udid,
                )
            )
        else:
            sections.append(
                run_legacy_suite(
                    scenarios=flutter_selected,
                    backends=backends,
                    quiet=args.quiet,
                )
            )

    report: dict[str, object] = sections[0] if len(sections) == 1 else {"suites": sections}

    rendered = json.dumps(report, indent=2)
    print(rendered, flush=True)
    if args.report_json:
        args.report_json.parent.mkdir(parents=True, exist_ok=True)
        args.report_json.write_text(rendered + "\n")
    return 0


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, signal.default_int_handler)
    raise SystemExit(main())
