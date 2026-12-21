import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/app.dart';

import 'regtest_import_sync_test.dart';
import 'regtest_multi_account_send_test.dart';
import 'support/e2e_runtime_config.dart';

/// Fixed E2E entrypoint designed for prebuilt binary reuse (`flutter build`
/// once, then `flutter drive --use-application-binary` per scenario/backend).
///
/// Preset/fallback endpoint tests are intentionally excluded from this pooled
/// loopback-proxy runner because they exercise endpoint selection and fallback
/// behavior directly.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late E2eRuntimeConfig config;

  setUpAll(() async {
    await initializeZcashWalletRuntime();
    config = await E2eRuntimeConfig.load();
    await applyRegtestActivationHeights(config);
    debugPrint(
      '[regtest-suite-runner] scenario=${config.scenario} '
      'backend=${config.backend} nu63=${config.nu63Height} '
      'nu7=${config.nu7Height} nu8=${config.nu8Height} '
      'pq=${config.pqHeight} birthday=${config.birthdayHeight} '
      'lwd=${config.lightwalletdUrl} rpc=${config.zcashdRpcUrl}',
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
      default:
        fail(
          'Unknown or unsupported E2E scenario "${config.scenario}". '
          'Expected one of: flutter.macos.multi-account-send, '
          'flutter.macos.import-sync.',
        );
    }
  }, timeout: const Timeout(Duration(minutes: 10)));
}
