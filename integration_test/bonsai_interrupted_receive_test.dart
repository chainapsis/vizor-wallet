// Bonsai interrupted, part 3: the app starts again after part 2
// (bonsai_interrupted_resume_test.dart) stopped it right after a new account
// saved its Quantum-Safe address and before showing it. Receive shows that
// address, and a payment to it is found (W-RESTART-03).
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/app.dart';

import 'support/bonsai_flow.dart';
import 'support/desktop_regtest_flow.dart';
import 'support/e2e_demo.dart';

final _funding = BigInt.from(20_000_000);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initializeZcashWalletRuntime();
  });

  testWidgets('Receive shows the address saved before a stop', (tester) async {
    final driver = BonsaiDriver.fromEnvironment();
    final stop = await takeAppStop();

    await checkProperty(driver, 'W-RESTART-03', (evidence) async {
      expect(stop.point, 'pq-receiver-issued');
      final [account, issued] = stop.detail.split(' ');
      evidence['issued'] = issued;
      // No cleanup: this is the same install, started again.
      await tester.pumpWidget(
        withE2eDemoOverlay(await buildBootstrappedZcashWalletApp()),
      );
      await e2eDemoStep(
        tester,
        'part 3: start the app again and unlock the same wallet',
      );
      await unlockDesktopRegtestWallet(tester);
      expect((await bonsaiAccounts()).map((a) => a.uuid), contains(account));

      await e2eDemoStep(
        tester,
        "the second account's Receive shows the address saved just before "
        'the app quit',
      );
      await switchBonsaiAccount(tester, account);
      final shown = await readQuantumSafeAddress(tester);
      evidence['shown'] = shown;
      expect(shown, issued, reason: 'Receive shows the saved address');

      await e2eDemoStep(tester, 'pay 0.2 TAZ to it, and the wallet finds it');
      final funding = await driver.fund(issued, _funding);
      final funded = await driver.confirm(
        funding['txid']! as String,
        bonsaiSpendableConfirmations,
      );
      evidence['txid'] = funding['txid'];
      e2eDemoProof(
        'Payment of 0.2 TAZ to the saved address',
        funding['txid']! as String,
        height: funded['height'],
      );
      await waitForQuantumSafeBalance(
        tester,
        total: _funding,
        available: _funding,
      );
    });
    await e2eDemoStep(tester, 'all checks passed');
    await finishBonsaiScenario(tester);
  });
}
