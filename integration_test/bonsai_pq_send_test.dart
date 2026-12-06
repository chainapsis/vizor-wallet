// Bonsai scenario: a wallet holding only Quantum-Safe funds pays another
// wallet's Quantum-Safe address, and both sides see the result. Run with
// scripts/e2e/flutter-macos-bonsai-pq-send.sh. Checks catalog properties
// W-ACCT-01, W-SEND-01, W-CHANGE-01, W-RECV-03 and W-HISTORY-01.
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

    final (recipient, recipientAddress) = await checkProperty(
      driver,
      'W-ACCT-01',
      (evidence) async {
        final recipient = await addBonsaiAccount(tester);
        final recipientAddress = await readQuantumSafeAddress(tester);
        expect(recipientAddress, isNot(senderAddress));
        evidence['addresses'] = [senderAddress, recipientAddress];
        return (recipient, recipientAddress);
      },
    );
    await switchBonsaiAccount(tester, sender);
    await waitForQuantumSafeBalance(
      tester,
      total: _funding,
      available: _funding,
    );

    final sendTxid = await checkProperty(driver, 'W-SEND-01', (evidence) async {
      await sendFromHome(
        tester,
        address: recipientAddress,
        amount: _paymentText,
      );
      // The node's address index lists only mined coins, so mine the payment first.
      await driver.mine(1);
      final coin = await driver.waitForCoinOf(recipientAddress, _payment);
      final txid = coin['txid']! as String;
      // The sender's change and the recipient's coin both become spendable at this depth.
      await driver.confirm(txid, bonsaiSpendableConfirmations);
      final tx = await driver.tx(txid);
      evidence.addAll({'txid': txid, 'height': tx['height'], 'tx': tx});
      expect(tx['pqInputs'], greaterThan(0), reason: 'spends PQ coins');
      expect(tx['legacyInputs'], 0, reason: 'spends no legacy coins');
      return txid;
    });

    await checkProperty(driver, 'W-CHANGE-01', (evidence) async {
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
      await waitForQuantumSafeBalance(tester, total: change, available: change);
      final tx = await driver.tx(sendTxid);
      // One PQ output pays the recipient and one returns the change.
      expect(tx['pqOutputs'], 2);
      expect(tx['legacyOutputs'], 0);
      evidence.addAll({
        'txid': sendTxid,
        'change': change.toInt(),
        'fee': (_funding - _payment - change).toInt(),
      });
    });

    await checkProperty(driver, 'W-RECV-03', (evidence) async {
      await switchBonsaiAccount(tester, recipient);
      await waitForQuantumSafeBalance(
        tester,
        total: _payment,
        available: _payment,
      );
      evidence.addAll({'txid': sendTxid, 'zatoshi': _payment.toInt()});
    });
    await checkProperty(driver, 'W-HISTORY-01', (evidence) async {
      final fundingTxid = funding['txid']! as String;
      // The recipient is active after W-RECV-03.
      evidence['recipientReceived'] = await waitForActivityRow(
        tester,
        txid: sendTxid,
        role: 'received',
        shows: [_paymentText, 'Quantum-Safe'],
      );
      await openBonsaiHome(tester);
      await switchBonsaiAccount(tester, sender);
      evidence['senderSent'] = await waitForActivityRow(
        tester,
        txid: sendTxid,
        role: 'sent',
        shows: [_paymentText, 'Quantum-Safe'],
      );
      evidence['senderReceived'] = await waitForActivityRow(
        tester,
        txid: fundingTxid,
        role: 'received',
        shows: ['0.5', 'Quantum-Safe'],
      );
      evidence['txids'] = [fundingTxid, sendTxid];
    });
    await finishBonsaiScenario(tester);
  });
}
