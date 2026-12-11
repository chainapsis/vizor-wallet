// Bonsai scenario: Send refuses an amount above the Quantum-Safe balance, and
// cancelling at Review releases the coins Review reserved, so the same coin can
// pay right after. Run with scripts/e2e/flutter-macos-bonsai-cancel.sh. Checks
// catalog properties W-ERR-01 and W-CANCEL-01.
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/app.dart';

import 'support/bonsai_flow.dart';
import 'support/desktop_regtest_flow.dart';
import 'support/e2e_demo.dart';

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
    await tester.pumpWidget(
      withE2eDemoOverlay(await buildBootstrappedZcashWalletApp()),
    );

    await e2eDemoStep(tester, 'create a new wallet with a fresh seed');
    await createBonsaiWallet(tester);
    final sender = (await bonsaiAccounts()).single.uuid;
    await e2eDemoStep(tester, 'open Receive to get the Quantum-Safe address');
    final senderAddress = await readQuantumSafeAddress(tester);
    // One coin, so a payment that reserves it leaves nothing else to spend.
    await e2eDemoStep(tester, 'fund it with a single 0.3 TAZ coin');
    final funding = await driver.fund(senderAddress, _funding);
    final funded = await driver.confirm(
      funding['txid']! as String,
      bonsaiSpendableConfirmations,
    );
    e2eDemoProof(
      'Funding with one 0.3 TAZ Quantum-Safe coin',
      funding['txid']! as String,
      height: funded['height'],
    );
    await waitForQuantumSafeBalance(
      tester,
      total: _funding,
      available: _funding,
    );
    await e2eDemoStep(tester, 'add a second account to pay');
    await addBonsaiAccount(tester);
    final recipientAddress = await readQuantumSafeAddress(tester);
    await e2eDemoStep(tester, 'switch back to the first account');
    await switchBonsaiAccount(tester, sender);
    await waitForQuantumSafeBalance(
      tester,
      total: _funding,
      available: _funding,
    );

    await checkProperty(driver, 'W-ERR-01', (evidence) async {
      await e2eDemoStep(tester, 'try to send 0.31 TAZ, more than the balance');
      final error = await sendAmountError(
        tester,
        address: recipientAddress,
        amount: _tooMuchText,
      );
      evidence['error'] = error;
      // A phone's amount error is a short button label for any pool.
      expect(
        error,
        contains(bonsaiOnPhone ? 'Not enough ZEC' : 'Not enough Quantum-Safe'),
      );
      await e2eDemoDetail(tester, 'Send refuses it');
      final index = await driver.address(senderAddress);
      expect((index['balance']! as Map)['balance'], _funding.toInt());
      await openBonsaiHome(tester);
    });

    await checkProperty(driver, 'W-CANCEL-01', (evidence) async {
      await e2eDemoStep(tester, 'open Review for 0.1 TAZ, then cancel it');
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
      await e2eDemoStep(
        tester,
        'the coin is free again, so send 0.1 TAZ with it',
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
      e2eDemoProof(
        'Payment of 0.1 TAZ with the released coin',
        coin['txid']! as String,
        height: coin['height'],
      );
    });
    await openBonsaiHome(tester);
    await e2eDemoStep(tester, 'all checks passed');
    await finishBonsaiScenario(tester);
  });
}
