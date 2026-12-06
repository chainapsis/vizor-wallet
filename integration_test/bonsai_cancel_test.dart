// Bonsai scenario: Send refuses an amount above the Quantum-Safe balance, and
// cancelling at Review releases the coins Review reserved, so the same coin can
// pay right after. Run with scripts/e2e/flutter-macos-bonsai-cancel.sh. Checks
// catalog properties W-ERR-01 and W-CANCEL-01.
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/app.dart';

import 'support/bonsai_flow.dart';
import 'support/desktop_regtest_flow.dart';

final _funding = BigInt.from(30_000_000);
const _tooMuchText = '0.31';
final _payment = BigInt.from(10_000_000);
const _paymentText = '0.1';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initializeZcashWalletRuntime();
  });

  testWidgets('refuses too large a payment and releases coins on cancel', (
    tester,
  ) async {
    final driver = BonsaiDriver.fromEnvironment();
    e2eLog('profile ${(await driver.profile())['name']}');
    await cleanupBonsaiWallet();
    await tester.pumpWidget(await buildBootstrappedZcashWalletApp());

    await createBonsaiWallet(tester);
    final sender = (await bonsaiAccounts()).single.uuid;
    final senderAddress = await readQuantumSafeAddress(tester);
    // One coin, so a payment that reserves it leaves nothing else to spend.
    final funding = await driver.fund(senderAddress, _funding);
    await driver.confirm(
      funding['txid']! as String,
      bonsaiSpendableConfirmations,
    );
    await waitForQuantumSafeBalance(
      tester,
      total: _funding,
      available: _funding,
    );
    await addBonsaiAccount(tester);
    final recipientAddress = await readQuantumSafeAddress(tester);
    await switchBonsaiAccount(tester, sender);
    await waitForQuantumSafeBalance(
      tester,
      total: _funding,
      available: _funding,
    );

    await checkProperty(driver, 'W-ERR-01', (evidence) async {
      final error = await sendAmountError(
        tester,
        address: recipientAddress,
        amount: _tooMuchText,
      );
      evidence['error'] = error;
      expect(error, contains('Not enough Quantum-Safe'));
      final index = await driver.address(senderAddress);
      expect((index['balance']! as Map)['balance'], _funding.toInt());
      await openBonsaiHome(tester);
    });

    await checkProperty(driver, 'W-CANCEL-01', (evidence) async {
      await openSendReview(
        tester,
        address: recipientAddress,
        amount: _paymentText,
      );
      await cancelSendReview(tester);
      await openBonsaiHome(tester);
      await waitForQuantumSafeBalance(
        tester,
        total: _funding,
        available: _funding,
      );
      // The only coin pays again at once, which a leftover reservation would block.
      await sendFromHome(
        tester,
        address: recipientAddress,
        amount: _paymentText,
      );
      await driver.mine(bonsaiSpendableConfirmations);
      final coin = await driver.waitForCoinOf(recipientAddress, _payment);
      evidence['txid'] = coin['txid'];
      evidence['height'] = coin['height'];
    });
    await openBonsaiHome(tester);
    await finishBonsaiScenario(tester);
  });
}
