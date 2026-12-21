import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/app.dart';

import 'regtest_import_sync_test.dart';
import 'regtest_mempool_receive_history_test.dart';
import 'regtest_multi_account_send_test.dart';
import 'regtest_payment_link_round_trip_test.dart';
import 'regtest_payment_request_round_trip_test.dart';
import 'regtest_payment_uri_locked_send_test.dart';
import 'regtest_payment_uri_send_test.dart';
import 'regtest_shield_transparent_test.dart';
import 'regtest_tex_send_test.dart';
import 'support/desktop_regtest_flow.dart';
import 'support/e2e_runtime_config.dart';

/// Fixed macOS E2E entrypoint for prebuilt binary reuse (`flutter build macos`
/// once, then `flutter drive --use-application-binary` across scenarios and
/// regtest backends: Zakura, Zebra, NU7/NU8).
///
/// Preset/fallback endpoint scenarios are intentionally excluded from this
/// pooled lightwalletd-override runner so they exercise endpoint selection and
/// failover directly.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late E2eRuntimeConfig config;

  setUpAll(() async {
    await initializeZcashWalletRuntime();
    config = await E2eRuntimeConfig.load();
    await applyRegtestActivationHeights(config);
    desktopRegtestBirthdayHeightOverride = config.birthdayHeight;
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
    switch (config.scenario) {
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
      case 'flutter.macos.shield-transparent':
        await runRegtestShieldTransparentTest(tester);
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
      default:
        fail('Unknown or unsupported E2E scenario "${config.scenario}".');
    }
  }, timeout: const Timeout(Duration(minutes: 20)));
}
