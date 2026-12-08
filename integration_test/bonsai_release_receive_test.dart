// Release-config check: the app built with scripts/release-config/bonsai.json,
// the Bonsai preview's network and fork endpoint, shows a Quantum-Safe address
// on Receive and links transactions to the fork's explorer. The Bonsai demos
// build for the regtest devnet, which this config never uses. Run with
// scripts/e2e/flutter-ios-bonsai-release-receive.sh.
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/app.dart';
import 'package:zcash_wallet/src/core/config/network_config.dart';
import 'package:zcash_wallet/src/core/config/zcash_explorer.dart';

import 'support/bonsai_flow.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initializeZcashWalletRuntime();
  });

  testWidgets('transaction links use the fork explorer', (tester) async {
    expect(
      ZcashNetwork.testnet.isBonsaiReleaseNetwork,
      isTrue,
      reason:
          'build with --dart-define-from-file=scripts/release-config/bonsai.json',
    );
    final link = zcashExplorerTransactionUri(
      networkName: kZcashDefaultNetworkName,
      txidHex: 'ab' * 32,
      txidOrder: ZcashExplorerTxidOrder.display,
    );
    expect(link.host, 'pqtestnet.zecblock.com');
  });

  testWidgets('a new wallet shows a Quantum-Safe address on Receive', (
    tester,
  ) async {
    // A simulator run starts from a fresh install, so there is no wallet to
    // clean up. The regtest cleanup helpers refuse other networks on purpose.
    await tester.pumpWidget(await buildBootstrappedZcashWalletApp());
    await createBonsaiWallet(tester);
    expect(await readQuantumSafeAddress(tester), startsWith('tutest1'));
    await finishBonsaiScenario(tester);
  });
}
