import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zcash_wallet/app.dart';
import 'package:zcash_wallet/src/core/config/network_config.dart';
import 'package:zcash_wallet/src/features/onboarding/providers/vault_beta_provider.dart';
import 'package:zcash_wallet/src/rust/api/vault.dart';
import 'package:zcash_wallet/src/rust/api/wallet.dart' as wallet;

import 'support/desktop_regtest_flow.dart';
import 'support/e2e_runtime_config.dart';
import 'support/regtest_rpc_client.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Regtest refuses Vault even with the beta enabled', (
    tester,
  ) async {
    await initializeZcashWalletRuntime();
    final config = await E2eRuntimeConfig.load();
    await applyRegtestActivationHeights(config);
    await runRegtestVaultNetworkTest(tester, config);
  });
}

Future<void> runRegtestVaultNetworkTest(
  WidgetTester tester,
  E2eRuntimeConfig config,
) async {
  await cleanupDesktopRegtestWallet();
  addTearDown(cleanupDesktopRegtestWallet);
  final node = RegtestRpcClient(
    lightwalletdUrl: config.lightwalletdUrl,
    zcashdRpcUrl: config.zcashdRpcUrl,
    driverUrl: config.driverUrl,
  );
  final height = await node.rpc<int>('getblockcount');
  await node.mineViaDriver(1);
  final tip = await wallet.getLatestBlockHeight(
    lightwalletdUrl: config.lightwalletdUrl,
    network: kZcashDefaultNetworkName,
  );
  expect(tip.toInt(), height + 1);

  const key = 'vizor_vault_beta';
  final preferences = await SharedPreferences.getInstance();
  final previous = preferences.getBool(key);
  addTearDown(() async {
    if (previous == null) {
      await preferences.remove(key);
    } else {
      await preferences.setBool(key, previous);
    }
  });
  await preferences.setBool(key, true);
  await tester.pumpWidget(await buildBootstrappedZcashWalletApp());
  await tapAppButton(tester, const ValueKey('welcome_import_wallet_button'));
  final hardware = find.byKey(const ValueKey('desktop_import_hardware_card'));
  await pumpUntil(
    tester,
    () => tester.any(hardware),
    description: 'import options',
  );
  final scope = ProviderScope.containerOf(
    tester.element(hardware),
    listen: false,
  );
  expect(await scope.read(vaultBetaProvider.future), isTrue);
  await tester.pump();
  expect(find.byKey(const ValueKey('desktop_import_vault_card')), findsNothing);
  await expectLater(
    openVaultAccountScan(walletNetwork: kZcashDefaultNetworkName),
    throwsA(predicate((e) => e.toString().contains('UnsupportedNetwork'))),
  );
  expect(await node.rpc<List<Object?>>('getrawmempool'), isEmpty);
  e2eLog('Vault rejected on Regtest');
}
