// Bonsai restart, part 2: the app starts again on part 1's wallet
// (bonsai_restart_prepare_test.dart), then receives and spends a coin paid to
// the address part 1 showed. Checks catalog property W-RESTART-02.
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/app.dart';

import 'support/bonsai_flow.dart';
import 'support/desktop_regtest_flow.dart';
import 'support/e2e_demo.dart';

final _funding = BigInt.from(30_000_000);
final _payment = BigInt.from(10_000_000);
const _paymentText = '0.1';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initializeZcashWalletRuntime();
  });

  testWidgets(
    'a restarted wallet spends from its pre-restart Quantum-Safe address',
    (tester) async {
      final driver = BonsaiDriver.fromEnvironment();
      final saved = (await driver.stashGet('restart'))! as Map<String, Object?>;
      // No cleanup: this is the same install, started again.
      await tester.pumpWidget(
        withE2eDemoOverlay(await buildBootstrappedZcashWalletApp()),
      );
      await e2eDemoStep(
        tester,
        'part 2: start the app again and unlock the same wallet',
      );
      await unlockDesktopRegtestWallet(tester);

      await checkProperty(driver, 'W-RESTART-02', (evidence) async {
        final before = saved['address']! as String;
        final account = saved['account']! as String;
        expect((await bonsaiAccounts()).single.uuid, account);
        // Receive moves to a new address only once one pays the current one,
        // and that choice is saved, so a restart shows the same address.
        await e2eDemoStep(
          tester,
          'open Receive: it still shows the same address',
        );
        final after = await readQuantumSafeAddress(tester);
        evidence.addAll({'before': before, 'after': after});
        expect(after, before, reason: 'an unpaid address survives a restart');

        // Spending a coin paid to the pre-restart address needs the key the
        // wallet regenerates for it to match the one that address committed to.
        await e2eDemoStep(
          tester,
          'fund the address from before the restart with 0.3 TAZ',
        );
        final funding = await driver.fund(before, _funding);
        final funded = await driver.confirm(
          funding['txid']! as String,
          bonsaiSpendableConfirmations,
        );
        e2eDemoProof(
          'Funding of 0.3 TAZ to the address from before the restart',
          funding['txid']! as String,
          height: funded['height'],
        );
        await waitForQuantumSafeBalance(
          tester,
          total: _funding,
          available: _funding,
        );
        await e2eDemoStep(tester, 'the wallet holds 0.3 TAZ');
        final legacy = await readLegacyAddress(account);
        await e2eDemoStep(
          tester,
          'send 0.1 TAZ to its own transparent address, spending that coin',
        );
        await sendFromHome(
          tester,
          address: legacy,
          amount: _paymentText,
          quantumSafeLabel: false,
        );
        await driver.mine(1);
        final coin = await driver.waitForCoinOf(legacy, _payment);
        final tx = await driver.tx(coin['txid']! as String);
        evidence.addAll({
          'fundingTxid': funding['txid'],
          'txid': coin['txid'],
          'tx': tx,
        });
        expect(tx['pqInputs'], greaterThan(0), reason: 'spends the PQ coin');
        e2eDemoProof(
          'Payment of 0.1 TAZ spending the coin',
          coin['txid']! as String,
          height: tx['height'],
        );
      });
      await e2eDemoStep(tester, 'all checks passed');
      await finishBonsaiScenario(tester);
    },
  );
}
