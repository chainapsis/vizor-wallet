import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/app.dart';

import 'regtest_custom_endpoint_no_fallback_test.dart';
import 'regtest_fallback_endpoint_test.dart';
import 'regtest_gift_card_removal_resume_test.dart';
import 'regtest_gift_card_response_resume_test.dart';
import 'regtest_gift_card_tracking_prepare_test.dart';
import 'regtest_gift_card_tracking_resume_test.dart';
import 'regtest_import_sync_test.dart';
import 'regtest_mempool_receive_history_test.dart';
import 'regtest_multi_account_send_test.dart';
import 'regtest_payment_link_batch_restart_prepare_test.dart';
import 'regtest_payment_link_batch_restart_resume_test.dart';
import 'regtest_payment_link_failure_prepare_test.dart';
import 'regtest_payment_link_failure_reorg_resume_test.dart';
import 'regtest_payment_link_restart_prepare_test.dart';
import 'regtest_payment_link_restart_resume_test.dart';
import 'regtest_payment_link_round_trip_test.dart';
import 'regtest_payment_request_round_trip_test.dart';
import 'regtest_payment_uri_locked_send_test.dart';
import 'regtest_payment_uri_send_test.dart';
import 'regtest_shield_transparent_retry_test.dart';
import 'regtest_shield_transparent_test.dart';
import 'regtest_slow_height_fallback_test.dart';
import 'regtest_sync_startup_stall_recovery_test.dart';
import 'regtest_tex_send_test.dart';
import 'regtest_vault_network_test.dart';
import 'support/desktop_regtest_flow.dart';
import 'support/e2e_runtime_config.dart';
import 'support/gift_card_outcomes_flow.dart';
import 'support/regtest_lightwalletd_proxy.dart';
import 'support/regtest_progress.dart';

/// Fixed macOS E2E entrypoint for prebuilt binary reuse (`flutter build macos`
/// once per build profile, then `flutter drive --use-application-binary` across
/// scenarios and regtest backends: Zakura, Zebra, NU7/NU8).
///
/// Build profiles:
/// - `default`: compiles with `ZCASH_E2E_LIGHTWALLETD_URL` pointing to the
///   lane's fixed loopback proxy.
/// - `no_lwd_override`: omits `ZCASH_E2E_LIGHTWALLETD_URL` so preset/fallback
///   and in-test fault-injection proxy scenarios exercise genuine endpoint
///   selection without bootstrap overrides.
void main() {
  debugPrintSynchronously(
    '[regtest-drive] appMain us=${DateTime.now().microsecondsSinceEpoch}',
  );
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  tearDownAll(() {
    debugPrintSynchronously(
      '[regtest-drive] tearDownAll us=${DateTime.now().microsecondsSinceEpoch}',
    );
  });

  late E2eRuntimeConfig config;

  setUpAll(() async {
    final timer = RegtestStepTimer();
    await initializeZcashWalletRuntime();
    config = await E2eRuntimeConfig.load();
    await applyRegtestActivationHeights(config);
    desktopRegtestBirthdayHeightOverride = config.birthdayHeight;
    final lwdUri = Uri.tryParse(config.lightwalletdUrl);
    if (lwdUri != null && lwdUri.hasPort) {
      RegtestLightwalletdProxy.defaultTargetPort = lwdUri.port;
    }
    timer.finish(RegtestStep.runtimeSetup);
    debugPrint(
      '[regtest-suite-runner] scenario=${config.scenario} '
      'backend=${config.backend} nu63=${config.nu63Height} '
      'nu7=${config.nu7Height} nu8=${config.nu8Height} '
      'pq=${config.pqHeight} birthday=${config.birthdayHeight} '
      'lwd=${config.lightwalletdUrl} rpc=${config.zcashdRpcUrl} '
      'driver=${config.driverUrl}',
    );
  });

  testWidgets('dispatches configured regtest E2E scenario', (tester) async {
    RegtestLightwalletdProxy? fallbackProxy;
    if (config.extra['start_fallback_proxy_on_9067'] == true) {
      fallbackProxy = RegtestLightwalletdProxy(
        listenPort: 9067,
        normalizeRegtestChainName: true,
        log: (m) => debugPrint('[fallback-9067-proxy] $m'),
      );
      await fallbackProxy.start();
      addTearDown(fallbackProxy.stop);
    }
    switch (config.scenario) {
      case 'flutter.macos.vault-network':
        await runRegtestVaultNetworkTest(tester, config);
      case 'flutter.macos.payment-link-recovery.prepare':
        await runRegtestPaymentLinkFailurePrepareTest(tester);
      case 'flutter.macos.payment-link-recovery.resume':
        await runRegtestPaymentLinkFailureReorgResumeTest(tester);
      case 'flutter.macos.gift-card-competition.prepare':
        await prepareGiftOutcome(tester, competition: true);
      case 'flutter.macos.gift-card-competition.resume':
        await runRegtestGiftCardRemovalResumeTest(tester);
      case 'flutter.macos.gift-card-response-loss.prepare':
        await prepareGiftOutcome(tester, competition: false);
      case 'flutter.macos.gift-card-response-loss.resume':
        await runRegtestGiftCardResponseResumeTest(tester);
      case 'flutter.macos.mempool-expiry':
        await runRegtestMempoolExpiryTest(
          tester,
          birthdayHeight: config.birthdayHeight,
        );
      case 'flutter.macos.multi-account-send':
        await runRegtestMultiAccountSendTest(
          tester,
          lightwalletdUrl: config.lightwalletdUrl,
          zcashdRpcUrl: config.zcashdRpcUrl,
          birthdayHeight: config.birthdayHeight,
        );
      case 'flutter.macos.import-sync':
        await runRegtestImportSyncTest(
          tester,
          birthdayHeight: config.birthdayHeight,
        );
      case 'flutter.macos.payment-uri-send':
        await runRegtestPaymentUriSendTest(
          tester,
          birthdayHeight: config.birthdayHeight,
        );
      case 'flutter.macos.payment-uri-locked-send':
        await runRegtestPaymentUriLockedSendTest(
          tester,
          birthdayHeight: config.birthdayHeight,
        );
      case 'flutter.macos.payment-request-round-trip':
        await runRegtestPaymentRequestRoundTripTest(
          tester,
          birthdayHeight: config.birthdayHeight,
        );
      case 'flutter.macos.payment-link-round-trip':
        await runRegtestPaymentLinkRoundTripTest(tester);
      case 'flutter.macos.payment-link-restart.prepare':
        await runRegtestPaymentLinkRestartPrepareTest(tester);
      case 'flutter.macos.payment-link-restart.resume':
        await runRegtestPaymentLinkRestartResumeTest(tester);
      case 'flutter.macos.gift-card-tracking.prepare':
        await runRegtestGiftCardTrackingPrepareTest(tester);
      case 'flutter.macos.gift-card-tracking.resume':
        await runRegtestGiftCardTrackingResumeTest(tester);
      case 'flutter.macos.payment-link-batch-restart.prepare':
        await runRegtestPaymentLinkBatchRestartPrepareTest(tester);
      case 'flutter.macos.payment-link-batch-restart.resume':
        await runRegtestPaymentLinkBatchRestartResumeTest(tester);
      case 'flutter.macos.shield-transparent':
        await runRegtestShieldTransparentTest(tester);
      case 'flutter.macos.shield-transparent-retry':
        await runRegtestShieldTransparentRetryTest(tester);
      case 'flutter.macos.mempool-receive-history':
        await runRegtestMempoolReceiveHistorySteadyTest(
          tester,
          birthdayHeight: config.birthdayHeight,
        );
      case 'flutter.macos.mempool-during-sync':
        await runRegtestMempoolDuringSyncTest(
          tester,
          birthdayHeight: config.birthdayHeight,
        );
      case 'flutter.macos.tex-send':
        await runRegtestTexSendTest(
          tester,
          texAddress: (config.extra['tex_address'] as String? ?? '').trim(),
          birthdayHeight: config.birthdayHeight,
        );
      case 'flutter.macos.fallback-endpoint':
        await runRegtestFallbackEndpointTest(
          tester,
          birthdayHeight: config.birthdayHeight,
        );
      case 'flutter.macos.slow-height-fallback':
        await runRegtestSlowHeightFallbackTest(
          tester,
          unifiedAddress: (config.extra['unified_address'] as String? ?? '')
              .trim(),
          driverUrl: config.driverUrl,
          birthdayHeight: config.birthdayHeight,
        );
      case 'flutter.macos.custom-endpoint-no-fallback':
        await runRegtestCustomEndpointNoFallbackTest(tester);
      case 'flutter.macos.sync-startup-stall-recovery':
        await runRegtestSyncStartupStallRecoveryTest(tester);
      default:
        fail('Unknown or unsupported E2E scenario "${config.scenario}".');
    }
  }, timeout: const Timeout(Duration(minutes: 20)));
}
