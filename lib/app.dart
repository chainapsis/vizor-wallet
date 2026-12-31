import 'src/features/quantum_safe/post_quantum_routes.dart';
import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:go_router/go_router.dart';
import 'package:desktop_window_bootstrap/desktop_window_bootstrap.dart';
import 'package:url_launcher/url_launcher.dart';

import 'src/core/input/caps_lock_monitor.dart';
import 'src/core/feedback/app_review.dart';
import 'src/core/feedback/app_review_host.dart';
import 'src/core/input/app_password_input_source.dart';
import 'src/app_bootstrap.dart';
import 'src/providers/wallet_pir_server_provider.dart';
import 'src/providers/account_provider.dart';
import 'src/providers/home_announcement_provider.dart';
import 'src/core/lifecycle/signing_shutdown_host.dart';
import 'src/core/lifecycle/app_shutdown_signal.dart';
import 'src/core/config/swap_feature_config.dart';
import 'src/core/config/network_config.dart';
import 'src/core/layout/app_layout.dart';
import 'src/core/layout/mobile/mobile_window_policy.dart';
import 'src/core/navigation/mobile_exit_back_guard.dart';
import 'src/core/navigation/mobile_onboarding_routes.dart';
import 'src/core/navigation/mobile_routes.dart';
import 'src/core/navigation/mobile_sidebar_route_observer.dart';
import 'src/core/navigation/route_owned_redirect.dart';
import 'src/core/navigation/incoming_link_dispatch.dart';
import 'src/core/navigation/incoming_link_entry_policy.dart';
import 'src/core/navigation/external_action_guard_provider.dart';
import 'src/core/navigation/payment_uri_drain_policy.dart';
import 'src/core/navigation/shared_payment_intake.dart';
import 'src/core/navigation/windows_update_prompt_policy.dart';
import 'src/core/navigation/payload_page_key.dart';
import 'src/core/navigation/swap_composer_session_route_tracker.dart';
import 'src/core/motion/onboarding_motion.dart';
import 'src/core/motion/platform_reduce_motion_scope.dart';
import 'src/core/security/background_auto_lock_host.dart';
import 'src/core/theme/app_theme.dart';
import 'src/core/theme/app_theme_host.dart';
import 'src/core/theme/legacy_material_theme.dart';
import 'src/core/widgets/mobile/mobile_keyboard_toolbar.dart';
import 'src/core/widgets/app_button.dart';
import 'src/core/widgets/app_icon.dart';
import 'src/core/widgets/app_toast.dart';
import 'src/core/widgets/mobile/sync_keep_awake_interaction_listener.dart';
import 'src/core/widgets/mobile/sync_keep_awake_native_host.dart';
import 'src/core/widgets/mobile/sync_keep_awake_privacy_lock_host.dart';
import 'src/core/widgets/network_fallback_toast.dart';
import 'src/core/zcash/zip321_payment_request.dart';
import 'src/features/activity/screens/activity_screen.dart';
import 'src/features/activity/screens/activity_transaction_status_screen.dart';
import 'src/features/activity/screens/swap_activity_detail_screen.dart';
import 'src/features/accounts/screens/accounts_screen.dart';
import 'src/features/address_book/screens/address_book_screen.dart';
import 'src/features/home/screens/home_screen.dart';
import 'src/features/migration/services/ironwood_migration_background_credential_store.dart';
import 'src/features/donation/donation_config.dart';
import 'src/features/donation/screens/donation_screen.dart';
import 'src/features/ledger/ledger_capability.dart';
import 'src/features/ledger/widgets/ledger_bonsai_host.dart';
import 'src/features/ledger/services/ledger_account_service.dart';
import 'src/features/ledger/services/ledger_operation_recovery.dart';
import 'src/features/migration/providers/ironwood_migration_coordinator_provider.dart';
import 'src/features/migration/models/pool_crossing.dart';
import 'src/features/migration/screens/ironwood_migration_flow_screen.dart';
import 'src/features/migration/widgets/ironwood_migration_privacy_lock_host.dart';
import 'src/features/about/screens/about_screen.dart';
import 'src/features/about/screens/mobile/mobile_about_screens.dart';
import 'src/features/onboarding/create/address_types_screen.dart';
import 'src/features/onboarding/create/customise_account_screen.dart';
import 'src/features/onboarding/create/intro_zcash_screen.dart';
import 'src/features/onboarding/create/desktop_gift_education_screen.dart';
import 'src/features/onboarding/create/onboarding_split_view.dart';
import 'src/features/onboarding/create/secret_passphrase_screen.dart';
import 'src/features/onboarding/create/things_to_know_screen.dart';
import 'src/features/onboarding/import/import_secret_passphrase_screen.dart';
import 'src/features/onboarding/import/desktop_import_method_selection_screen.dart';
import 'src/features/onboarding/import/desktop_hardware_selection_screen.dart';
import 'src/features/onboarding/import/desktop_import_navigation.dart';
import 'src/features/onboarding/import/import_split_view.dart';
import 'src/features/onboarding/import/import_wallet_birthday_screen.dart';
import 'src/features/onboarding/keystone/keystone_how_to_connect_screen.dart';
import 'src/features/onboarding/keystone/keystone_onboarding_flow.dart';
import 'src/features/onboarding/keystone/keystone_scan_qr_screen.dart';
import 'src/features/onboarding/keystone/keystone_select_account_screen.dart';
import 'src/features/onboarding/keystone/keystone_wallet_birthday_screen.dart';
import 'src/features/onboarding/ledger/ledger_connect_screen.dart';
import 'src/features/onboarding/ledger/ledger_setup_args.dart';
import 'src/features/onboarding/lost_password_screen.dart';
import 'src/features/onboarding/shared/onboarding_flow_args.dart';
import 'src/features/onboarding/vault/vault_account_scan_screen.dart';
import 'src/features/onboarding/vault/vault_intro_screen.dart';
import 'src/features/onboarding/vault/vault_onboarding_flow.dart';
import 'src/features/onboarding/vault/vault_account_confirmation_screen.dart';
import 'src/features/onboarding/vault/vault_wallet_birthday_screen.dart';
import 'src/features/onboarding/shared/account_persona_draft.dart';
import 'src/features/onboarding/shared/set_password_screen.dart';
import 'src/features/onboarding/storage_unavailable_screen.dart';
import 'src/features/onboarding/mobile/mobile_unlock_screen.dart';
import 'src/features/onboarding/unlock_screen.dart';
import 'src/features/onboarding/welcome.dart';
import 'src/features/onboarding/providers/welcome_network_settings_provider.dart';
import 'src/features/pay/screens/pay_screen.dart';
import 'src/features/swap/providers/swap_state_provider.dart';
import 'src/features/payment_links/widgets/gift_claim_failure_toast_listener.dart';
import 'src/features/payment_links/models/vizor_payment_link.dart';
import 'src/features/payment_links/providers/payment_link_cards_provider.dart';
import 'src/features/payment_links/providers/payment_link_claim_coordinator_provider.dart';
import 'src/features/payment_links/providers/payment_link_intake_provider.dart';
import 'src/features/payment_links/providers/gift_claim_flow_provider.dart';
import 'src/features/payment_links/screens/gift_claim_screen.dart';
import 'src/features/payment_links/screens/desktop_payment_link_scan_screen.dart';
import 'src/features/send/screens/payment_request_scan_screen.dart';
import 'src/features/payment_links/screens/desktop_gift_password_screen.dart';
import 'src/features/payment_links/screens/payment_links_screen.dart';
import 'src/features/payment_links/services/payment_link_entry_policy.dart';
import 'src/features/receive/screens/receive_screen.dart';
import 'src/features/receive/widgets/receive_address_widgets.dart';
import 'src/features/send/screens/keystone_send_scan_screen.dart';
import 'src/features/send/models/send_prefill_args.dart';
import 'src/features/send/screens/send_review_screen.dart';
import 'src/features/send/screens/send_screen.dart';
import 'src/features/send/screens/send_status_screen.dart';
import 'src/features/send/widgets/payment_request_host.dart';
import 'src/features/send/services/send_flow.dart'
    show
        SendReviewArgs,
        resolveSendReviewRoutePayload,
        resolveSendStatusRoutePayload,
        SendStatusRoutePayloadObserver,
        sendStatusRoutePayloadProvider,
        sendStatusTerminalProvider;
import 'src/features/settings/screens/wallet_pir_endpoint_screen.dart';
import 'src/features/settings/screens/settings_screen.dart';
import 'src/features/settings/screens/settings_change_password_screen.dart';
import 'src/features/settings/screens/settings_endpoint_screen.dart';
import 'src/features/settings/screens/settings_explorer_screen.dart';
import 'src/features/settings/screens/settings_seed_phrase_screen.dart';
import 'src/features/settings/screens/settings_uninstall_screen.dart';
import 'src/features/settings/screens/settings_viewing_key_screen.dart';
import 'src/features/settings/settings_platform.dart';
import 'src/features/settings/widgets/windows_update_download_flow.dart';
import 'src/features/updates/release_notes_dialog.dart';
import 'src/features/wallet_link/screens/wallet_link_desktop_screen.dart';
import 'src/features/swap/models/swap_activity_navigation.dart';
import 'src/features/swap/screens/swap_review_screen.dart';
import 'src/features/swap/screens/swap_screen.dart';
import 'src/features/voting/screens/keystone_voting_scan_screen.dart';
import 'src/features/voting/screens/voting_polls_screen.dart';
import 'src/features/voting/screens/voting_proposal_detail_screen.dart';
import 'src/features/voting/screens/voting_results_screen.dart';
import 'src/features/voting/screens/voting_review_screen.dart';
import 'src/features/voting/screens/voting_request_modal.dart';
import 'src/features/voting/voting_request_link.dart';
import 'src/features/voting/voting_routes.dart';
import 'src/features/voting/screens/voting_software_account_guard.dart';
import 'src/features/voting/screens/voting_status_screen.dart';
import 'src/features/voting/screens/voting_submission_confirmation_screen.dart';
import 'src/providers/theme_mode_provider.dart';
import 'src/providers/app_language_provider.dart';
import 'src/core/l10n/app_language.dart';
import 'src/core/l10n/l10n.dart';
import 'src/core/l10n/locale_typography.dart';
import 'src/core/l10n/native_language.dart';
import 'src/providers/app_security_provider.dart';
import 'src/providers/sync_keep_awake_provider.dart';
import 'src/providers/enhance_pir_provider.dart';
import 'src/providers/pq_discovery_provider.dart';
import 'src/features/settings/widgets/pq_discovery_setting.dart';
import 'src/core/storage/app_secure_store.dart'
    show AppSecureStore, kPqDiscoveryModeKey;
import 'src/core/storage/enhance_pir_preference_store.dart';
import 'src/providers/linux_update_provider.dart';
import 'src/providers/network_privacy_provider.dart';
import 'src/providers/rpc_endpoint_failover_provider.dart';
import 'src/providers/rpc_endpoint_provider.dart';
import 'src/providers/router_refresh_provider.dart';
import 'src/providers/migration_send_gate_provider.dart';
import 'src/providers/payment_uri_prefill_provider.dart';
import 'src/providers/shared_payment_inbox_provider.dart';
import 'src/providers/voting/voting_share_tracking_restorer_provider.dart';
import 'src/providers/wallet_provider.dart';
import 'src/providers/windows_update_provider.dart';
import 'src/core/logging/log_redaction.dart';
import 'src/core/storage/secure_storage_diagnostics.dart';
import 'src/core/storage/wallet_paths.dart';
import 'src/core/widgets/linux_keyring_gate.dart';
import 'src/core/storage/linux_keyring_coordinator.dart';
import 'src/features/payment_links/services/gift_claim_setup_coordinator.dart';
import 'src/rust/api/sync.dart' as rust_sync;
import 'src/rust/api/voting.dart' as rust_voting;
import 'src/rust/frb_generated.dart';
import 'src/rust/api/simple.dart' as rust_simple;
import 'src/services/incoming_uri_service.dart';
import 'src/services/shared_payment_service.dart';
import 'src/providers/payment_request_flow_provider.dart';
import 'src/core/layout/mobile/ios_native_tab_bar_root.dart';

/// Prints an app log line. Identifier-shaped values are masked in every build
/// mode; see [redactLogText] for what that does and does not catch.
void log(String message) => printRedactedLog('[zcash] $message');

StreamSubscription<rust_voting.ApiVotingObservability>?
_votingObservabilitySubscription;

/// Mirrors Rust voting observability into the Flutter console.
///
/// Rust `log` records reach os_log (subsystem `frb_user`) and never the
/// `flutter run` console, so without this stream these reports are invisible
/// exactly where a developer is already looking. os_log still receives every
/// line: this is a second sink, not a replacement.
///
/// Registered unconditionally on purpose. Collection is governed on the Rust
/// side by `VOTING_OBSERVABILITY_ENABLED`, so a build with it off simply
/// yields a silent stream — keeping the enable decision in one place instead
/// of splitting it across two languages.
void _startVotingObservabilityLogging() {
  unawaited(_votingObservabilitySubscription?.cancel());
  _votingObservabilitySubscription = rust_voting
      .setVotingObservabilitySink()
      .listen(
        (snapshot) {
          log('voting-obs ${snapshot.context}: ${snapshot.rendered}');
          // Failures are logged separately because the rendered report shows
          // per-stage outcomes without an error category; these carry the
          // SDK's stable `error_kind`, which is the reason a stage failed.
          for (final failure in snapshot.failures) {
            log('voting-obs ${snapshot.context}: FAILED $failure');
          }
        },
        // The stream ending is normal at shutdown; a failure in a debugging
        // aid must never take down the wallet runtime with it.
        onError: (Object error) => log('voting-obs: stream failed: $error'),
      );
}

Future<void> initializeZcashWalletRuntime() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SecureStorageDiagnostics.instance.initialize();
  log('runtime: initializing RustLib');
  await RustLib.init();
  _startVotingObservabilityLogging();
  log('runtime: applying network privacy policy');
  await initializeNetworkPrivacyRuntime();
  await rust_simple.configureFastTestnetMigration(
    enabled: kZcashFastTestnetMigration,
  );
  if (kZcashNu9Devnet) {
    await rust_simple.configureTestnetNu9ActivationHeight(
      height: kZcashTestnetNu9ActivationHeight,
    );
  }
  if (kZcashDefaultNetworkName == ZcashNetwork.regtest.name &&
      kZcashRegtestIronwoodActivationHeight > 1) {
    await rust_simple.configureRegtestIronwoodActivationHeight(
      height: kZcashRegtestIronwoodActivationHeight,
    );
    if (kZcashRegtestNu7ActivationHeight != 0xFFFFFFFF) {
      await rust_simple.configureRegtestNu7ActivationHeight(
        height: kZcashRegtestNu7ActivationHeight,
      );
    }
  }

  if (kZcashDefaultNetworkName == ZcashNetwork.regtest.name &&
      kZcashRegtestNu9ActivationHeight > 0) {
    await rust_simple.configureBonsaiRegtest(
      nu71Height: kZcashRegtestNu8ActivationHeight,
      pqHeight: kZcashRegtestNu8ActivationHeight,
    );
    await rust_simple.configureRegtestNu9ActivationHeight(
      height: kZcashRegtestNu9ActivationHeight,
    );
  }

  // Order matters: window_manager creates and shows the NSWindow inside
  // `initializeDesktopWindow`; the acrylic setup is only effective once
  // that window exists.
  log('runtime: initializing desktop window (no-op on mobile/web)');
  await initializeDesktopWindow();
  if (isDesktopLayoutPlatform) {
    log('runtime: initializing desktop window visuals');
    await DesktopWindowBootstrap.initialize(
      visualStyle: DesktopWindowVisualStyle.opaque,
    );
    if (!Platform.isWindows) {
      await showDesktopWindow();
    }
  }
}

void _applyDiscoveryChoice(
  AppBootstrapState bootstrap,
  void Function(PqDiscoveryMode) apply,
) {
  if (bootstrap.canStartDiscovery) apply(bootstrap.pqDiscoveryMode!);
}

Future<Widget> buildBootstrappedZcashWalletApp({
  List<Override> overrides = const [],
}) async {
  final bootstrap = await loadAppBootstrap();
  await applyEnhancePirPolicy(bootstrap);
  _applyDiscoveryChoice(bootstrap, applyPqDiscoveryMode);
  return BootstrappedZcashWalletApp(
    initialBootstrap: bootstrap,
    overrides: overrides,
  );
}

/// Applies the saved private queries setting to Rust and to native
/// background work before any sync or background preparation can start.
///
/// A blocked bootstrap applies nothing. Its state carries defaults, not the
/// saved preference, so applying it could relax native background work from
/// private to public while the app cannot run. Native keeps its last value, or
/// private when it never received one, and Rust stays public with no sync
/// running until a retried bootstrap succeeds.
///
/// An unreadable setting applies as private for this launch, but is not
/// confirmed, so it never raises the wallet's transparent policy. A saved
/// `true` raises it before native work is applied. Startup lowers it only to
/// finish an explicit opt-out the app did not live to finish: a saved `false`
/// with a persisted opt-out marker. An unreadable marker or setting never
/// lowers. A failed raise or lowering leaves the wallet private; the next
/// sync retries a raise, the next launch a lowering.
///
/// There is one privacy toggle. A saved `false` on a wallet that still
/// requires private recovery (an opt-out whose marker was lost) is shown and
/// applied as an unfinished opt-out: Private queries reads on, private
/// recovery keeps running, and turning the toggle off finishes the opt-out.
///
/// What it applied is recorded in [TransparentPolicyStartup.current] for the
/// providers. Last, it prepares private transparent recovery's companion
/// storage; see [prepareTransparentRecoveryCompanions].
@visibleForTesting
Future<void> applyEnhancePirPolicy(
  AppBootstrapState bootstrap, {
  void Function(bool enabled)? setRustEnabled,
  void Function(bool confirmed)? setPreferenceConfirmed,
  void Function(bool enabled)? setRustSwapPrivacyEnabled,
  TransparentPolicyReconciler? reconcileTransparentPolicy,
  TransparentPolicyReader? readTransparentPolicy,
  TransparentOptOutStore optOutStore =
      const SharedPreferencesTransparentOptOutStore(),
  Future<void> Function(bool enabled)? setNativePrivateRecovery,
  Future<void> Function()? prepareCompanions,
}) async {
  TransparentPolicyStartup.current = const TransparentPolicyStartup();
  if (bootstrap.hasBlockingFailure) {
    log('bootstrap: blocked; leaving private recovery policy unchanged');
    return;
  }
  final saved = bootstrap.enhancePirEnabled;
  var enabled =
      (saved ?? true) && isEnhancePirAvailableForNetwork(bootstrap.network);
  void applyRuntimeSetting() {
    (setRustEnabled ??
        (enabled) => rust_sync.setEnhancePirEnabled(enabled: enabled))(enabled);
    (setPreferenceConfirmed ??
        (confirmed) => rust_sync.setEnhancePirPreferenceConfirmed(
          confirmed: confirmed,
        ))(saved != null);
    // Rust issues new swap addresses only with NEAR swap privacy on. An
    // unreadable setting blocks those quotes until the user chooses it again.
    (setRustSwapPrivacyEnabled ??
        (value) => rust_sync.setNearSwapPrivacyEnabled(enabled: value))(
      bootstrap.nearSwapPrivacyEnabled ?? false,
    );
  }

  final reconcile =
      reconcileTransparentPolicy ??
      walletTransparentPolicyReconciler(bootstrap.network);
  bool? optOutPending;
  try {
    optOutPending = await optOutStore.readPending();
  } catch (error) {
    // Unknown: never lower on uncertainty. The wallet stays as it is.
    log('bootstrap: could not read the private queries opt-out: $error');
  }
  rust_sync.ApiAppliedTransparentPolicy? applied;
  var optOutUnfinished = false;
  if (saved == false && optOutPending == true) {
    // Finish the opt-out before the runtime switches to the public setting.
    // Should it fail, the durable private policy keeps governing every lookup.
    try {
      applied = await reconcile(false);
      try {
        await optOutStore.writePending(false);
      } catch (error) {
        // Retried next launch, where lowering a public wallet changes nothing.
        log('bootstrap: could not clear the private queries opt-out: $error');
      }
    } catch (error) {
      optOutUnfinished = true;
      enabled = isEnhancePirAvailableForNetwork(bootstrap.network);
      log('bootstrap: could not finish the private queries opt-out: $error');
    }
    applyRuntimeSetting();
  } else if (enabled && saved == true) {
    applyRuntimeSetting();
    try {
      applied = await reconcile(true);
    } catch (error) {
      log('bootstrap: could not apply private transparent policy: $error');
    }
  } else {
    if (saved == false && isEnhancePirAvailableForNetwork(bootstrap.network)) {
      try {
        final current =
            await (readTransparentPolicy ??
                walletTransparentPolicyReader(bootstrap.network))();
        if (current?.mode ==
            rust_sync.ApiTransparentLedgerMode.privateRequired) {
          // Still private: the opt-out never finished. Keep the runtime
          // private and show the toggle on, so the user retries the opt-out.
          applied = current;
          optOutUnfinished = true;
          enabled = true;
        }
      } catch (error) {
        // Unknown: the library still resolves every read under the durable
        // policy, so nothing public is revealed.
        log('bootstrap: could not read the transparent policy: $error');
      }
    }
    applyRuntimeSetting();
  }
  TransparentPolicyStartup.current = TransparentPolicyStartup(
    appliedPolicy: applied,
    optOutPending: optOutUnfinished,
  );
  try {
    await (setNativePrivateRecovery ??
        IronwoodMigrationBackgroundLifecycle.instance.setPrivateRecovery)(
      enabled,
    );
  } catch (error) {
    // Native keeps its last value, or private when it never received one.
    log(
      'bootstrap: could not apply private recovery to background work: $error',
    );
  }
  await (prepareCompanions ?? prepareTransparentRecoveryCompanions)();
}

/// Deletes companion directories that belong to no current wallet and keeps
/// the current wallet's out of device backups before Rust writes into it.
///
/// Best effort: a failure is logged and startup continues. A leftover
/// directory is swept on a later launch, and the backup mark is set again at
/// every sync start.
@visibleForTesting
Future<void> prepareTransparentRecoveryCompanions({
  Future<String> Function() resolveDbPath = getWalletDbPath,
  Future<void> Function(String? currentDbPath) sweep =
      deleteOrphanCompanionDirectories,
  Future<void> Function(String dbPath) excludeFromBackup =
      excludeTransparentRecoveryCompanionsFromBackup,
}) async {
  final String dbPath;
  try {
    dbPath = await resolveDbPath();
  } catch (error) {
    log('bootstrap: could not resolve the wallet for its companions: $error');
    return;
  }
  try {
    await sweep(dbPath);
  } catch (error) {
    log('bootstrap: could not delete orphan recovery companions: $error');
  }
  try {
    await excludeFromBackup(dbPath);
  } catch (error) {
    log('bootstrap: could not keep recovery companions out of backups: $error');
  }
}

final _productionAppReviewController = AppReviewController(
  store: PreferencesAppReviewStore(),
  native: MethodChannelAppReviewNative(),
);

/// Shared production configuration for immediate and Linux keyring startup.
/// Preview/test builders remain opted out of native input monitoring.
Future<BootstrappedZcashWalletApp> buildProductionZcashWalletApp({
  Future<AppBootstrapState> Function() loadBootstrap = loadAppBootstrap,
  Future<void> Function(AppBootstrapState) applyPrivacyPolicy =
      applyEnhancePirPolicy,
  void Function(PqDiscoveryMode) applyDiscoveryMode = applyPqDiscoveryMode,
}) async {
  final bootstrap = await loadBootstrap();
  await applyPrivacyPolicy(bootstrap);
  _applyDiscoveryChoice(bootstrap, applyDiscoveryMode);
  return BootstrappedZcashWalletApp(
    initialBootstrap: bootstrap,
    overrides: [
      capsLockMonitoringEnabledProvider.overrideWithValue(true),
      appReviewEnabledProvider.overrideWithValue(
        isNativeAppReviewEnabled(
          isIOS: Platform.isIOS,
          isAndroid: Platform.isAndroid,
        ),
      ),
      appReviewControllerProvider.overrideWithValue(
        _productionAppReviewController,
      ),
      appReviewStartupWalletProvider.overrideWith((ref) {
        final startup = ref.watch(appBootstrapProvider);
        return startup.hasBlockingFailure ? null : startup.hasWallet;
      }),
      appPasswordInputSourceProvider.overrideWith((ref) {
        final service = AppPasswordInputSource.production();
        ref.onDispose(service.dispose);
        return service;
      }),
    ],
  );
}

Widget buildZcashWalletApp({
  required AppBootstrapState bootstrap,
  List<Override> overrides = const [],
}) {
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(bootstrap),
      appBootstrapRetryProvider.overrideWithValue(() async {}),
      ...overrides,
    ],
    child: const ZcashWalletApp(),
  );
}

class BootstrappedZcashWalletApp extends StatefulWidget {
  const BootstrappedZcashWalletApp({
    required this.initialBootstrap,
    this.overrides = const [],
    super.key,
  });

  final AppBootstrapState initialBootstrap;
  final List<Override> overrides;

  @override
  State<BootstrappedZcashWalletApp> createState() =>
      _BootstrappedZcashWalletAppState();
}

class _BootstrappedZcashWalletAppState
    extends State<BootstrappedZcashWalletApp> {
  late AppBootstrapState _bootstrap = widget.initialBootstrap;
  var _scopeGeneration = 0;

  Future<void> _reloadBootstrap() async {
    final bootstrap = await loadAppBootstrap();
    await applyEnhancePirPolicy(bootstrap);
    _applyDiscoveryChoice(bootstrap, applyPqDiscoveryMode);
    if (!mounted) return;
    setState(() {
      _bootstrap = bootstrap;
      _scopeGeneration += 1;
    });
  }

  @override
  Widget build(BuildContext context) {
    return ProviderScope(
      key: ValueKey(_scopeGeneration),
      overrides: [
        appBootstrapProvider.overrideWithValue(_bootstrap),
        appBootstrapRetryProvider.overrideWithValue(_reloadBootstrap),
        ...widget.overrides,
      ],
      child: const _MacOSUpdatePrivacyChoiceHost(child: ZcashWalletApp()),
    );
  }
}

Future<void> runZcashWalletApp() async {
  installLogRedaction();
  log('runtime: starting');
  await initializeZcashWalletRuntime();
  final Widget app = Platform.isLinux
      ? LinuxKeyringStartupHost(loadApp: buildProductionZcashWalletApp)
      : await buildProductionZcashWalletApp();
  log('runtime: launching app');
  runApp(
    SigningShutdownHost(
      desktop: isDesktopLayoutPlatform,
      coordinator: SigningShutdownCoordinator(
        onExitStarted: () {
          appShutdownSignal.begin();
          rust_sync.cancelFullSync();
          rust_sync.stopMempoolObserver();
        },
        releaseReservations: rust_sync.shutdownSigningReservations,
        onError: (error, _) =>
            log('Shutdown reservation cleanup deferred: $error'),
      ),
      child: app,
    ),
  );
  if (isDesktopLayoutPlatform && Platform.isWindows) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(showDesktopWindow());
    });
  }
}

final _routerProvider = Provider<_AppRouter>((ref) {
  final bootstrap = ref.watch(appBootstrapProvider);
  final refresh = ref.watch(routerRefreshProvider);
  late final GoRouter router;
  ref.listen(walletProvider, (_, _) {
    refresh.requestRefresh();
  });
  ref.listen(appSecurityProvider, (_, _) {
    refresh.requestRefresh();
  });
  ref.listen(swapFeatureEnabledProvider, (_, _) {
    refresh.requestRefresh();
  });
  log('router: initialized');

  final navigatorKey = GlobalKey<NavigatorState>();
  final mobileExitBackGuard = MobileExitBackGuard();
  final mobileExitBackDispatcher = MobileExitBackDispatcher(
    exitBackGuard: mobileExitBackGuard,
    navigatorKey: navigatorKey,
    canPop: () => router.canPop(),
    currentLocation: () =>
        router.routerDelegate.currentConfiguration.uri.toString(),
    // `PaymentRequestHost` is mounted above the `Router`, where a `PopScope`
    // finds no `ModalRoute` to register with and is therefore inert. Back has
    // to reach the card here or it would navigate — and on the second press
    // exit the app — underneath a modal the user is still looking at.
    handleBackAboveRouter: () {
      if (ref.read(syncKeepAwakePrivacyLockBackProvider).handleBack()) {
        return true;
      }
      if (ref.read(paymentRequestFlowProvider) == null) return false;
      ref.read(paymentRequestFlowProvider.notifier).dismiss();
      return true;
    },
  );
  ref.onDispose(mobileExitBackDispatcher.dispose);
  final useMobileExitBackGuard = mobileExitBackGuard.enabled;
  final routeOwnedNavigationObserver = RouteOwnedNavigationObserver();
  ref.onDispose(routeOwnedNavigationObserver.dispose);

  router = GoRouter(
    navigatorKey: navigatorKey,
    observers: [
      routeOwnedNavigationObserver,
      ...kAppFormFactor == AppFormFactor.desktop
          ? [
              SendStatusRoutePayloadObserver(
                onLeaveStatus: () => ref
                    .read(sendStatusRoutePayloadProvider.notifier)
                    .clearAfterNavigation(),
              ),
            ]
          : [
              ref.watch(appReviewRouteObserverProvider),
              ref.watch(mobileSidebarRouteObserverProvider),
            ],
    ],
    initialLocation: bootstrap.initialLocation,
    refreshListenable: refresh,
    redirect: (context, state) {
      final retired = ref
          .read(vaultScanRouteOwnerProvider)
          .retireBeforeNavigation(state.matchedLocation);
      String? afterRetirement(bool stopped) {
        final next = appRedirect(ref: ref, bootstrap: bootstrap, state: state);
        return stopped
            ? next
            : vaultScanBlockedRedirect(
                location: state.matchedLocation,
                appRedirect: next,
              );
      }

      return retired is bool
          ? afterRetirement(retired)
          : retired.then(afterRetirement);
    },
    // The mobile tree only carries the routes that exist on mobile so
    // far; anything else (desktop-only paths, stale deep links) falls
    // back to home instead of the error screen.
    onException: kAppFormFactor == AppFormFactor.mobile
        ? (context, state, router) {
            log('router: no mobile route for ${state.uri}, falling back');
            router.go('/home');
          }
        : null,
    routes: kAppFormFactor == AppFormFactor.mobile
        ? buildMobileRoutes(
            entryRoutes: [
              ...appAuthRoutes(
                ref,
                bootstrap,
                unlockScreen: const MobileUnlockScreen(),
              ),
              ...mobileOnboardingRoutes(),
            ],
          )
        : [
            ...appAuthRoutes(
              ref,
              bootstrap,
              unlockScreen: const UnlockScreen(),
            ),
            ...appDesktopOnboardingRoutes(ref),
            ..._desktopRoutes(ref),
          ],
  );

  final composerSessionRoutes = SwapComposerSessionRouteTracker(
    initialPath: bootstrap.initialLocation,
  );
  void trackComposerSession() {
    final path = router.routerDelegate.currentConfiguration.uri.path;
    final ended = composerSessionRoutes.didEndSession(path);
    if (!ended && path != '/swap') return;
    // Router notifications may arrive during a build. End the old session
    // after that build, before the next user interaction.
    scheduleMicrotask(() {
      if (!ref.mounted) return;
      final notifier = ref.read(swapStateProvider.notifier);
      if (ended) notifier.resetComposerQuoteSettings();
      // Mobile keeps its tab widget mounted while Pay covers it. Returning
      // therefore has no new initState to restore the Swap session.
      if (path == '/swap' &&
          router.routerDelegate.currentConfiguration.uri.path == '/swap') {
        notifier.prepareSwapComposer();
      }
    });
  }

  router.routerDelegate.addListener(trackComposerSession);
  ref.onDispose(
    () => router.routerDelegate.removeListener(trackComposerSession),
  );

  return _AppRouter(
    router: router,
    routeInformationParser: VaultScanRouteParser(
      router: router,
      owner: ref.read(vaultScanRouteOwnerProvider),
    ),
    backButtonDispatcher: useMobileExitBackGuard
        ? mobileExitBackDispatcher
        : router.backButtonDispatcher,
    onNavigationNotification: useMobileExitBackGuard
        ? mobileExitBackDispatcher.handleNavigationNotification
        : null,
  );
});

class _AppRouter {
  const _AppRouter({
    required this.router,
    required this.routeInformationParser,
    required this.backButtonDispatcher,
    this.onNavigationNotification,
  });

  final GoRouter router;
  final RouteInformationParser<RouteMatchList> routeInformationParser;
  final BackButtonDispatcher backButtonDispatcher;
  final NotificationListenerCallback<NavigationNotification>?
  onNavigationNotification;
}

/// Shared route guard for both the desktop and mobile route trees:
/// blocking storage failure, wallet existence, unlock state, onboarding
/// reachability, and the swap feature gate.
String? appRedirect({
  required Ref ref,
  required AppBootstrapState bootstrap,
  required GoRouterState state,
}) {
  final walletAsync = ref.read(walletProvider);
  final security = ref.read(appSecurityProvider);
  final isStorageUnavailable = state.matchedLocation == '/storage-unavailable';

  if (bootstrap.hasBlockingFailure) {
    return isStorageUnavailable ? null : '/storage-unavailable';
  }

  // Don't redirect on error — let the error screen show instead of onboarding
  if (walletAsync.hasError) return null;

  final wallet = walletAsync.value;
  final hasWallet = wallet?.hasWallet ?? bootstrap.hasWallet;
  final isUnlocked = security.isUnlocked || bootstrap.isUnlocked;
  final requiresUnlock = hasWallet && !isUnlocked;
  final isOnboarding = isOnboardingLocation(state.matchedLocation);
  final isPublicLegal =
      state.matchedLocation == '/terms' || state.matchedLocation == '/privacy';
  // The uninstall flow ends with hasWallet == false on purpose; keep the
  // route alive so its "done" stage can show instead of onboarding.
  final isUninstall = state.matchedLocation == '/settings/uninstall';
  final isUnlockFlow = isUnlockFlowLocation(state.matchedLocation);
  final isSwap =
      _isRouteOrChild(state.matchedLocation, '/swap') ||
      _isRouteOrChild(state.matchedLocation, '/pay') ||
      _isRouteOrChild(state.matchedLocation, '/activity/swap');
  final swapFeatureEnabled = ref.read(swapFeatureEnabledProvider);

  log(
    'router redirect: location=${state.matchedLocation}, hasWallet=$hasWallet, '
    'requiresUnlock=$requiresUnlock, isOnboarding=$isOnboarding',
  );

  // Keep recovery behind the wallet lock. A successful save reloads bootstrap.
  const choice = '/pq-discovery-choice';
  if (bootstrap.pqDiscoveryMode == null && !requiresUnlock) {
    return state.matchedLocation == choice ? null : choice;
  }
  if (state.matchedLocation == choice) {
    return requiresUnlock ? '/unlock' : (hasWallet ? '/home' : '/welcome');
  }
  if (isStorageUnavailable) {
    if (!hasWallet) return '/welcome';
    return requiresUnlock ? '/unlock' : '/home';
  }
  // Creating the account does not finish its storage. Keep that setup
  // actionable on this screen; locking still takes precedence.
  if (hasWallet &&
      ref.read(giftClaimFlowProvider)?.walletSetupInProgress == true &&
      (state.matchedLocation == '/gift' ||
          state.matchedLocation == '/gift/set-password' ||
          state.matchedLocation == '/gift/passcode')) {
    return requiresUnlock ? '/unlock' : null;
  }
  if (_isRouteOrChild(state.matchedLocation, '/gift')) {
    if (hasWallet) {
      if (requiresUnlock) return '/unlock';
      if ((state.matchedLocation == '/gift' ||
              state.matchedLocation == '/gift/scan') &&
          state.uri.queryParameters['addAccount'] == 'true') {
        return null;
      }
      return '/payment-links';
    }
    return null;
  }
  if (!hasWallet && isUnlockFlow) return '/welcome';
  if (!hasWallet && !isOnboarding && !isPublicLegal && !isUninstall) {
    return '/welcome';
  }
  if (!hasWallet && state.matchedLocation == '/add-account') {
    return '/welcome';
  }
  // `/lost-password` is intentionally part of the unlock flow: a locked
  // wallet must be able to reach its local reset path from `/unlock`.
  if (requiresUnlock && !isUnlockFlow && !isPublicLegal) return '/unlock';
  if (!requiresUnlock && isUnlockFlow) {
    return hasWallet ? '/home' : '/welcome';
  }
  if (hasWallet && state.matchedLocation == '/welcome') {
    return requiresUnlock ? '/unlock' : '/home';
  }
  if (!swapFeatureEnabled && isSwap) return '/home';
  return null;
}

bool _isRouteOrChild(String matchedLocation, String routePath) {
  return matchedLocation == routePath ||
      matchedLocation.startsWith('$routePath/');
}

/// Entry, onboarding, and auth routes shared by the desktop and mobile
/// route trees.
/// Auth and utility routes shared verbatim by the desktop and mobile
/// route trees: root redirect, blocking-storage failure, unlock flow,
/// and the public legal pages.
List<RouteBase> appAuthRoutes(
  Ref ref,
  AppBootstrapState bootstrap, {
  required Widget unlockScreen,
}) => [
  GoRoute(
    path: '/',
    redirect: (_, _) {
      if (bootstrap.hasBlockingFailure) return '/storage-unavailable';
      final walletAsync = ref.read(walletProvider);
      final security = ref.read(appSecurityProvider);
      if (walletAsync.hasError) return '/home'; // home shows error state
      final wallet = walletAsync.value;
      final hasWallet = wallet?.hasWallet ?? bootstrap.hasWallet;
      final isUnlocked = security.isUnlocked || bootstrap.isUnlocked;
      if (!hasWallet) return '/welcome';
      if (!isUnlocked) return '/unlock';
      return '/home';
    },
  ),
  GoRoute(
    path: '/pq-discovery-choice',
    builder: (_, _) => PqDiscoveryChoiceScreen(
      onRetry: ref.read(appBootstrapRetryProvider),
      onSave: (mode) async {
        await AppSecureStore.instance.writePlain(
          kPqDiscoveryModeKey,
          mode.name,
        );
        if (ref.mounted) await ref.read(appBootstrapRetryProvider)();
      },
    ),
  ),
  GoRoute(
    path: '/storage-unavailable',
    builder: (_, _) => const StorageUnavailableScreen(),
  ),
  // No transition: a sliding unlock page would show the wallet behind it.
  GoRoute(
    path: '/unlock',
    pageBuilder: (_, state) =>
        NoTransitionPage(key: state.pageKey, child: unlockScreen),
  ),
  GoRoute(
    path: '/lost-password',
    builder: (_, _) => const LostPasswordScreen(),
  ),
  GoRoute(
    path: '/terms',
    builder: (context, state) => kAppFormFactor == AppFormFactor.mobile
        ? MobileLegalScreen(title: context.l10n.appTermsOfUseTitle)
        : TermsScreen(
            forceFullPane: state.uri.queryParameters['from'] == 'onboarding',
          ),
  ),
  GoRoute(
    path: '/privacy',
    builder: (context, state) => kAppFormFactor == AppFormFactor.mobile
        ? MobileLegalScreen(title: context.l10n.appPrivacyPolicyTitle)
        : PrivacyPolicyScreen(
            forceFullPane: state.uri.queryParameters['from'] == 'onboarding',
          ),
  ),
];

OnboardingBackTarget _desktopOnboardingEntryBackTarget(
  BuildContext context,
  Ref ref,
) {
  final hasWallet =
      ref.read(walletProvider).value?.hasWallet ??
      ref.read(appBootstrapProvider).hasWallet;
  return OnboardingBackTarget.route(
    label: hasWallet
        ? context.l10n.commonAddAccount
        : context.l10n.onboardingWelcome,
    routePath: hasWallet ? '/add-account' : '/welcome',
  );
}

OnboardingBackTarget _desktopImportBackTarget(
  BuildContext context,
  Ref ref,
  GoRouterState state,
) {
  final selection = desktopImportSelectionLocation(state.uri);
  if (selection == null) return _desktopOnboardingEntryBackTarget(context, ref);
  return OnboardingBackTarget.route(
    label: selection.startsWith('/import/hardware')
        ? context.l10n.appBackHardwareWallets
        : context.l10n.appBackImportMethods,
    routePath: selection,
  );
}

/// Desktop onboarding tree: welcome, the create/import/keystone
/// split-view shells, and the keystone entry aliases. The mobile tree
/// replaces these with single-pane mobile onboarding screens (same
/// route paths, so the shared guard keeps working).
List<RouteBase> appDesktopOnboardingRoutes(Ref ref) => [
  for (final entry in {
    'intro': DesktopGiftEducationPage.intro,
    'address-types': DesktopGiftEducationPage.addressTypes,
    'things-to-know': DesktopGiftEducationPage.thingsToKnow,
  }.entries)
    GoRoute(
      path: '/setup/education/${entry.key}',
      builder: (_, state) => DesktopGiftEducationScreen(
        page: entry.value,
        accountUuid: state.extra is String ? state.extra as String : null,
      ),
    ),
  GoRoute(
    path: '/gift',
    builder: (_, state) => GiftClaimScreen(
      addingAccount: state.uri.queryParameters['addAccount'] == 'true',
    ),
  ),
  GoRoute(
    path: '/gift/scan',
    builder: (_, state) => DesktopPaymentLinkScanScreen(
      networkName: state.uri.queryParameters['network'] ?? 'main',
      addingAccount: state.uri.queryParameters['addAccount'] == 'true',
    ),
  ),
  GoRoute(
    path: '/gift/set-password',
    redirect: (_, _) =>
        ref.read(giftClaimFlowProvider)?.setupPersona == null ? '/gift' : null,
    builder: (_, _) => const DesktopGiftPasswordScreen(),
  ),
  GoRoute(
    path: '/import/method',
    builder: (context, state) {
      final origin = state.uri.queryParameters['from'];
      final fromGift = origin == 'gift';
      final suffix = {'add-account', 'gift'}.contains(origin)
          ? 'from=$origin'
          : null;
      return DesktopImportMethodSelectionScreen(
        cancelRoute: origin == 'add-account' ? '/add-account' : '/welcome',
        onCancel: fromGift
            ? () async {
                try {
                  await ref
                      .read(giftClaimFlowProvider.notifier)
                      .cancelSetupReturn();
                } catch (_) {
                  if (context.mounted) {
                    showAppToast(
                      context,
                      context.l10n.commonCouldnTCloseTheCardTry,
                      iconName: AppIcons.warning,
                    );
                  }
                  return;
                }
                if (!context.mounted) return;
                context.go(
                  ref.read(accountProvider).value?.hasAccounts == true
                      ? '/gift?addAccount=true'
                      : '/gift',
                );
              }
            : null,
        hardwareRoute: '/import/hardware${suffix == null ? '' : '?$suffix'}',
        secretPassphraseRoute:
            '/import?entry=import-method${suffix == null ? '' : '&$suffix'}',
      );
    },
  ),
  GoRoute(
    path: '/import/hardware',
    builder: (_, state) => DesktopHardwareSelectionScreen(
      deviceBackRoute: state.uri.toString(),
      backRoute: Uri(
        path: '/import/method',
        queryParameters:
            {'add-account', 'gift'}.contains(state.uri.queryParameters['from'])
            ? {'from': state.uri.queryParameters['from']!}
            : null,
      ).toString(),
    ),
  ),

  // Onboarding-route transitions. Desktop acrylic visibly stutters
  // through a snapped page swap, so each route gets a custom
  // page builder that lets contents enter while the acrylic stays
  // composited continuously. Welcome cross-fades; IntroZcash
  // delegates the page-level transition to its own widget tree
  // (sidebar slides, trailing pane fades) so the two halves can
  // drive separate motion against the shared route animation.
  // Other routes stay on the GoRouter default.
  GoRoute(
    path: '/welcome',
    pageBuilder: (context, state) => CustomTransitionPage<void>(
      key: state.pageKey,
      transitionDuration: kOnboardingForwardDuration,
      reverseTransitionDuration: kOnboardingReverseDuration,
      child: const WelcomeScreen(),
      transitionsBuilder: _onboardingFadeTransition,
    ),
  ),
  GoRoute(
    path: '/add-account',
    pageBuilder: (context, state) => CustomTransitionPage<void>(
      key: state.pageKey,
      transitionDuration: kOnboardingForwardDuration,
      reverseTransitionDuration: kOnboardingReverseDuration,
      child: const WelcomeScreen(showBackButton: true),
      transitionsBuilder: _onboardingFadeTransition,
    ),
  ),
  GoRoute(
    path: '/onboarding/ledger',
    redirect: (_, _) => ref.read(ledgerStaticCapabilityProvider).supported
        ? null
        : '/add-account',
    pageBuilder: (context, state) => CustomTransitionPage<void>(
      key: state.pageKey,
      transitionDuration: kOnboardingForwardDuration,
      reverseTransitionDuration: kOnboardingReverseDuration,
      child: LedgerConnectScreen(
        backTarget: _desktopImportBackTarget(context, ref, state),
      ),
      transitionsBuilder: _onboardingFadeTransition,
    ),
  ),
  GoRoute(
    path: '/onboarding/ledger/birthday',
    redirect: (_, state) {
      if (!ref.read(ledgerStaticCapabilityProvider).supported) {
        return '/add-account';
      }
      return state.extra is LedgerBirthdayArgs ? null : '/onboarding/ledger';
    },
    pageBuilder: (context, state) {
      final args = state.extra as LedgerBirthdayArgs;
      return CustomTransitionPage<void>(
        key: state.pageKey,
        transitionDuration: kOnboardingForwardDuration,
        reverseTransitionDuration: kOnboardingReverseDuration,
        child: ImportWalletBirthdayScreen.ledger(
          onBirthdaySelected: (birthdayHeight) async {
            if (!context.mounted) return;

            context.go(
              preserveDesktopImportEntry(
                state.uri,
                '/onboarding/ledger/customise-account',
              ),
              extra: LedgerCustomiseAccountArgs(
                account: args.account,
                birthdayHeight: birthdayHeight,
              ),
            );
          },
        ),
        transitionsBuilder: _onboardingFadeTransition,
      );
    },
  ),
  GoRoute(
    path: '/onboarding/ledger/set-password',
    redirect: (_, state) {
      if (!ref.read(ledgerStaticCapabilityProvider).supported) {
        return '/add-account';
      }
      final args = state.extra;
      return args is SetPasswordScreenArgs &&
              args.flow == SetPasswordFlow.importLedger &&
              args.persona != null
          ? null
          : '/onboarding/ledger';
    },
    pageBuilder: (context, state) => CustomTransitionPage<void>(
      key: state.pageKey,
      transitionDuration: kOnboardingForwardDuration,
      reverseTransitionDuration: kOnboardingReverseDuration,
      child: SetPasswordScreen(args: state.extra as SetPasswordScreenArgs),
      transitionsBuilder: _onboardingFadeTransition,
    ),
  ),
  GoRoute(
    path: '/onboarding/ledger/customise-account',
    redirect: (_, state) {
      if (!ref.read(ledgerStaticCapabilityProvider).supported) {
        return '/add-account';
      }
      return state.extra is LedgerCustomiseAccountArgs
          ? null
          : '/onboarding/ledger';
    },
    pageBuilder: (context, state) {
      final args = state.extra as LedgerCustomiseAccountArgs;
      final needsPassword = !ref.read(appSecurityProvider).isPasswordConfigured;
      return CustomTransitionPage<void>(
        key: state.pageKey,
        transitionDuration: kOnboardingForwardDuration,
        reverseTransitionDuration: kOnboardingReverseDuration,
        child: CustomiseAccountScreen.ledger(
          initialPersona: args.persona,
          continueToSecurity: needsPassword,
          ledgerBackTarget: OnboardingBackTarget.route(
            label: context.l10n.onboardingStepWalletBirthdayHeight,
            routePath: preserveDesktopImportEntry(
              state.uri,
              '/onboarding/ledger/birthday',
            ),
            routeExtra: LedgerBirthdayArgs(account: args.account),
          ),
          onFinish: (name, profilePictureId) async {
            if (needsPassword) {
              context.go(
                preserveDesktopImportEntry(
                  state.uri,
                  '/onboarding/ledger/set-password',
                ),
                extra:
                    SetPasswordScreenArgs.importLedger(
                      account: args.account,
                      birthdayHeight: args.birthdayHeight,
                    ).withPersona(
                      AccountPersona(
                        name: name,
                        profilePictureId: profilePictureId,
                      ),
                    ),
              );
              return;
            }
            await ref
                .read(linuxKeyringCoordinatorProvider)
                .runMutation(
                  () => ref.read(ledgerAccountImporterProvider)(
                    name: name,
                    account: args.account,
                    birthdayHeight: args.birthdayHeight,
                    profilePictureId: profilePictureId,
                  ),
                );
            if (!context.mounted) return;
            await completeGiftClaimImportSetupForRoute(ref, context);
            if (context.mounted) context.go('/home');
          },
        ),
        transitionsBuilder: _onboardingFadeTransition,
      );
    },
  ),
  ShellRoute(
    pageBuilder: (context, state, child) => CustomTransitionPage<void>(
      key: state.pageKey,
      transitionDuration: kOnboardingForwardDuration,
      reverseTransitionDuration: kOnboardingReverseDuration,
      child: OnboardingSplitViewShell(
        activeStep: onboardingStepFromLocation(state.matchedLocation),
        showPasswordStep: !ref.read(appSecurityProvider).isPasswordConfigured,
        showEducationSteps:
            !(state.extra is SetPasswordScreenArgs &&
                (state.extra as SetPasswordScreenArgs).defersSetup),
        child: child,
      ),
      transitionsBuilder: (_, _, _, child) => child,
    ),
    routes: [
      GoRoute(
        path: '/onboarding/intro',
        pageBuilder: (context, state) => CustomTransitionPage<void>(
          key: state.pageKey,
          transitionDuration: kOnboardingForwardDuration,
          reverseTransitionDuration: kOnboardingReverseDuration,
          child: const IntroZcashScreen(),
          transitionsBuilder: _onboardingFadeTransition,
        ),
      ),
      GoRoute(
        path: '/onboarding/address-types',
        pageBuilder: (context, state) => CustomTransitionPage<void>(
          key: state.pageKey,
          transitionDuration: kOnboardingForwardDuration,
          reverseTransitionDuration: kOnboardingReverseDuration,
          child: const AddressTypesScreen(),
          transitionsBuilder: _onboardingFadeTransition,
        ),
      ),
      GoRoute(
        path: '/onboarding/things-to-know',
        pageBuilder: (context, state) => CustomTransitionPage<void>(
          key: state.pageKey,
          transitionDuration: kOnboardingForwardDuration,
          reverseTransitionDuration: kOnboardingReverseDuration,
          child: const ThingsToKnowScreen(),
          transitionsBuilder: _onboardingFadeTransition,
        ),
      ),
      GoRoute(
        path: '/onboarding/secret-passphrase',
        pageBuilder: (context, state) {
          final args = state.extra is CreateSecretPassphraseArgs
              ? state.extra as CreateSecretPassphraseArgs
              : null;

          return CustomTransitionPage<void>(
            key: state.pageKey,
            transitionDuration: kOnboardingForwardDuration,
            reverseTransitionDuration: kOnboardingReverseDuration,
            child: SecretPassphraseScreen(args: args),
            transitionsBuilder: _onboardingFadeTransition,
          );
        },
      ),
      GoRoute(
        path: '/onboarding/set-password',
        redirect: (_, state) {
          final args = state.extra;
          if (args is SetPasswordScreenArgs &&
              args.flow == SetPasswordFlow.create &&
              args.persona != null) {
            return null;
          }
          return '/welcome';
        },
        pageBuilder: (context, state) => CustomTransitionPage<void>(
          key: state.pageKey,
          transitionDuration: kOnboardingForwardDuration,
          reverseTransitionDuration: kOnboardingReverseDuration,
          child: SetPasswordScreen(args: state.extra as SetPasswordScreenArgs),
          transitionsBuilder: _onboardingFadeTransition,
        ),
      ),
    ],
  ),
  ShellRoute(
    builder: (context, state, child) => VaultOnboardingShell(
      location: state.matchedLocation,
      showPasswordStep: !ref.read(appSecurityProvider).isPasswordConfigured,
      updatingKeys: state.uri.queryParameters['entry'] == 'home',
      addingQuantumSafe: state.uri.queryParameters['entry'] == 'receive',
      child: child,
    ),
    routes: [
      GoRoute(
        path: '/onboarding/vault/intro',
        builder: (context, state) => VaultIntroScreen(
          backTarget: _desktopImportBackTarget(context, ref, state),
        ),
      ),
      GoRoute(
        path: '/onboarding/vault/scan',
        builder: (_, state) => const VaultAccountScanScreen(),
      ),
      GoRoute(
        path: '/onboarding/vault/account',
        redirect: (context, state) =>
            state.extra is VaultBirthdayArgs &&
                hasCurrentVaultAccountDraft(context, state.extra)
            ? null
            : vaultPairingRecoveryLocation(
                context,
                state.extra,
                preserveDesktopImportEntry(state.uri, '/onboarding/vault/scan'),
              ),
        builder: (_, state) => guardVaultPairing(
          state.extra,
          VaultAccountConfirmationScreen(
            args: state.extra as VaultBirthdayArgs,
          ),
        ),
      ),
      GoRoute(
        path: '/onboarding/vault/birthday',
        redirect: (context, state) =>
            state.extra is VaultBirthdayArgs &&
                hasCurrentVaultAccountDraft(context, state.extra)
            ? null
            : vaultPairingRecoveryLocation(
                context,
                state.extra,
                preserveDesktopImportEntry(state.uri, '/onboarding/vault/scan'),
              ),
        builder: (_, state) => guardVaultPairing(
          state.extra,
          VaultWalletBirthdayScreen(args: state.extra as VaultBirthdayArgs),
        ),
      ),
      GoRoute(
        path: '/onboarding/vault/customise-account',
        redirect: (context, state) =>
            state.extra is CustomiseAccountArgs &&
                hasCurrentVaultAccountDraft(context, state.extra)
            ? null
            : vaultPairingRecoveryLocation(
                context,
                state.extra,
                preserveDesktopImportEntry(state.uri, '/onboarding/vault/scan'),
              ),
        builder: (_, state) => guardVaultPairing(
          state.extra,
          CustomiseAccountScreen(args: state.extra as CustomiseAccountArgs),
        ),
      ),
      GoRoute(
        path: '/onboarding/vault/set-password',
        redirect: (context, state) =>
            state.extra is SetPasswordScreenArgs &&
                (state.extra as SetPasswordScreenArgs).persona != null &&
                hasCurrentVaultAccountDraft(context, state.extra)
            ? null
            : vaultPairingRecoveryLocation(
                context,
                state.extra,
                preserveDesktopImportEntry(state.uri, '/onboarding/vault/scan'),
              ),
        builder: (_, state) => guardVaultPairing(
          state.extra,
          SetPasswordScreen(args: state.extra as SetPasswordScreenArgs),
        ),
      ),
    ],
  ),
  ShellRoute(
    pageBuilder: (context, state, child) => CustomTransitionPage<void>(
      key: state.pageKey,
      transitionDuration: kOnboardingForwardDuration,
      reverseTransitionDuration: kOnboardingReverseDuration,
      child: KeystoneOnboardingShell(
        activeStep: keystoneOnboardingStepFromLocation(state.matchedLocation),
        showPasswordStep: !ref.read(appSecurityProvider).isPasswordConfigured,
        child: child,
      ),
      transitionsBuilder: (_, _, _, child) => child,
    ),
    routes: [
      GoRoute(
        path: KeystoneOnboardingStep.howToConnect.routePath,
        pageBuilder: (context, state) => CustomTransitionPage<void>(
          key: state.pageKey,
          transitionDuration: kOnboardingForwardDuration,
          reverseTransitionDuration: kOnboardingReverseDuration,
          child: KeystoneHowToConnectScreen(
            backTarget: _desktopImportBackTarget(context, ref, state),
          ),
          transitionsBuilder: _onboardingFadeTransition,
        ),
      ),
      GoRoute(
        path: KeystoneOnboardingStep.scanQrCode.routePath,
        pageBuilder: (context, state) => CustomTransitionPage<void>(
          key: state.pageKey,
          transitionDuration: kOnboardingForwardDuration,
          reverseTransitionDuration: kOnboardingReverseDuration,
          child: const KeystoneScanQrScreen(),
          transitionsBuilder: _onboardingFadeTransition,
        ),
      ),
      GoRoute(
        path: KeystoneOnboardingStep.selectAccount.routePath,
        redirect: (_, _) {
          final accounts = ref.read(keystoneOnboardingProvider).accounts;
          return accounts.isEmpty
              ? KeystoneOnboardingStep.scanQrCode.routePath
              : null;
        },
        pageBuilder: (context, state) => CustomTransitionPage<void>(
          key: state.pageKey,
          transitionDuration: kOnboardingForwardDuration,
          reverseTransitionDuration: kOnboardingReverseDuration,
          child: const KeystoneSelectAccountScreen(),
          transitionsBuilder: _onboardingFadeTransition,
        ),
      ),
      GoRoute(
        path: KeystoneOnboardingStep.walletBirthdayHeight.routePath,
        redirect: (_, _) {
          final state = ref.read(keystoneOnboardingProvider);
          if (state.accounts.isEmpty) {
            return KeystoneOnboardingStep.scanQrCode.routePath;
          }
          return state.selectedAccount == null
              ? KeystoneOnboardingStep.selectAccount.routePath
              : null;
        },
        pageBuilder: (context, state) => CustomTransitionPage<void>(
          key: state.pageKey,
          transitionDuration: kOnboardingForwardDuration,
          reverseTransitionDuration: kOnboardingReverseDuration,
          child: const KeystoneWalletBirthdayScreen(),
          transitionsBuilder: _onboardingFadeTransition,
        ),
      ),
      GoRoute(
        path: KeystoneOnboardingStep.setPassword.routePath,
        redirect: (_, state) {
          final args = state.extra;
          if (args is SetPasswordScreenArgs &&
              args.flow == SetPasswordFlow.importKeystone &&
              args.persona != null) {
            return null;
          }
          return KeystoneOnboardingStep.walletBirthdayHeight.routePath;
        },
        pageBuilder: (context, state) => CustomTransitionPage<void>(
          key: state.pageKey,
          transitionDuration: kOnboardingForwardDuration,
          reverseTransitionDuration: kOnboardingReverseDuration,
          child: SetPasswordScreen(args: state.extra as SetPasswordScreenArgs),
          transitionsBuilder: _onboardingFadeTransition,
        ),
      ),
      GoRoute(
        path: KeystoneOnboardingStep.customiseAccount.routePath,
        redirect: (_, state) {
          final args = state.extra;
          return args is CustomiseAccountArgs &&
                  args.flow == SetPasswordFlow.importKeystone
              ? null
              : KeystoneOnboardingStep.walletBirthdayHeight.routePath;
        },
        pageBuilder: (context, state) => CustomTransitionPage<void>(
          key: state.pageKey,
          transitionDuration: kOnboardingForwardDuration,
          reverseTransitionDuration: kOnboardingReverseDuration,
          child: CustomiseAccountScreen(
            args: state.extra as CustomiseAccountArgs,
          ),
          transitionsBuilder: _onboardingFadeTransition,
        ),
      ),
    ],
  ),
  ShellRoute(
    pageBuilder: (context, state, child) => CustomTransitionPage<void>(
      key: state.pageKey,
      transitionDuration: kOnboardingForwardDuration,
      reverseTransitionDuration: kOnboardingReverseDuration,
      child: ImportOnboardingShell(
        activeStep: importOnboardingStepFromLocation(state.matchedLocation),
        showPasswordStep: !ref.read(appSecurityProvider).isPasswordConfigured,
        child: child,
      ),
      transitionsBuilder: (_, _, _, child) => child,
    ),
    routes: [
      GoRoute(
        path: '/import',
        pageBuilder: (context, state) {
          final args = state.extra is ImportSecretPassphraseArgs
              ? state.extra as ImportSecretPassphraseArgs
              : null;

          return CustomTransitionPage<void>(
            key: state.pageKey,
            transitionDuration: kOnboardingForwardDuration,
            reverseTransitionDuration: kOnboardingReverseDuration,
            child: ImportSecretPassphraseScreen(
              args: args,
              backTarget: _desktopImportBackTarget(context, ref, state),
            ),
            transitionsBuilder: _onboardingFadeTransition,
          );
        },
      ),
      GoRoute(
        path: '/import/birthday',
        redirect: (_, state) =>
            state.extra is ImportBirthdayArgs ? null : '/import',
        pageBuilder: (context, state) => CustomTransitionPage<void>(
          key: state.pageKey,
          transitionDuration: kOnboardingForwardDuration,
          reverseTransitionDuration: kOnboardingReverseDuration,
          child: ImportWalletBirthdayScreen(
            args: state.extra as ImportBirthdayArgs,
          ),
          transitionsBuilder: _onboardingFadeTransition,
        ),
      ),
      GoRoute(
        path: '/import/set-password',
        redirect: (_, state) {
          final args = state.extra;
          if (args is SetPasswordScreenArgs &&
              args.flow == SetPasswordFlow.importWallet &&
              args.persona != null) {
            return null;
          }
          return '/import';
        },
        pageBuilder: (context, state) {
          final args = state.extra as SetPasswordScreenArgs;

          return CustomTransitionPage<void>(
            key: state.pageKey,
            transitionDuration: kOnboardingForwardDuration,
            reverseTransitionDuration: kOnboardingReverseDuration,
            child: SetPasswordScreen(args: args),
            transitionsBuilder: _onboardingFadeTransition,
          );
        },
      ),
      GoRoute(
        path: '/import/customise-account',
        redirect: (_, state) {
          final args = state.extra;
          return args is CustomiseAccountArgs &&
                  args.flow == SetPasswordFlow.importWallet
              ? null
              : '/import/birthday';
        },
        pageBuilder: (context, state) => CustomTransitionPage<void>(
          key: state.pageKey,
          transitionDuration: kOnboardingForwardDuration,
          reverseTransitionDuration: kOnboardingReverseDuration,
          child: CustomiseAccountScreen(
            args: state.extra as CustomiseAccountArgs,
          ),
          transitionsBuilder: _onboardingFadeTransition,
        ),
      ),
    ],
  ),
  GoRoute(
    path: '/import-keystone',
    redirect: (_, _) => KeystoneOnboardingStep.howToConnect.routePath,
  ),
  GoRoute(
    path: '/import-keystone/set-password',
    redirect: (_, _) => KeystoneOnboardingStep.howToConnect.routePath,
  ),
];

/// A desktop page whose identity carries its payload, not just its path.
///
/// Mirrors what go_router builds for a `builder:` route under a `MaterialApp`
/// (`pageBuilderForMaterialApp`) in everything but the key — see
/// [payloadScopedPageKey] for why the key has to widen.
MaterialPage<Object?> _payloadKeyedDesktopPage(
  GoRouterState state, {
  required String? payloadId,
  required Widget child,
}) {
  final key = payloadScopedPageKey(state, payloadId);
  return MaterialPage<Object?>(
    key: key,
    name: state.name ?? state.path,
    arguments: <String, String>{
      ...state.pathParameters,
      ...state.uri.queryParameters,
    },
    restorationId: key.value,
    child: child,
  );
}

/// The desktop `/send` page.
///
/// Exposed so a router test can drive the real page identity without
/// rebuilding the whole desktop tree.
@visibleForTesting
Page<dynamic> buildDesktopSendPage(BuildContext context, GoRouterState state) {
  final extra = state.extra;
  final prefill = extra is SendPrefillArgs ? extra : null;
  return _payloadKeyedDesktopPage(
    state,
    payloadId: prefill?.id,
    child: SendScreen(prefill: prefill),
  );
}

/// The desktop `/send/review` page.
///
/// Keyed by `sendFlowId` so answering a second payment request while a review
/// is already on screen replaces the page: `_SendReviewScreenState.dispose` is
/// the only thing that hands the outgoing proposal back.
@visibleForTesting
Page<dynamic> buildDesktopSendReviewPage(
  BuildContext context,
  GoRouterState state,
) {
  final args = resolveSendReviewRoutePayload(
    routePayload: state.extra,
    retainedPayload: ProviderScope.containerOf(
      context,
      listen: false,
    ).read(sendStatusRoutePayloadProvider),
    sendFlowId: state.uri.queryParameters['flow'],
  );
  if (args is! SendReviewArgs) {
    return _payloadKeyedDesktopPage(
      state,
      payloadId: null,
      child: const SendScreen(),
    );
  }
  return _payloadKeyedDesktopPage(
    state,
    payloadId: args.sendFlowId,
    child: SendReviewScreen(args: args),
  );
}

/// Main application routes for the desktop (large-form-factor) tree.
List<RouteBase> _desktopRoutes(Ref ref) => [
  GoRoute(path: '/home', builder: (_, _) => const HomeScreen()),
  GoRoute(
    path: '/payment-links',
    builder: (_, state) => PaymentLinksScreen(
      initialReceivedCardAddress: state.uri.queryParameters['received'],
      initialCards: state.extra is PaymentLinkCardsSnapshot
          ? state.extra! as PaymentLinkCardsSnapshot
          : null,
    ),
  ),
  GoRoute(
    path: '/send/request-scan',
    builder: (_, state) => PaymentRequestScanScreen(
      networkName: state.uri.queryParameters['network'] ?? 'main',
    ),
  ),
  GoRoute(
    path: '/payment-links/scan',
    builder: (_, state) => DesktopPaymentLinkScanScreen(
      networkName: state.uri.queryParameters['network'] ?? 'main',
      onboarding: false,
    ),
  ),
  GoRoute(
    path: '/migration',
    builder: (_, _) => const IronwoodMigrationEntryScreen(),
  ),
  GoRoute(
    path: '/migration/prepare',
    builder: (_, _) => const IronwoodMigrationPrepareScreen(),
  ),
  GoRoute(
    path: '/migration/intro',
    builder: (_, _) => const IronwoodMigrationFlowScreen(
      step: IronwoodMigrationFlowStep.intro,
    ),
  ),
  GoRoute(
    path: '/migration/how-it-works',
    builder: (_, _) => const IronwoodMigrationFlowScreen(
      step: IronwoodMigrationFlowStep.howItWorks,
    ),
  ),
  GoRoute(
    path: '/migration/what-to-expect',
    builder: (_, _) => const IronwoodMigrationFlowScreen(
      step: IronwoodMigrationFlowStep.whatToExpect,
    ),
  ),
  GoRoute(
    path: '/migration/options',
    builder: (_, _) => const IronwoodMigrationFlowScreen(
      step: IronwoodMigrationFlowStep.options,
    ),
  ),
  GoRoute(
    path: '/migration/review',
    redirect: (_, _) => '/migration/private/review',
  ),
  GoRoute(
    path: '/migration/private/review',
    builder: (_, _) => const IronwoodMigrationFlowScreen(
      step: IronwoodMigrationFlowStep.review,
    ),
  ),
  for (final crossing in PoolCrossing.introduced)
    GoRoute(
      path: crossing.introRoute,
      builder: (_, _) => PoolMigrationIntroScreen(crossing: crossing),
    ),
  for (final crossing in PoolCrossing.values)
    GoRoute(
      path: crossing.reviewRoute,
      builder: (_, _) => PoolMigrationReviewScreen(crossing: crossing),
    ),
  GoRoute(
    path: '/migration/private/status',
    builder: (_, _) => const IronwoodMigrationPrivateStatusScreen(),
  ),
  GoRoute(
    path: '/migration/private/schedule',
    builder: (_, _) => const IronwoodMigrationScheduleScreen(),
  ),
  GoRoute(
    path: '/migration/private/preparation-schedule',
    builder: (_, _) => const IronwoodMigrationPreparationScheduleScreen(),
  ),
  GoRoute(
    path: '/migration/private/keystone/sign',
    redirect: (_, state) =>
        state.extra is List<rust_sync.MigrationScheduledTransfer>
        ? null
        : '/migration/private/review',
    builder: (_, state) => IronwoodMigrationKeystoneCombinedSignScreen(
      approvedSchedule:
          state.extra! as List<rust_sync.MigrationScheduledTransfer>,
    ),
  ),
  GoRoute(
    path: '/migration/private/keystone/denominations/sign',
    redirect: (_, state) =>
        state.extra is List<rust_sync.MigrationScheduledTransfer>
        ? null
        : '/migration/private/review',
    builder: (_, state) => IronwoodMigrationKeystoneDenominationSignScreen(
      approvedSchedule:
          state.extra! as List<rust_sync.MigrationScheduledTransfer>,
    ),
  ),
  GoRoute(
    path: '/migration/private/keystone/batch/sign',
    builder: (_, _) => const IronwoodMigrationKeystoneBatchSignScreen(),
  ),
  GoRoute(path: '/about', builder: (_, _) => const AboutScreen()),
  GoRoute(path: '/address-book', builder: (_, _) => const AddressBookScreen()),
  GoRoute(path: '/activity', builder: (_, _) => const ActivityScreen()),
  GoRoute(
    path: '/activity/swap/:swapId',
    builder: (_, state) {
      final swapId = state.pathParameters['swapId'];
      if (swapId == null || swapId.isEmpty) {
        return const ActivityScreen();
      }
      return SwapActivityDetailScreen(
        swapIntentId: swapId,
        returnTarget: SwapActivityReturnTarget.fromQueryValue(
          state.uri.queryParameters[swapActivityReturnQueryKey],
        ),
        autoSignZecDeposit:
            state.uri.queryParameters[swapActivitySignQueryKey] ==
            swapActivitySignZecDepositValue,
      );
    },
  ),
  GoRoute(
    path: '/activity/tx/:txid',
    builder: (_, state) {
      final txid = state.pathParameters['txid'];
      if (txid == null || txid.isEmpty) {
        return const ActivityScreen();
      }
      final txKind = state.uri.queryParameters['kind'];
      final extra = state.extra;
      if (extra is ActivityTransactionStatusArgs) {
        final args = extra.txKind == null && txKind != null
            ? ActivityTransactionStatusArgs(
                txidHex: extra.txidHex,
                txKind: txKind,
                initialTransaction: extra.initialTransaction,
                initialDetail: extra.initialDetail,
                sourceAccountUuid: extra.sourceAccountUuid,
                giftCard: extra.giftCard,
              )
            : extra;
        return ActivityTransactionStatusScreen(args: args);
      }
      return ActivityTransactionStatusScreen(
        args: ActivityTransactionStatusArgs(txidHex: txid, txKind: txKind),
      );
    },
  ),
  GoRoute(path: '/send', pageBuilder: buildDesktopSendPage),
  GoRoute(
    path: '/donation',
    redirect: (_, _) =>
        kAppFormFactor == AppFormFactor.desktop &&
            donationFeatureEnabledForNetwork(
              ref.read(rpcEndpointProvider).networkName,
            )
        ? null
        : '/settings',
    builder: (_, _) => const DonationScreen(),
  ),
  GoRoute(
    path: '/pay',
    builder: (_, state) {
      final args = state.extra;
      return PayScreen(
        preservePreparedComposer:
            args is PayComposerNavigationArgs && args.preservePreparedComposer,
      );
    },
  ),
  GoRoute(
    path: '/pay/review',
    builder: (_, _) => const SwapReviewScreen(payMode: true),
  ),
  GoRoute(path: '/swap', builder: (_, _) => const SwapScreen()),
  GoRoute(path: '/swap/review', builder: (_, _) => const SwapReviewScreen()),
  GoRoute(path: '/send/review', pageBuilder: buildDesktopSendReviewPage),
  GoRoute(
    path: '/send/keystone/scan',
    builder: (_, state) => KeystoneSendScanScreen(
      args: state.extra is KeystoneSendScanArgs
          ? state.extra! as KeystoneSendScanArgs
          : const KeystoneSendScanArgs(),
    ),
  ),
  GoRoute(
    path: '/send/status',
    pageBuilder: (_, state) {
      final routeArgs = state.extra;
      final retainedArgs = ref.read(sendStatusRoutePayloadProvider);
      final args = resolveSendStatusRoutePayload(
        routePayload: routeArgs,
        retainedPayload: retainedArgs,
        sendFlowId: state.uri.queryParameters['flow'],
      );
      if (routeArgs == null && args != null) {
        log('Send status: restored route payload after router refresh');
      }
      // A native Ledger payment signs before broadcasting. The transparent
      // route keeps the actual review (including a Vault review) underneath.
      if (args is SendReviewArgs &&
          ref
              .read(accountProvider.notifier)
              .isLedgerAccount(args.proposalAccountUuid)) {
        return CustomTransitionPage<Object?>(
          key: state.pageKey,
          name: state.path,
          opaque: false,
          transitionsBuilder: (_, _, _, child) => child,
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          child: SendStatusScreen(args: args, ledgerReview: true),
        );
      }
      return MaterialPage<Object?>(
        key: state.pageKey,
        name: state.name ?? state.path,
        restorationId: state.pageKey.value,
        arguments: <String, String>{
          ...state.pathParameters,
          ...state.uri.queryParameters,
        },
        child: switch (args) {
          KeystoneBroadcastArgs() => SendStatusScreen(
            args: args.reviewArgs,
            keystone: args,
          ),
          LedgerBroadcastArgs() => SendStatusScreen(
            args: args.reviewArgs,
            ledger: args,
          ),
          SendReviewArgs() => SendStatusScreen(args: args),
          _ => const SendScreen(),
        },
      );
    },
  ),
  GoRoute(
    path: '/receive',
    builder: (_, state) => ReceiveScreen(
      initialType: state.uri.queryParameters['pool'] == 'transparent'
          ? ReceiveAddressType.transparent
          : ReceiveAddressType.shielded,
    ),
  ),
  GoRoute(path: '/accounts', builder: (_, _) => const AccountsScreen()),
  GoRoute(path: '/settings', builder: (_, _) => const SettingsScreen()),
  GoRoute(
    path: '/setup/backup',
    builder: (_, state) => SettingsSeedPhraseScreen(
      accountUuid: state.extra is String ? state.extra as String : null,
      showBackupIntro: true,
    ),
  ),
  GoRoute(
    path: '/settings/secret-passphrase',
    builder: (_, state) => SettingsSeedPhraseScreen(
      accountUuid: state.extra is String ? state.extra as String : null,
    ),
  ),
  GoRoute(
    path: '/settings/viewing-key',
    builder: (_, state) => SettingsViewingKeyScreen(
      accountUuid: state.extra is String ? state.extra as String : null,
    ),
  ),
  GoRoute(
    path: '/settings/change-password',
    builder: (_, _) => const SettingsChangePasswordScreen(),
  ),
  GoRoute(
    path: WalletPirEndpointScreen.path,
    builder: (_, _) => const WalletPirEndpointScreen(),
  ),
  GoRoute(
    path: '/settings/endpoint',
    builder: (_, _) => const SettingsEndpointScreen(),
  ),
  ...buildPostQuantumDesktopRoutes(),
  GoRoute(
    path: '/settings/explorer',
    builder: (_, _) => const SettingsExplorerScreen(),
  ),
  GoRoute(
    path: '/settings/link-mobile',
    builder: (_, _) => const WalletLinkDesktopScreen(),
  ),
  GoRoute(
    path: '/settings/uninstall',
    redirect: (_, _) => settingsUninstallSupported() ? null : '/settings',
    builder: (_, _) => const SettingsUninstallScreen(),
  ),
  GoRoute(
    path: '/voting',
    builder: (_, _) => _guardVotingScreen(const VotingPollsScreen()),
  ),
  GoRoute(
    path: '/voting/poll/:roundId',
    builder: (_, state) => _guardVotingScreen(
      VotingProposalDetailScreen(
        roundId: state.pathParameters['roundId'] ?? '',
      ),
    ),
  ),
  GoRoute(
    path: '/voting/poll/:roundId/review',
    builder: (_, state) => _guardVotingScreen(
      VotingReviewScreen(
        request: state.extra is VerifiedVotingRequest
            ? state.extra as VerifiedVotingRequest
            : null,
        roundId: state.pathParameters['roundId'] ?? '',
      ),
    ),
  ),
  GoRoute(
    path: '/voting/poll/:roundId/status',
    builder: (_, state) => _guardVotingScreen(
      VotingStatusScreen(
        roundId: state.pathParameters['roundId'] ?? '',
        accountUuid: state.uri.queryParameters['account'],
      ),
    ),
  ),
  GoRoute(
    path: '/voting/keystone/scan',
    builder: (_, _) => _guardVotingScreen(const KeystoneVotingScanScreen()),
  ),
  GoRoute(
    path: '/voting/poll/:roundId/submitted',
    builder: (_, state) => _guardVotingScreen(
      VotingSubmissionConfirmationScreen(
        roundId: state.pathParameters['roundId'] ?? '',
        accountUuid: state.uri.queryParameters['account'],
      ),
    ),
  ),
  GoRoute(
    path: '/voting/poll/:roundId/results',
    builder: (_, state) => _guardVotingScreen(
      VotingResultsScreen(roundId: state.pathParameters['roundId'] ?? ''),
    ),
  ),
];

Widget _guardVotingScreen(Widget child) {
  return VotingSoftwareAccountGuard(child: child);
}

/// Cross-fade for onboarding page-level transitions. Both legs keep the
/// two screens visible during the dissolve so the acrylic backdrop stays
/// unbroken while the opaque inner panes swap. Shares the curve pair
/// with `IntroZcashScreen`'s internal motion via the motion-token
/// constants in `onboarding_motion.dart`.
Widget _onboardingFadeTransition(
  BuildContext context,
  Animation<double> animation,
  Animation<double> secondaryAnimation,
  Widget child,
) {
  final incoming = CurvedAnimation(
    parent: animation,
    curve: kOnboardingForwardCurve,
    reverseCurve: kOnboardingReverseCurve,
  );
  final outgoing = CurvedAnimation(
    parent: secondaryAnimation,
    curve: kOnboardingForwardCurve,
    reverseCurve: kOnboardingReverseCurve,
  );
  return FadeTransition(
    opacity: incoming,
    child: FadeTransition(
      opacity: Tween<double>(begin: 1.0, end: 0.0).animate(outgoing),
      child: child,
    ),
  );
}

class _WalletNativeTabBarRootHost extends ConsumerWidget {
  const _WalletNativeTabBarRootHost({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (kAppFormFactor != AppFormFactor.mobile ||
        kIsWeb ||
        defaultTargetPlatform != TargetPlatform.iOS) {
      return child;
    }
    final security = ref.watch(appSecurityProvider);
    final privacyLocked = ref.watch(syncKeepAwakePrivacyLockVisibleProvider);
    final account = ref.watch(accountProvider).value;
    final payment = ref.watch(paymentRequestFlowProvider) != null;
    return IosNativeTabBarRootHost(
      hideImmediately:
          security.requiresUnlock ||
          privacyLocked ||
          (account?.accounts.isEmpty ?? true),
      covered: payment,
      sessionIdentity: account?.activeAccountUuid,
      canInteract: () =>
          !ref.read(appSecurityProvider).requiresUnlock &&
          !ref.read(syncKeepAwakePrivacyLockVisibleProvider) &&
          (ref.read(accountProvider).value?.accounts.isNotEmpty ?? false) &&
          ref.read(paymentRequestFlowProvider) == null &&
          !ref
              .read(externalActionGuardProvider)
              .blocks(ExternalAction.navigation),
      child: child,
    );
  }
}

class ZcashWalletApp extends ConsumerWidget {
  const ZcashWalletApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(homeAnnouncementHistoryProvider);
    ref.watch(votingShareTrackingRestorerProvider);
    ref.watch(paymentLinkClaimCoordinatorProvider);
    ref.watch(walletPirServerActivatorProvider);
    final appRouter = ref.watch(_routerProvider);
    final router = appRouter.router;
    final themeMode = ref.watch(themeModeProvider);
    final appLanguage = ref.watch(appLanguageProvider);
    final languages = ref.watch(availableAppLanguagesProvider);

    return MaterialApp.router(
      title: 'Vizor', // l10n-ignore: product name
      debugShowCheckedModeBanner: false,
      theme: buildLegacyLightTheme(),
      darkTheme: buildLegacyDarkTheme(),
      themeMode: themeMode,
      locale: appLocaleFor(appLanguage, languages),
      supportedLocales: [for (final language in languages) language.locale],
      localizationsDelegates: appLocalizationsDelegates,
      routeInformationProvider: router.routeInformationProvider,
      routeInformationParser: appRouter.routeInformationParser,
      routerDelegate: router.routerDelegate,
      backButtonDispatcher: appRouter.backButtonDispatcher,
      onNavigationNotification: appRouter.onNavigationNotification,
      builder: (context, child) {
        final app = AppThemeHost(
          themeMode: themeMode,
          // The inner `GestureDetector` handles global "tap outside clears
          // focus" — `HitTestBehavior.translucent` lets it receive pointer
          // events over empty regions while descendant GestureDetectors
          // (buttons, TextFields) win the gesture arena first, keeping
          // focused buttons focused when re-clicked.
          child: LinuxKeyringGate(
            child: _LinuxUpdateNoticeListener(
              child: _WindowsUpdateStartupCheck(
                child: _WindowsUpdatePromptHost(
                  router: router,
                  child: _IncomingLinkHost(
                    router: router,
                    child: _RpcEndpointFailoverToastListener(
                      child: _DesktopOpaqueWindowBackground(
                        child: IronwoodMigrationCoordinatorHost(
                          child: IronwoodMigrationPrivacyLockHost(
                            child: SyncKeepAwakeNativeHost(
                              child: SyncKeepAwakePrivacyLockHost(
                                child: SyncKeepAwakeInteractionListener(
                                  child: GestureDetector(
                                    onTap: () {
                                      // Leaf-only: skip when the primary focus is a
                                      // `FocusScopeNode` rather than a concrete `FocusNode`.
                                      // Unfocusing the scope itself strips the scope's
                                      // "most-recently-focused child" memory, which leaves the
                                      // next Tab with no deterministic starting point.
                                      final primary =
                                          FocusManager.instance.primaryFocus;
                                      if (primary != null &&
                                          primary is! FocusScopeNode) {
                                        primary.unfocus();
                                      }
                                    },
                                    behavior: HitTestBehavior.translucent,
                                    // Innermost app-level layer: the payment
                                    // request card sits directly over the
                                    // router's content, under the privacy lock
                                    // and the keep-awake hosts above it. The
                                    // link intake that feeds it lives further
                                    // up, in `_IncomingLinkHost`.
                                    child: _WalletNativeTabBarRootHost(
                                      child: PaymentRequestHost(
                                        router: router,
                                        child: LedgerOperationRecoveryHost(
                                          child: MobileKeyboardToolbar(
                                            child: BackgroundAutoLockHost(
                                              router: router,
                                              child: AppReviewHost(
                                                router: router,
                                                child: LedgerBonsaiHost(
                                                  child: child!,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        // Root sheets and overlays sit outside the wallet pane's Navigator.
        // Share the full-window decision before SafeArea or a keyboard can
        // change their local metrics, including while a modal is already open.
        final localized = NativeLanguageSync(
          child: LocaleTypography(child: app),
        );
        return PlatformReduceMotionScope(
          child: kAppFormFactor == AppFormFactor.mobile
              // Only this scope reads MediaQuery. Read in this builder, every
              // host above would rebuild on each frame of a keyboard animation.
              ? Builder(
                  builder: (context) => MobileWindowPolicyScope(
                    policy: MobileWindowPolicy.resolve(MediaQuery.of(context)),
                    child: localized,
                  ),
                )
              : localized,
        );
      },
    );
  }
}

class _MacOSUpdatePrivacyChoiceHost extends ConsumerStatefulWidget {
  const _MacOSUpdatePrivacyChoiceHost({required this.child});

  final Widget child;

  @override
  ConsumerState<_MacOSUpdatePrivacyChoiceHost> createState() =>
      _MacOSUpdatePrivacyChoiceHostState();
}

class _MacOSUpdatePrivacyChoiceHostState
    extends ConsumerState<_MacOSUpdatePrivacyChoiceHost> {
  @override
  void initState() {
    super.initState();
    if (!Platform.isMacOS) return;
    PlatformNetworkPrivacyNativeUpdateCoordinator.registerDisableTorForUpdateHandler(
      () async {
        final notifier = ref.read(networkPrivacyProvider.notifier);
        await notifier.setTorEnabled(false);
        final state = ref.read(networkPrivacyProvider);
        return !state.torEnabled &&
            state.status == NetworkPrivacyConnectionStatus.off;
      },
    );
  }

  @override
  void dispose() {
    if (Platform.isMacOS) {
      PlatformNetworkPrivacyNativeUpdateCoordinator.clearDisableTorForUpdateHandler();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Builds the app-level incoming-link host in isolation.
///
/// The host is private because nothing outside [ZcashWalletApp] builds one;
/// tests need it without the whole app tree so the wallet-reset transition and
/// the native pushes can be driven directly from provider overrides.
@visibleForTesting
Widget buildIncomingLinkHostForTest({
  required GoRouter router,
  required Widget child,
}) => _IncomingLinkHost(router: router, child: child);

/// The single subscriber to the native incoming-link stream.
///
/// All links that arrive on `com.zcash.wallet/payment_uri` are dispatched
/// from here, because there is only one method-call handler to go around and
/// because two independent listeners would each hand every link to their own
/// parser — which is how a Gift Card link's mnemonic-bearing fragment ends up
/// in the ZIP-321 rejection snackbar. `classifyIncomingLink` picks the lane;
/// everything below is per-lane and unchanged from the two hosts this replaced:
///
/// * **payment request** (`zcash:`) — parks in `paymentUriPrefillProvider` and
///   drains through `decidePaymentUriDrain` into a card over the current
///   screen. Route-agnostic: it never navigates on delivery.
/// * **voting request** — both URL forms share one pending request, then
///   the wallet verifies the round and asks for approval.
/// * **gift card** (`https://` on the Vizor origin) — queues in
///   `paymentLinkIntakeProvider` and navigates to `/payment-links`.
/// * **vizor home** — brings an idle, unlocked wallet to `/home`. An active
///   task keeps its screen and receives a notice; the weak home intent is
///   ignored rather than queued for a later jump.
/// * **shared content** (the system share sheet, Android) — resolved by
///   `SharedPaymentInbox` into one of the links above, then handed to that
///   link's lane exactly as if it had been tapped.
///
/// The two intakes defer to each other: a Gift Card waits while a request card
/// is up (`paymentLinkEntryDeferredMessageAtLocation`), and a request waits
/// while a Gift Card signing round holds the busy-surface latch.
class _IncomingLinkHost extends ConsumerStatefulWidget {
  const _IncomingLinkHost({required this.router, required this.child});

  final GoRouter router;
  final Widget child;

  @override
  ConsumerState<_IncomingLinkHost> createState() => _IncomingLinkHostState();
}

/// How long an incoming-link notice stays up. Longer than the default toast:
/// every one of these sentences tells the user something they have to act on
/// (open the link again, finish setup) rather than confirming something they
/// just did.
const _kIncomingLinkNoticeDuration = Duration(seconds: 4);

class _IncomingLinkHostState extends ConsumerState<_IncomingLinkHost> {
  // Notices originate above the router. Resolve our own toast scope so a
  // covered page's more recently mounted host cannot receive them offstage.
  final _toastScopeKey = GlobalKey();
  StreamSubscription<String>? _subscription;
  StreamSubscription<SharedPaymentOutcome>? _sharedSubscription;
  ProviderSubscription<List<VizorPaymentLink>>? _intakeSubscription;

  // --- gift card lane ---
  VizorPaymentLink? _lastDeferredLink;
  bool _navigationScheduled = false;

  // --- payment request lane ---
  var _paymentSequence = 0;
  String? _lastDeferredPrefillId;
  String? _lastHomeNoticeLocation;

  /// Last wallet-existence value seen from [walletProvider]. Used to spot the
  /// true -> false transition of a wallet reset, which must drop a parked link
  /// instead of draining it onto the freshly wiped wallet.
  bool? _lastKnownHasWallet;

  @override
  void initState() {
    super.initState();
    // Seed the wallet-existence baseline before anything can park a link.
    // `ref.listen` below only fires on a *change*, and `AccountNotifier.build`
    // returns the bootstrap snapshot synchronously, so a session that starts
    // locked emits nothing until the user resets the wallet from
    // `/lost-password` (desktop) or the forgot-passcode sheet (mobile, always
    // this case). Without this seed that reset emission looks like the first
    // value ever seen instead of the true -> false reset edge, and the parked
    // link drains onto the freshly wiped wallet.
    _lastKnownHasWallet =
        ref.read(walletProvider).value?.hasWallet ??
        ref.read(appBootstrapProvider).hasWallet;
    widget.router.routerDelegate.addListener(_handleRouteChanged);
    _intakeSubscription = ref.listenManual(
      paymentLinkIntakeProvider.select((state) => state.pendingLinks),
      (_, links) {
        if (links.isNotEmpty) _openPendingPaymentLink();
      },
    );
    final service = ref.read(incomingUriServiceProvider);
    _subscription = service.uriStream.listen(_handleIncomingUri);
    unawaited(service.initialize());
    // A link tapped while a share is still resolving overtakes it, as it
    // would a parked link; the runner numbers both channels so the inbox
    // can tell, see `SharedPaymentInbox`. Only a wallet reset is reported
    // from here.
    _sharedSubscription = ref
        .read(sharedPaymentInboxProvider)
        .outcomes
        .listen(_handleSharedOutcome);
    unawaited(ref.read(sharedPaymentServiceProvider).initialize());
  }

  @override
  void didUpdateWidget(covariant _IncomingLinkHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.router == widget.router) return;
    oldWidget.router.routerDelegate.removeListener(_handleRouteChanged);
    widget.router.routerDelegate.addListener(_handleRouteChanged);
  }

  @override
  void dispose() {
    widget.router.routerDelegate.removeListener(_handleRouteChanged);
    _clearVote();
    unawaited(_subscription?.cancel());
    unawaited(_sharedSubscription?.cancel());
    _intakeSubscription?.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(
      welcomeNetworkSettingsPresentedProvider,
      (_, _) => _openPendingPaymentLink(),
    );
    ref.listen(networkPrivacyProvider, (_, _) => _openPendingPaymentLink());
    ref.listen(appSecurityProvider.select((s) => s.requiresUnlock), (
      _,
      locked,
    ) {
      if (!locked) _drainVote();
    });
    ref.listen(paymentUriPrefillProvider, (_, next) {
      if (next == null) _drainVote();
    });

    ref.listen<AsyncValue<WalletState>>(walletProvider, (_, next) {
      final wallet = next.value;
      if (wallet != null) {
        final hadWallet = _lastKnownHasWallet;
        _lastKnownHasWallet = wallet.hasWallet;
        if (paymentUriShouldDropOnWalletTransition(
          previousHasWallet: hadWallet,
          hasWallet: wallet.hasWallet,
        )) {
          // Wallet reset (uninstall, lost-password reset). Drop the parked
          // ZIP-321 link quietly: draining it here would follow the wipe with
          // a "Set up or import a wallet" notice and a jump to /welcome.
          //
          // Drop parked voting and ZIP-321 requests. A Gift Card is a bearer claim
          // on funds that do not belong to this wallet, so it survives a reset
          // by design — see `paymentLinkIntakeProvider`.
          _clearVote();
          ref.read(paymentUriPrefillProvider.notifier).clear();
          ref.read(paymentRequestFlowProvider.notifier).clear();
          ref.read(sharedPaymentInboxProvider).supersede();
          return;
        }
      }
      _schedulePendingDrain();
    });
    // A hardware signing session keeps the link parked rather than dropping
    // it, so the drain has to be re-run when the hold is given back.
    ref.listen<ExternalActionGuardState>(externalActionGuardProvider, (
      previous,
      next,
    ) {
      final paymentRequestReleased =
          previous?.blocks(ExternalAction.paymentRequest) == true &&
          !next.blocks(ExternalAction.paymentRequest);
      final navigationReleased =
          previous?.blocks(ExternalAction.navigation) == true &&
          !next.blocks(ExternalAction.navigation);
      if (previous?.canProtect == false && next.canProtect) _drainVote();
      if (paymentRequestReleased || navigationReleased) {
        _schedulePendingDrain();
        _openPendingPaymentLink();
      }
      if (!next.blocks(ExternalAction.paymentRequest) &&
          !next.blocks(ExternalAction.navigation)) {
        _lastHomeNoticeLocation = null;
      }
    });
    // Same shape for a send mid-broadcast: the link stays parked until the
    // receipt is on screen, so the drain has to be re-run when it gets there.
    ref.listen<bool>(sendStatusTerminalProvider, (previous, next) {
      if (next && !(previous ?? false)) _schedulePendingDrain();
    });
    // The reciprocal of the busy-surface hold: a Gift Card waits while a
    // request card is up, so answering the card releases it.
    ref.listen<PaymentRequestFlowState?>(paymentRequestFlowProvider, (
      previous,
      next,
    ) {
      if (next == null && previous != null) _openPendingPaymentLink();
    });
    // For payment requests, the unlock screens own the post-unlock
    // navigation for a parked prefill (claim + present the card). Draining
    // here on unlock too would race and clobber that navigation. The wallet
    // listener still covers the loading -> loaded transition.
    return AppToastHost(
      child: KeyedSubtree(
        key: _toastScopeKey,
        child: GiftClaimFailureToastListener(
          router: widget.router,
          child: widget.child,
        ),
      ),
    );
  }

  String get _currentLocation =>
      widget.router.routerDelegate.currentConfiguration.uri.path;

  String? _pendingVote;
  String? _activeVote;
  bool _openingVote = false;
  bool _voteScheduled = false;
  Timer? _voteExpiry;

  void _clearVote() {
    _pendingVote = null;
    _voteExpiry?.cancel();
  }

  void _drainVote() {
    if (_pendingVote == null || _voteScheduled || _openingVote) return;
    _voteScheduled = true;
    WidgetsBinding.instance.endOfFrame.then((_) async {
      _voteScheduled = false;
      if (!mounted || _pendingVote == null || _openingVote) return;
      final location = _currentLocation;
      if (location == '/' ||
          location == '/unlock' ||
          _isRouteOrChild(location, '/gift') ||
          _isRouteOrChild(location, '/payment-links') ||
          !ref.read(externalActionGuardProvider).canProtect ||
          _navigationScheduled ||
          ref.read(paymentLinkIntakeProvider).pendingLink != null ||
          ref.read(paymentUriPrefillProvider) != null ||
          ref.read(walletProvider).value?.hasWallet != true ||
          _incomingEntry(IncomingLinkKind.votingRequest).action !=
              IncomingLinkEntryAction.open) {
        return;
      }
      final target = widget
          .router
          .routerDelegate
          .navigatorKey
          .currentState
          ?.overlay
          ?.context;
      if (target == null || !target.mounted) return;
      final raw = _pendingVote!;
      _clearVote();
      _openingVote = true;
      _activeVote = raw;
      try {
        await openVotingRequest(target, raw);
      } finally {
        _activeVote = null;
        _openingVote = false;
      }
    });
  }

  void _handleIncomingUri(String rawUri) {
    switch (classifyIncomingLink(rawUri)) {
      case IncomingVotingRequestLink(:final raw):
        final link = VotingRequestLink.parse(raw);
        if (link == null) {
          _showLinkToast((l) => l.votingRequestInvalid);
          return;
        }
        if (_currentLocation == votingReviewRoute(link.roundId)) {
          _showLinkToast((l) => l.votingRequestBusy);
          return;
        }
        // A browser retry may deliver the same ballot under the other scheme.
        final canonical = link.encode();
        if (_openingVote || _pendingVote != null) {
          if (_pendingVote != canonical && _activeVote != canonical) {
            _showLinkToast((l) => l.votingRequestBusy);
          }
          return;
        }
        final notice = _incomingEntry(IncomingLinkKind.votingRequest).notice;
        if (notice != null) _showIncomingLinkNotice(notice);
        _pendingVote = canonical;
        _voteExpiry = Timer(const Duration(minutes: 5), _clearVote);
        _drainVote();
      case IncomingPaymentRequestLink(:final raw):
        _handlePaymentRequestLink(raw, PaymentRequestSource.link);
      case IncomingGiftCardLink():
        _handleGiftCardLink(rawUri);
      case IncomingVizorHomeLink():
        _handleHomeLink();
      case IncomingLinkUnknown():
        // Silent by contract — see `classifyIncomingLink`.
        return;
    }
  }

  /// A share takes the lane a tapped link of its kind takes, so every rule
  /// downstream (the park and drain policy, the request card, the Gift Card
  /// queue) applies to it as to a link. A payment request is presented as a
  /// pasted link: warned about the same way, but reviewed rather than
  /// re-scanned, since what was shared is rarely a QR the user can point the
  /// camera at.
  void _handleSharedOutcome(SharedPaymentOutcome outcome) {
    switch (outcome) {
      case SharedPaymentRequest(:final raw):
        _handlePaymentRequestLink(raw, PaymentRequestSource.pastedLink);
      case SharedGiftCard(:final link):
        _handleGiftCardLink(link);
      case SharedPaymentNotice notice:
        _showLinkToast(notice.text);
    }
  }

  IncomingLinkEntryDecision _incomingEntry(IncomingLinkKind kind) {
    final guard = ref.read(externalActionGuardProvider);
    return decideIncomingLinkEntry(
      kind: kind,
      location: _currentLocation,
      locked: ref.read(appSecurityProvider).requiresUnlock,
      navigationBlocked: guard.blocks(ExternalAction.navigation),
      paymentRequestBlocked: guard.blocks(ExternalAction.paymentRequest),
      paymentRequestPresented: _paymentRequestCardPresented,
      activeSendProposal:
          _currentLocation == '/send/review' &&
          widget.router.state.extra is SendReviewArgs,
      sendInFlight: !ref.read(sendStatusTerminalProvider),
    );
  }

  void _handleHomeLink() {
    final origin = _currentLocation;
    // Signing surfaces acquire their holds after mounting. Wait for that
    // boundary, just as payment-request delivery does, then decide once.
    unawaited(
      WidgetsBinding.instance.endOfFrame.then((_) {
        if (!mounted || _currentLocation != origin) return;
        final decision = _incomingEntry(IncomingLinkKind.home);
        if (decision.action == IncomingLinkEntryAction.open) {
          _lastHomeNoticeLocation = null;
          widget.router.go('/home');
        } else if (decision.notice != null &&
            _lastHomeNoticeLocation != origin) {
          _lastHomeNoticeLocation = origin;
          _showIncomingLinkNotice(decision.notice!);
        }
      }),
    );
    WidgetsBinding.instance.scheduleFrame();
  }

  // ---------------------------------------------------------------------
  // Gift card lane
  // ---------------------------------------------------------------------

  void _handleGiftCardLink(String rawUri) {
    final result = ref.read(paymentLinkIntakeProvider.notifier).receive(rawUri);
    if (result == PaymentLinkIntakeResult.rejected) {
      _showRejectedPaymentLinkMessage();
    }
  }

  void _handleRouteChanged() {
    _lastHomeNoticeLocation = null;
    _openPendingPaymentLink();
  }

  void _showRejectedPaymentLinkMessage() {
    final error = ref.read(paymentLinkIntakeProvider).error;
    if (error == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final toastContext = _toastScopeKey.currentContext;
      if (!mounted || toastContext == null) return;
      final l10n = toastContext.l10n;
      showAppToast(
        toastContext,
        switch (error) {
          PaymentLinkIntakeError.queueFull => l10n.paymentLinkIntakeQueueFull,
          PaymentLinkIntakeError.couldNotOpen =>
            l10n.paymentLinkIntakeCouldNotOpen,
        },
        iconName: AppIcons.warning,
        tone: AppToastTone.destructive,
      );
      ref.read(paymentLinkIntakeProvider.notifier).clearError();
    });
  }

  void _openPendingPaymentLink() {
    _drainVote();
    final pendingLink = ref.read(paymentLinkIntakeProvider).pendingLink;
    if (_navigationScheduled ||
        ref.read(appSecurityProvider).requiresUnlock ||
        pendingLink == null) {
      return;
    }
    final location = widget.router.state.matchedLocation;
    // Unlock owns post-authentication navigation. The Payment Links screen
    // owns intake while it is already visible, including its wizard and scanner.
    if (location == '/' ||
        location == '/unlock' ||
        _isRouteOrChild(location, '/payment-links') ||
        _isRouteOrChild(location, '/gift')) {
      return;
    }
    final guard = ref.read(externalActionGuardProvider);
    if (guard.blocks(ExternalAction.navigation) ||
        guard.blocks(ExternalAction.paymentRequest)) {
      final decision = _incomingEntry(IncomingLinkKind.giftCard);
      if (decision.notice != null) {
        _showDeferredPaymentLinkNotice(pendingLink, decision.notice!);
      }
      return;
    }
    if (location == '/welcome' &&
        !(ref.read(walletProvider).value?.hasWallet ??
            ref.read(appBootstrapProvider).hasWallet)) {
      if (ref.read(welcomeNetworkSettingsPresentedProvider) ||
          !welcomeNetworkReady(ref.read(networkPrivacyProvider))) {
        return;
      }
      _navigationScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _navigationScheduled = false;
        if (!mounted ||
            ref
                .read(externalActionGuardProvider)
                .blocks(ExternalAction.navigation) ||
            ref
                .read(externalActionGuardProvider)
                .blocks(ExternalAction.paymentRequest) ||
            widget.router.state.matchedLocation != '/welcome' ||
            ref.read(paymentLinkIntakeProvider).pendingLink == null ||
            ref.read(appSecurityProvider).requiresUnlock ||
            ref.read(welcomeNetworkSettingsPresentedProvider) ||
            !welcomeNetworkReady(ref.read(networkPrivacyProvider))) {
          return;
        }
        widget.router.push('/gift');
      });
      return;
    }
    final deferredNotice = _incomingEntry(IncomingLinkKind.giftCard).notice;
    if (deferredNotice != null) {
      final setupLink = ref.read(giftClaimSetupReturnProvider)?.link;
      for (final queued in ref.read(paymentLinkIntakeProvider).pendingLinks) {
        if (setupLink?.hasSameCanonicalPayload(queued) == true) continue;
        _showDeferredPaymentLinkNotice(queued, deferredNotice);
        break;
      }
      return;
    }
    _lastDeferredLink = null;
    _navigationScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _navigationScheduled = false;
      if (!mounted ||
          ref
              .read(externalActionGuardProvider)
              .blocks(ExternalAction.navigation) ||
          ref
              .read(externalActionGuardProvider)
              .blocks(ExternalAction.paymentRequest) ||
          ref.read(appSecurityProvider).requiresUnlock ||
          ref.read(paymentLinkIntakeProvider).pendingLink == null) {
        return;
      }
      final currentLocation = widget.router.state.matchedLocation;
      if (currentLocation == '/' ||
          currentLocation == '/unlock' ||
          _isRouteOrChild(currentLocation, '/payment-links') ||
          paymentLinkEntryBlockedAtLocation(
            currentLocation,
            paymentRequestCardPresented: _paymentRequestCardPresented,
          )) {
        _openPendingPaymentLink();
        return;
      }
      widget.router.go('/payment-links');
    });
  }

  bool get _paymentRequestCardPresented =>
      ref.read(paymentRequestFlowProvider) != null;

  void _showDeferredPaymentLinkNotice(
    VizorPaymentLink link,
    IncomingLinkNotice notice,
  ) {
    if (identical(_lastDeferredLink, link)) return;
    _lastDeferredLink = link;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final toastContext = _toastScopeKey.currentContext;
      if (!mounted || toastContext == null) return;
      showAppToast(
        toastContext,
        notice.text(toastContext.l10n),
        iconName: AppIcons.warning,
      );
    });
  }

  // ---------------------------------------------------------------------
  // Payment request lane
  // ---------------------------------------------------------------------

  void _handlePaymentRequestLink(
    String rawUri,
    PaymentRequestSource requestSource,
  ) {
    try {
      final replacedParkedPrefill = ref
          .read(paymentUriPrefillProvider.notifier)
          .set(_prefillFromUri(rawUri).withRequestSource(requestSource));
      _schedulePendingDrain();
      if (replacedParkedPrefill) {
        // A batch of links from native on cold start, or a second link while
        // the first is still parked (locked wallet, wallet still loading).
        // Only the newest survives, so say so instead of silently dropping
        // the earlier one.
        _showPaymentUriNotice(PaymentUriNotice.replaced);
      }
    } on Zip321UnsupportedRequestException catch (e) {
      // Do not clear here: a refused link must not wipe a prefill already
      // parked from an earlier valid one.
      log('Payment URI: unsupported: ${e.reason}');
      _showPaymentUriNotice(paymentUriRejectionNotice(e));
    } on Zip321ParseException catch (e) {
      // The parser's message is spec wording written for us, and it echoes
      // fragments of the link's own text; keep it in the log and show the
      // payer one sentence they can act on.
      log('Payment URI: rejected: ${e.message}');
      _showPaymentUriNotice(paymentUriRejectionNotice(e));
    } catch (e) {
      // Defensive: no current parse path reaches this. It shares the drain
      // policy's constant rather than a literal of its own so the two cannot
      // drift into two different sentences for the same "the link is gone".
      // Only `zcash:` links reach this lane, so `$e` cannot carry a Gift
      // Card's mnemonic fragment.
      log('Payment URI: failed to parse: $e');
      _showPaymentUriNotice(PaymentUriNotice.unavailable);
    }
  }

  SendPrefillArgs _prefillFromUri(String rawUri) {
    final request = Zip321PaymentRequest.parse(rawUri);
    if (!request.isSupported) {
      // Its own type, not a parse exception: the link is well-formed and the
      // payer needs a different sentence than a broken one gets.
      throw Zip321UnsupportedRequestException(request.unsupportedReason!);
    }
    final payment = request.primaryPayment;
    return sendPrefillArgsFromZip321Payment(
      id: 'payment-uri-${++_paymentSequence}',
      payment: payment,
    );
  }

  void _schedulePendingDrain() {
    _drainVote();
    // After the next frame's post-frame callbacks, not as one of them. A busy
    // surface takes its hold from a post-frame callback registered in its own
    // initState, so a signing screen whose navigation was requested in this
    // same turn registers that callback *during* the coming frame — after a
    // callback registered here, which would then run first, read a hold count
    // of zero, and present the card over the signing surface. `endOfFrame`
    // completes once every post-frame callback of the frame has run.
    unawaited(
      WidgetsBinding.instance.endOfFrame.then((_) {
        if (!mounted) return;
        _drainPendingPrefill();
      }),
    );
    // endOfFrame requests a frame only while the scheduler is idle. A hold
    // given back from dispose lands here in a post-frame phase, and an idle
    // app (locked, nothing animating) would otherwise sit on the parked link
    // until some unrelated frame happens to be scheduled.
    WidgetsBinding.instance.scheduleFrame();
  }

  void _drainPendingPrefill() {
    final prefillNotifier = ref.read(paymentUriPrefillProvider.notifier);
    final prefill = ref.read(paymentUriPrefillProvider);
    final bootstrap = ref.read(appBootstrapProvider);
    final walletAsync = ref.read(walletProvider);
    final security = ref.read(appSecurityProvider);

    final decision = decidePaymentUriDrain(
      navigationBlocked: ref
          .read(externalActionGuardProvider)
          .blocks(ExternalAction.navigation),
      hasParkedPrefill: prefill != null,
      parkedFor: prefillNotifier.parkedFor,
      hasBlockingFailure: bootstrap.hasBlockingFailure,
      walletIsLoading: walletAsync.isLoading && walletAsync.value == null,
      walletHasError: walletAsync.hasError,
      hasWallet: walletAsync.value?.hasWallet ?? bootstrap.hasWallet,
      isUnlocked: security.isUnlocked,
      matchedLocation: widget.router.state.matchedLocation,
      // In-progress surfaces that own no route of their own — the desktop
      // Keystone shield signing overlay on `/home`, and the Gift Card funding
      // overlay on `/payment-links`.
      hasBusySurface: ref
          .read(externalActionGuardProvider)
          .blocks(ExternalAction.paymentRequest),
      // Desktop review owns a live Rust proposal whose selected inputs stay
      // locked until the screen is disposed. The review also takes a busy hold
      // so leaving it schedules another drain; this route-payload check closes
      // the short mount window before that post-frame hold is acquired.
      hasActiveSendProposal:
          widget.router.state.matchedLocation == '/send/review' &&
          widget.router.state.extra is SendReviewArgs,
      // The receipt screen publishes only the "safe to leave" bit; the policy
      // pairs it with the location, because the flag also reads false when no
      // send has ever run.
      sendIsInFlight: !ref.read(sendStatusTerminalProvider),
      sendGatedByMigration: ref.read(migrationSendGateProvider),
    );

    switch (decision.action) {
      case PaymentUriDrainAction.wait:
        if (prefill != null &&
            decision.notice != null &&
            _lastDeferredPrefillId != prefill.id) {
          _lastDeferredPrefillId = prefill.id;
          _showPaymentUriNotice(decision.notice!);
        }
        return;
      case PaymentUriDrainAction.dropWithMessage:
        prefillNotifier.clear();
        _showPaymentUriNotice(decision.notice!);
      case PaymentUriDrainAction.routeToUnlock:
        // Leave the prefill parked in paymentUriPrefillProvider. The unlock
        // flow claims it and presents the card, so the payment intent is not
        // lost when the link is opened while the wallet is locked.
        widget.router.go('/unlock');
      case PaymentUriDrainAction.routeToWelcome:
        prefillNotifier.clear();
        widget.router.go('/welcome');
        _showPaymentUriNotice(decision.notice!);
      case PaymentUriDrainAction.deliver:
        prefillNotifier.clear();
        // The request is presented over the current screen, not navigated to.
        ref
            .read(paymentRequestFlowProvider.notifier)
            .present(prefill!, source: prefill.requestSource);
    }
  }

  /// Shows one payment-link notice on the app-level toast host.
  ///
  /// The host outlives the screen that asked for the notice, which matters on
  /// the unlock path: the unlock screen navigates in the same turn, so a
  /// notice tied to its own `BuildContext` would never arrive.
  void _showPaymentUriNotice(PaymentUriNotice notice) =>
      _showLinkToast((l10n) => notice.text(l10n));

  void _showIncomingLinkNotice(IncomingLinkNotice notice) =>
      _showLinkToast((l10n) => notice.text(l10n));

  void _showLinkToast(String Function(AppLocalizations l10n) text) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final toastContext = _toastScopeKey.currentContext;
      if (!mounted || toastContext == null) return;
      showAppToast(
        toastContext,
        text(toastContext.l10n),
        duration: _kIncomingLinkNoticeDuration,
        iconName: AppIcons.warning,
      );
    });
    // addPostFrameCallback does not request a frame on its own. An idle app
    // (locked, nothing animating) would otherwise sit on the notice until some
    // unrelated frame happens to be scheduled.
    WidgetsBinding.instance.scheduleFrame();
  }
}

class _WindowsUpdateStartupCheck extends ConsumerStatefulWidget {
  const _WindowsUpdateStartupCheck({required this.child});

  final Widget child;

  @override
  ConsumerState<_WindowsUpdateStartupCheck> createState() =>
      _WindowsUpdateStartupCheckState();
}

class _WindowsUpdateStartupCheckState
    extends ConsumerState<_WindowsUpdateStartupCheck> {
  ProviderSubscription<bool>? _torSubscription;

  @override
  void initState() {
    super.initState();
    _torSubscription = ref.listenManual(
      networkPrivacyProvider.select(
        (state) => switch (state.status) {
          NetworkPrivacyConnectionStatus.off =>
            !state.torEnabled && state.softwareUpdatesAvailable,
          NetworkPrivacyConnectionStatus.connected =>
            state.torEnabled && state.softwareUpdatesAvailable,
          _ => false,
        },
      ),
      (previous, next) {
        if (previous == false && next) {
          unawaited(ref.read(windowsUpdateProvider.notifier).checkOnStartup());
        }
      },
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(ref.read(windowsUpdateProvider.notifier).checkOnStartup());
    });
  }

  @override
  void dispose() {
    _torSubscription?.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _WindowsUpdatePromptHost extends ConsumerStatefulWidget {
  const _WindowsUpdatePromptHost({required this.router, required this.child});

  final GoRouter router;
  final Widget child;

  @override
  ConsumerState<_WindowsUpdatePromptHost> createState() =>
      _WindowsUpdatePromptHostState();
}

class _WindowsUpdatePromptHostState
    extends ConsumerState<_WindowsUpdatePromptHost> {
  final Set<String> _dismissedPromptKeys = {};
  var _routeRebuildScheduled = false;

  @override
  void initState() {
    super.initState();
    widget.router.routerDelegate.addListener(_handleRouteChanged);
  }

  @override
  void didUpdateWidget(covariant _WindowsUpdatePromptHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.router == widget.router) return;
    oldWidget.router.routerDelegate.removeListener(_handleRouteChanged);
    widget.router.routerDelegate.addListener(_handleRouteChanged);
  }

  @override
  void dispose() {
    widget.router.routerDelegate.removeListener(_handleRouteChanged);
    super.dispose();
  }

  void _handleRouteChanged() {
    if (!mounted || _routeRebuildScheduled) return;
    _routeRebuildScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _routeRebuildScheduled = false;
      setState(() {});
    });
  }

  String get _currentPath {
    return widget.router.routerDelegate.currentConfiguration.uri.path;
  }

  bool _canShowForCurrentRoute() =>
      canShowWindowsUpdatePromptAtLocation(_currentPath);

  String _promptKey(WindowsUpdateState state) {
    // Each failure gets its own key: dismissing one must not hide the next.
    final failureOrdinal = state.failure?.ordinal;
    if (failureOrdinal != null) {
      return '${state.status.name}:$failureOrdinal';
    }
    return '${state.status.name}:${state.availableVersion}';
  }

  bool _shouldShowPrompt(WindowsUpdateState state) {
    if (!_canShowForCurrentRoute()) return false;
    if (!state.supported) return false;
    final visibleStatus = switch (state.status) {
      WindowsUpdateStatus.available ||
      WindowsUpdateStatus.downloading ||
      WindowsUpdateStatus.ready ||
      WindowsUpdateStatus.applying => true,
      // Only a failure the user is waiting on earns an interruption. An
      // automatic check that fails is re-run once the route recovers.
      WindowsUpdateStatus.failed => state.failure?.userInitiated ?? false,
      _ => false,
    };
    if (!visibleStatus) return false;
    return !_dismissedPromptKeys.contains(_promptKey(state));
  }

  void _dismiss(WindowsUpdateState state) {
    setState(() {
      _dismissedPromptKeys.add(_promptKey(state));
    });
  }

  BuildContext? _dialogContext() =>
      widget.router.routerDelegate.navigatorKey.currentState?.overlay?.context;

  Future<void> _handleDownload() async {
    final dialogContext = _dialogContext();
    if (dialogContext == null) return;
    await startWindowsUpdateDownload(context: dialogContext, ref: ref);
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(windowsUpdateProvider);
    final showPrompt =
        _shouldShowPrompt(state) &&
        !ref
            .watch(externalActionGuardProvider)
            .blocks(ExternalAction.updatePrompt);

    final notesButton = showPrompt && state.canReadReleaseNotes
        ? ReleaseNotesButton.watch(
            ref,
            state.availableVersion,
            navigatorContext: _dialogContext,
          )
        : null;

    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        Positioned(
          left: AppSpacing.base,
          right: AppSpacing.base,
          bottom: AppSpacing.base,
          child: IgnorePointer(
            ignoring: !showPrompt,
            child: Align(
              alignment: Alignment.bottomRight,
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 220),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                transitionBuilder: (child, animation) {
                  final position = Tween<Offset>(
                    begin: const Offset(0, 0.25),
                    end: Offset.zero,
                  ).animate(animation);
                  return FadeTransition(
                    opacity: animation,
                    // Keep semantics attached through zero-opacity frames
                    // when a dismissed update prompt is shown again.
                    alwaysIncludeSemantics: true,
                    child: SlideTransition(position: position, child: child),
                  );
                },
                child: showPrompt
                    ? _WindowsUpdatePrompt(
                        key: ValueKey(_promptKey(state)),
                        notesButton: notesButton,
                        state: state,
                        onDownload: () {
                          unawaited(_handleDownload());
                        },
                        onRestart: () {
                          if (!_canShowForCurrentRoute() ||
                              ref
                                  .read(externalActionGuardProvider)
                                  .blocks(ExternalAction.updatePrompt)) {
                            return;
                          }
                          unawaited(
                            ref
                                .read(windowsUpdateProvider.notifier)
                                .applyUpdateAndRestart(),
                          );
                        },
                        onRetry: () {
                          unawaited(
                            ref
                                .read(windowsUpdateProvider.notifier)
                                .checkForUpdates(),
                          );
                        },
                        onLater: () => _dismiss(state),
                      )
                    : const SizedBox.shrink(
                        key: ValueKey('empty-windows-update-prompt'),
                      ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _WindowsUpdatePrompt extends StatelessWidget {
  const _WindowsUpdatePrompt({
    required this.notesButton,
    required this.state,
    required this.onDownload,
    required this.onRestart,
    required this.onRetry,
    required this.onLater,
    super.key,
  });

  final ReleaseNotesButton? notesButton;
  final WindowsUpdateState state;
  final VoidCallback onDownload;
  final VoidCallback onRestart;
  final VoidCallback onRetry;
  final VoidCallback onLater;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = AppTheme.of(context) == AppThemeData.dark;
    final l10n = context.l10n;
    final action = _primaryAction(l10n);
    final isAvailable = state.status == WindowsUpdateStatus.available;
    final notes = notesButton;

    return DefaultTextStyle.merge(
      style: const TextStyle(decoration: TextDecoration.none),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 424),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: colors.background.ground,
            borderRadius: BorderRadius.circular(AppRadii.small),
            border: Border.all(
              color: isDark ? colors.border.subtle : colors.border.regular,
            ),
            boxShadow: isDark
                ? null
                : const [
                    BoxShadow(
                      color: Color(0x1A000000),
                      offset: Offset(0, 4),
                      blurRadius: 12,
                    ),
                  ],
          ),
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.s),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _WindowsUpdatePromptIcon(status: state.status),
                    const SizedBox(width: AppSpacing.xs),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _title(l10n),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTypography.labelLarge.copyWith(
                              color: colors.text.accent,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            _message(l10n),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: AppTypography.bodySmall.copyWith(
                              color: colors.text.secondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                if (state.status == WindowsUpdateStatus.downloading) ...[
                  const SizedBox(height: AppSpacing.xs),
                  _WindowsUpdatePromptProgress(
                    progress: state.downloadProgress,
                  ),
                ],
                const SizedBox(height: AppSpacing.s),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    if (!isAvailable && notes != null)
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: notes,
                        ),
                      ),
                    if (_canDismiss()) ...[
                      AppButton(
                        onPressed: onLater,
                        variant: AppButtonVariant.ghost,
                        size: AppButtonSize.small,
                        child: Text(
                          state.status == WindowsUpdateStatus.failed
                              ? l10n.appUpdateDismiss
                              : l10n.appUpdateLater,
                        ),
                      ),
                      if (isAvailable) ...[const Spacer(), ?notes],
                      const SizedBox(width: AppSpacing.xxs),
                    ],
                    AppButton(
                      onPressed: action.onPressed,
                      variant: AppButtonVariant.primary,
                      size: AppButtonSize.small,
                      child: Text(action.label),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _title(AppLocalizations l10n) {
    return switch (state.status) {
      WindowsUpdateStatus.available => l10n.appUpdateAvailableVersionTitle(
        state.availableVersion,
      ),
      WindowsUpdateStatus.downloading => l10n.appUpdateDownloadingTitle,
      WindowsUpdateStatus.ready => l10n.appUpdateReadyTitle,
      WindowsUpdateStatus.applying => l10n.appUpdateRestartingTitle,
      WindowsUpdateStatus.failed => l10n.commonUpdateFailed,
      _ => l10n.appUpdateAvailableTitle,
    };
  }

  String _message(AppLocalizations l10n) {
    return switch (state.status) {
      WindowsUpdateStatus.available => l10n.appUpdateAvailableMessage,
      WindowsUpdateStatus.downloading => l10n.appUpdateDownloadingMessage(
        state.downloadProgress,
      ),
      WindowsUpdateStatus.ready => l10n.appUpdateReadyMessage,
      WindowsUpdateStatus.applying => l10n.appUpdateApplyingMessage,
      WindowsUpdateStatus.failed => state.failureMessage(l10n),
      _ => '',
    };
  }

  bool _canDismiss() {
    return state.status == WindowsUpdateStatus.available ||
        state.status == WindowsUpdateStatus.ready ||
        state.status == WindowsUpdateStatus.failed;
  }

  _WindowsUpdatePromptAction _primaryAction(AppLocalizations l10n) {
    return switch (state.status) {
      WindowsUpdateStatus.available => _WindowsUpdatePromptAction(
        label: l10n.commonDownload,
        onPressed: onDownload,
      ),
      WindowsUpdateStatus.ready => _WindowsUpdatePromptAction(
        label: l10n.updateRestart,
        onPressed: onRestart,
      ),
      WindowsUpdateStatus.downloading => _WindowsUpdatePromptAction(
        label: l10n.appUpdateDownloading,
      ),
      WindowsUpdateStatus.applying => _WindowsUpdatePromptAction(
        label: l10n.appUpdateRestarting,
      ),
      WindowsUpdateStatus.failed => _WindowsUpdatePromptAction(
        label: l10n.commonTryAgain,
        onPressed: onRetry,
      ),
      _ => _WindowsUpdatePromptAction(label: l10n.commonUpdate),
    };
  }
}

class _WindowsUpdatePromptAction {
  const _WindowsUpdatePromptAction({required this.label, this.onPressed});

  final String label;
  final VoidCallback? onPressed;
}

class _WindowsUpdatePromptIcon extends StatelessWidget {
  const _WindowsUpdatePromptIcon({required this.status});

  final WindowsUpdateStatus status;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      width: 32,
      height: 32,
      decoration: BoxDecoration(
        color: colors.background.neutralSubtleOpacity,
        shape: BoxShape.circle,
      ),
      alignment: Alignment.center,
      child: AppIcon(
        switch (status) {
          WindowsUpdateStatus.ready => AppIcons.check,
          WindowsUpdateStatus.failed => AppIcons.warning,
          _ => AppIcons.sync,
        },
        size: 16,
        color: status == WindowsUpdateStatus.failed
            ? colors.icon.warning
            : colors.icon.accent,
      ),
    );
  }
}

class _WindowsUpdatePromptProgress extends StatelessWidget {
  const _WindowsUpdatePromptProgress({required this.progress});

  final int progress;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      height: 4,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: colors.background.neutralSubtleOpacity,
        borderRadius: BorderRadius.circular(AppRadii.full),
      ),
      alignment: Alignment.centerLeft,
      child: FractionallySizedBox(
        widthFactor: progress.clamp(0, 100) / 100,
        heightFactor: 1,
        child: DecoratedBox(
          decoration: BoxDecoration(color: colors.background.inverse),
        ),
      ),
    );
  }
}

class _LinuxUpdateNoticeListener extends ConsumerWidget {
  const _LinuxUpdateNoticeListener({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen<AsyncValue<LinuxUpdateInfo?>>(linuxUpdateProvider, (
      previous,
      next,
    ) {
      final update = next.asData?.value;
      if (update == null) return;

      final previousUpdate = previous?.asData?.value;
      if (previousUpdate?.buildNumber == update.buildNumber) return;

      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!context.mounted) return;
        final messenger = ScaffoldMessenger.maybeOf(context);
        if (messenger == null) return;
        final torEnabled = ref.read(networkPrivacyProvider).torEnabled;
        final l10n = context.l10n;

        messenger.hideCurrentSnackBar();
        messenger.showSnackBar(
          SnackBar(
            content: Consumer(
              builder: (context, ref, _) {
                final message = Text(
                  torEnabled
                      ? l10n.appLinuxUpdateAvailableTor(update.assetVersion)
                      : l10n.appLinuxUpdateAvailable(update.assetVersion),
                );
                if (update.releaseTag != 'release/v${update.assetVersion}' ||
                    update.assetVersion != update.version) {
                  return message;
                }
                final notesButton = ReleaseNotesButton.watch(
                  ref,
                  update.assetVersion,
                  inSnackBar: true,
                );
                if (notesButton == null) return message;
                return Row(
                  children: [
                    Expanded(child: message),
                    notesButton,
                  ],
                );
              },
            ),
            duration: const Duration(seconds: 8),
            action: SnackBarAction(
              label: l10n.appLinuxUpdateOpenInBrowser,
              onPressed: () => unawaited(_openLinuxUpdateRelease(update)),
            ),
          ),
        );
      });
    });

    return child;
  }
}

Future<void> _openLinuxUpdateRelease(LinuxUpdateInfo update) async {
  final uri = Uri.tryParse(update.releaseUrl);
  if (uri == null) return;
  await launchUrl(uri, mode: LaunchMode.externalApplication);
}

class _DesktopOpaqueWindowBackground extends StatelessWidget {
  const _DesktopOpaqueWindowBackground({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!isDesktopLayoutPlatform) {
      return child;
    }
    return ColoredBox(color: context.colors.macosUtility.window, child: child);
  }
}

class _RpcEndpointFailoverToastListener extends StatelessWidget {
  const _RpcEndpointFailoverToastListener({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return NetworkFallbackToastHost(
      child: _NetworkPrivacyStartupToastBridge(
        child: _RpcEndpointFailoverToastBridge(child: child),
      ),
    );
  }
}

class _NetworkPrivacyStartupToastBridge extends ConsumerStatefulWidget {
  const _NetworkPrivacyStartupToastBridge({required this.child});

  final Widget child;

  @override
  ConsumerState<_NetworkPrivacyStartupToastBridge> createState() =>
      _NetworkPrivacyStartupToastBridgeState();
}

class _NetworkPrivacyStartupToastBridgeState
    extends ConsumerState<_NetworkPrivacyStartupToastBridge> {
  @override
  void initState() {
    super.initState();
    ref.listenManual<NetworkPrivacyNotice?>(
      networkPrivacyProvider.select((state) => state.startupNotice),
      (previous, next) {
        if (next == null || next == previous) return;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!context.mounted) return;
          // Walletless mobile Welcome owns this failure in its network
          // sheet, including on the first frame before the modal is pushed.
          // Keep the existing startup toast for locked/existing wallets.
          if (kAppFormFactor == AppFormFactor.mobile &&
              next == NetworkPrivacyNotice.torStartupFailure &&
              ref.read(_routerProvider).router.state.matchedLocation ==
                  '/welcome' &&
              !(ref.read(walletProvider).value?.hasWallet ??
                  ref.read(appBootstrapProvider).hasWallet)) {
            ref.read(networkPrivacyProvider.notifier).clearStartupNotice();
            return;
          }
          showNetworkFallbackToast(
            context,
            next.message(context.l10n),
            duration: const Duration(seconds: 4),
          );
          ref.read(networkPrivacyProvider.notifier).clearStartupNotice();
        });
      },
      fireImmediately: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    return widget.child;
  }
}

class _RpcEndpointFailoverToastBridge extends ConsumerWidget {
  const _RpcEndpointFailoverToastBridge({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen(walletPirServerProvider, (previous, next) {
      final before = previous?.value;
      final after = next.value;
      if (before == null ||
          after == null ||
          before.primary != after.primary ||
          after.customServer != null ||
          after.automatic ||
          after.activeBaseUrl == null ||
          before.usingFallback == after.usingFallback) {
        return;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!context.mounted) return;
        showNetworkFallbackToast(
          context,
          after.usingFallback
              ? context.l10n.settingsPirSwitched
              : context.l10n.settingsPirRestored,
          duration: const Duration(seconds: 4),
        );
      });
    });
    ref.listen<RpcEndpointFailoverEvent?>(
      rpcEndpointFailoverProvider.select((state) => state.lastEvent),
      (previous, next) {
        if (next == null || next.sequence == previous?.sequence) return;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!context.mounted) return;
          showNetworkFallbackToast(context, switch (next.kind) {
            RpcEndpointFailoverEventKind.switchedToFallback =>
              context.l10n.endpointFailoverSwitchedToFallback,
            RpcEndpointFailoverEventKind.switchedToPrimary =>
              context.l10n.endpointFailoverSwitchedBack,
          }, duration: const Duration(seconds: 4));
        });
      },
    );
    return child;
  }
}
