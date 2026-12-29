import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/app.dart';

import 'regtest_mobile_account_management_test.dart';
import 'regtest_mobile_create_sync_test.dart';
import 'regtest_mobile_fallback_endpoint_test.dart';
import 'regtest_mobile_import_sync_test.dart';
import 'regtest_mobile_mempool_receive_test.dart';
import 'regtest_mobile_multi_account_send_test.dart';
import 'regtest_mobile_payment_link_round_trip_test.dart';
import 'regtest_mobile_payment_uri_send_test.dart';
import 'regtest_mobile_slow_height_fallback_test.dart';
import 'support/e2e_runtime_config.dart';
import 'support/mobile_regtest_flow.dart';
import 'support/regtest_lightwalletd_proxy.dart';

/// Fixed iOS Simulator mobile E2E entrypoint for prebuilt binary reuse
/// (`flutter build ios --simulator --debug --dart-define=VIZOR_FORM_FACTOR=mobile`
/// once per profile, then `flutter drive --use-application-binary` across
/// scenarios and backends: Zakura, Zebra, NU7/NU8).
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late E2eRuntimeConfig config;

  setUpAll(() async {
    await initializeZcashWalletRuntime();
    config = await E2eRuntimeConfig.load();
    await applyRegtestActivationHeights(config);
    if (config.birthdayHeight > 0) {
      mobileRegtestBirthdayHeightOverride = config.birthdayHeight;
    }
    final lwdUri = Uri.tryParse(config.lightwalletdUrl);
    if (lwdUri != null && lwdUri.hasPort) {
      RegtestLightwalletdProxy.defaultTargetPort = lwdUri.port;
    }
    debugPrint(
      '[regtest-mobile-suite-runner] scenario=${config.scenario} '
      'backend=${config.backend} nu63=${config.nu63Height} '
      'nu7=${config.nu7Height} nu8=${config.nu8Height} '
      'pq=${config.pqHeight} birthday=${config.birthdayHeight} '
      'lwd=${config.lightwalletdUrl} rpc=${config.zcashdRpcUrl} '
      'driver=${config.driverUrl}',
    );
  });

  testWidgets('dispatches configured mobile regtest E2E scenario', (
    tester,
  ) async {
    RegtestLightwalletdProxy? fallbackProxy;
    if (config.extra['start_fallback_proxy_on_9067'] == true) {
      fallbackProxy = RegtestLightwalletdProxy(
        listenPort: 9067,
        normalizeRegtestChainName: true,
        log: (m) => debugPrint('[mobile-fallback-9067-proxy] $m'),
      );
      await fallbackProxy.start();
      addTearDown(fallbackProxy.stop);
    }

    switch (config.scenario) {
      case 'flutter.ios.create-sync':
        await runRegtestMobileCreateSyncTest(tester);
      case 'flutter.ios.import-sync':
        await runRegtestMobileImportSyncTest(tester);
      case 'flutter.ios.account-management':
        await runRegtestMobileAccountManagementTest(tester);
      case 'flutter.ios.multi-account-send':
        await runRegtestMobileMultiAccountSendTest(tester);
      case 'flutter.ios.mempool-receive':
        await runRegtestMobileMempoolReceiveTest(tester);
      case 'flutter.ios.payment-uri-send':
        await runRegtestMobilePaymentUriSendTest(tester);
      case 'flutter.ios.payment-link-round-trip':
        await runRegtestMobilePaymentLinkRoundTripTest(tester);
      case 'flutter.ios.fallback-endpoint':
        await runRegtestMobileFallbackEndpointTest(tester);
      case 'flutter.ios.slow-height-fallback':
        await runRegtestMobileSlowHeightFallbackTest(
          tester,
          unifiedAddress: (config.extra['unified_address'] as String? ?? '')
              .trim(),
          driverUrl: config.driverUrl,
        );
      default:
        fail(
          'Unknown or unsupported mobile E2E scenario "${config.scenario}".',
        );
    }
  }, timeout: const Timeout(Duration(minutes: 20)));
}
