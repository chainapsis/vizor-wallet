"""Scenario catalog and selection constraints for the dual-backend runner."""
from __future__ import annotations

from dataclasses import dataclass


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

# The public Vault protocol has no Regtest network. These run once per
# invocation, with a captured Testnet broadcast, independently of node count.
VAULT_CASES = (
    "vault.connect",
    "vault.orchard",
    "vault.ironwood",
    "vault.bonsai",
    "vault.tex",
    "vault.gift-card",
    "vault.recovery",
)

SCENARIOS: dict[str, ScenarioSpec] = {
    "flutter.macos.vault-network": ScenarioSpec(
        name="flutter.macos.vault-network",
        legacy_test_file="integration_test/regtest_vault_network_test.dart",
        payments=(),
        success_markers=("Vault rejected on Regtest", "All tests passed"),
        uses_driver=True,
    ),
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
    "flutter.macos.mempool-expiry": ScenarioSpec(
        name="flutter.macos.mempool-expiry",
        legacy_test_file="integration_test/regtest_mempool_receive_history_test.dart",
        payments=(),
        success_markers=("history matched expired receive tx", "All tests passed"),
        uses_driver=True,
    ),
    "flutter.macos.payment-link-recovery": ScenarioSpec(
        name="flutter.macos.payment-link-recovery",
        legacy_test_file="integration_test/regtest_payment_link_failure_prepare_test.dart",
        payments=((FIRST_ACCOUNT_UA, 125_000_000),),
        success_markers=("both Gift Card claims survived retry and reorg finality", "All tests passed"),
        build_profile="no_lwd_override",
        uses_driver=True,
        steps=(
            PhaseStep("flutter.macos.payment-link-recovery.prepare", ("uncertain and accepted Gift Card claims prepared for restart", "All tests passed"), 5),
            PhaseStep("flutter.macos.payment-link-recovery.resume", ("both Gift Card claims survived retry and reorg finality", "All tests passed")),
        ),
    ),
    "flutter.macos.gift-card-competition": ScenarioSpec(
        name="flutter.macos.gift-card-competition",
        legacy_test_file="integration_test/regtest_gift_card_competition_test.dart",
        payments=((FIRST_ACCOUNT_UA, 125_000_000),),
        success_markers=("SCENARIO 3 PASS", "All tests passed"),
        build_profile="no_lwd_override",
        uses_driver=False,
        steps=(
            PhaseStep("flutter.macos.gift-card-competition.prepare", ("SCENARIO 1 PASS", "All tests passed"), 0),
            PhaseStep("flutter.macos.gift-card-competition.resume", ("SCENARIO 3 PASS", "All tests passed")),
        ),
    ),
    "flutter.macos.gift-card-response-loss": ScenarioSpec(
        name="flutter.macos.gift-card-response-loss",
        legacy_test_file="integration_test/regtest_gift_card_response_prepare_test.dart",
        payments=((FIRST_ACCOUNT_UA, 125_000_000),),
        success_markers=("SCENARIO 2 PASS", "All tests passed"),
        build_profile="no_lwd_override",
        uses_driver=False,
        steps=(
            PhaseStep("flutter.macos.gift-card-response-loss.prepare", ("SCENARIO 2 PREPARED", "All tests passed"), 0),
            PhaseStep("flutter.macos.gift-card-response-loss.resume", ("SCENARIO 2 PASS", "All tests passed")),
        ),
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
    "flutter.macos.slow-height-fallback": ScenarioSpec(
        name="flutter.macos.slow-height-fallback",
        legacy_test_file="integration_test/regtest_slow_height_fallback_test.dart",
        payments=((FIRST_ACCOUNT_UA, 125_000_000),),
        success_markers=("All tests passed",),
        birthday_height=2,
        build_profile="no_lwd_override",
        uses_driver=True,
        extra_config=(
            ("start_fallback_proxy_on_9067", True),
            ("unified_address", FIRST_ACCOUNT_UA),
        ),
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
    "flutter.ios.slow-height-fallback": ScenarioSpec(
        name="flutter.ios.slow-height-fallback",
        legacy_test_file="integration_test/regtest_mobile_slow_height_fallback_test.dart",
        payments=((FIRST_ACCOUNT_UA, 125_000_000),),
        success_markers=("All tests passed",),
        platform="ios",
        birthday_height=2,
        build_profile="no_lwd_override",
        uses_driver=True,
        extra_config=(
            ("start_fallback_proxy_on_9067", True),
            ("unified_address", FIRST_ACCOUNT_UA),
        ),
    ),
}

# These tests assert a single payment of an exact amount on both nodes.
EXACT_PAYMENT_CASES = {
    "rust.import.passphrase": (
        "regtest_import",
        "bip39_passphrase_import_recovers_funds_sent_to_independently_derived_address",
    ),
    "rust.import.incremental": (
        "regtest_import",
        "import_wallet_then_receive_new_funds_after_sync_updates_correctly",
    ),
    "rust.import.fresh-db": (
        "regtest_import",
        "same_mnemonic_imported_into_fresh_db_matches_original_ua_and_balance",
    ),
    "rust.gift-card.tracking": (
        "regtest_gift_card_tracking",
        "observer_scans_multiple_view_only_accounts_and_retires_only_used_card",
    ),
    "rust.gift-card.empty-db": (
        "regtest_gift_card_tracking",
        "observer_reuses_empty_db_without_scanning_idle_gap",
    ),
    "rust.gift-card.competition": (
        "regtest_payment_link_competition",
        "one_card_two_claimants_preserve_and_resolve_losing_transaction",
    ),
}

# Zebra 8 can run the same Rust test with and without a Sapling freeze.
SAPLING_CASES = {"rust.sapling.freeze": True, "rust.sapling.open": False}

RUST_CASES: dict[str, tuple[str, str]] = {
    **EXACT_PAYMENT_CASES,
    **dict.fromkeys(SAPLING_CASES, (
        "sapling_regtest_migration", "sapling_moves_to_ironwood_until_the_pool_freezes",
    )),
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


def validate_legacy_eligibility(spec: ScenarioSpec) -> None:
    if (
        spec.platform != "macos" or spec.steps or spec.build_profile != "default"
        or spec.uses_driver or spec.pre_mine_blocks or spec.extra_config or spec.extra_env
    ):
        raise ValueError(f"legacy cannot reproduce {spec.name}, use --mode prebuilt")
