// Bonsai restart, part 2: the app starts again on part 1's wallet
// (bonsai_restart_prepare_test.dart), shows the same Quantum-Safe address, and
// spends a coin paid to it. Checks catalog property W-RESTART-02.
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/app.dart';

import 'support/bonsai_flow.dart';
import 'support/desktop_regtest_flow.dart';

final _funding = BigInt.from(30_000_000);
final _payment = BigInt.from(10_000_000);
const _paymentText = '0.1';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initializeZcashWalletRuntime();
  });

  testWidgets('a restarted wallet keeps its Quantum-Safe address and key', (
    tester,
  ) async {
    final driver = BonsaiDriver.fromEnvironment();
    final saved = (await driver.stashGet('restart'))! as Map<String, Object?>;
    // No cleanup: this is the same install, started again.
    await tester.pumpWidget(await buildBootstrappedZcashWalletApp());
    await unlockDesktopRegtestWallet(tester);

    await checkProperty(driver, 'W-RESTART-02', (evidence) async {
      final before = saved['address']! as String;
      final account = saved['account']! as String;
      expect((await bonsaiAccounts()).single.uuid, account);
      final after = await readQuantumSafeAddress(tester);
      evidence.addAll({'before': before, 'after': after});
      expect(after, before, reason: 'the unpaid receiver survives the restart');

      // Spending the coin needs the key regenerated after the restart to match
      // the one the address committed to before it.
      final funding = await driver.fund(after, _funding);
      await driver.confirm(
        funding['txid']! as String,
        bonsaiSpendableConfirmations,
      );
      await waitForQuantumSafeBalance(
        tester,
        total: _funding,
        available: _funding,
      );
      final legacy = await readLegacyAddress(account);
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
    });
    await finishBonsaiScenario(tester);
  });
}
