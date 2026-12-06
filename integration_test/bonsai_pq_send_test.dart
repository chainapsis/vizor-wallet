// Bonsai scenario: a wallet holding only Quantum-Safe funds pays another
// wallet's Quantum-Safe address, and both sides see the result. Run with
// scripts/e2e/flutter-macos-bonsai-pq-send.sh.
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/app.dart';

import 'support/bonsai_flow.dart';
import 'support/desktop_regtest_flow.dart';

final _funding = BigInt.from(50_000_000);
final _payment = BigInt.from(20_000_000);
const _paymentText = '0.2';
// ZIP 317 fees for these payments are far below this bound.
final _maxFee = BigInt.from(100_000);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initializeZcashWalletRuntime();
  });

  testWidgets('pays a Quantum-Safe address from Quantum-Safe funds', (
    tester,
  ) async {
    final driver = BonsaiDriver.fromEnvironment();
    e2eLog('profile ${(await driver.profile())['name']}');
    await cleanupBonsaiWallet();
    await tester.pumpWidget(await buildBootstrappedZcashWalletApp());

    await createBonsaiWallet(tester);
    final sender = (await bonsaiAccounts()).single.uuid;
    final senderAddress = await readQuantumSafeAddress(tester);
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

    final recipient = await addBonsaiAccount(tester);
    final recipientAddress = await readQuantumSafeAddress(tester);
    expect(recipientAddress, isNot(senderAddress));
    await switchBonsaiAccount(tester, sender);
    await waitForQuantumSafeBalance(
      tester,
      total: _funding,
      available: _funding,
    );

    await sendFromHome(tester, address: recipientAddress, amount: _paymentText);
    // The node's address index lists only mined coins, so mine the payment first.
    await driver.mine(1);
    final coin = await driver.waitForCoin(recipientAddress);
    expect(coin['satoshis'], _payment.toInt());
    final sendTxid = coin['txid']! as String;
    e2eLog('payment $sendTxid');
    // The sender's change and the recipient's coin both become spendable at this depth.
    await driver.confirm(sendTxid, bonsaiSpendableConfirmations);

    await openBonsaiHome(tester);
    // The sender keeps the funding minus the payment and fee as Quantum-Safe change.
    await pumpUntil(
      tester,
      () {
        final balance = quantumSafeBalance(tester);
        if (balance == null) return false;
        final fee = _funding - _payment - balance.total;
        return fee > BigInt.zero && fee <= _maxFee;
      },
      description: 'sender Quantum-Safe change',
      timeout: const Duration(minutes: 5),
    );
    final change = quantumSafeBalance(tester)!.total;
    e2eLog('sender change $change, fee ${_funding - _payment - change}');
    await waitForQuantumSafeBalance(tester, total: change, available: change);

    await switchBonsaiAccount(tester, recipient);
    await waitForQuantumSafeBalance(
      tester,
      total: _payment,
      available: _payment,
    );
    await finishBonsaiScenario(tester);
  });
}
