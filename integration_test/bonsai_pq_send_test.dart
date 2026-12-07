// Bonsai scenario: a wallet holding only Quantum-Safe funds pays another
// wallet's Quantum-Safe address, and both sides see the result. Run with
// scripts/e2e/flutter-macos-bonsai-pq-send.sh. Checks catalog properties
// W-ACCT-01, W-SEND-01, W-CHANGE-01, W-RECV-03 and W-HISTORY-01.
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/app.dart';

import 'support/bonsai_flow.dart';
import 'support/desktop_regtest_flow.dart';
import 'support/e2e_demo.dart';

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
    await tester.pumpWidget(
      withE2eDemoOverlay(await buildBootstrappedZcashWalletApp()),
    );

    await e2eDemoStep(tester, 'create a new wallet with a fresh seed');
    await createBonsaiWallet(tester);
    final sender = (await bonsaiAccounts()).single.uuid;
    await e2eDemoStep(tester, 'open Receive to get the Quantum-Safe address');
    final senderAddress = await readQuantumSafeAddress(tester);
    await e2eDemoStep(tester, 'fund that address with 0.5 ZEC on the devnet');
    final funding = await driver.fund(senderAddress, _funding);
    final funded = await driver.confirm(
      funding['txid']! as String,
      bonsaiSpendableConfirmations,
    );
    e2eDemoProof(
      'Funding: 0.5 ZEC to the Quantum-Safe address',
      funding['txid']! as String,
      height: funded['height'],
    );
    await e2eDemoStep(tester, 'Home shows 0.5 ZEC of Quantum-Safe funds');
    await waitForQuantumSafeBalance(
      tester,
      total: _funding,
      available: _funding,
    );

    final (recipient, recipientAddress) = await checkProperty(
      driver,
      'W-ACCT-01',
      (evidence) async {
        await e2eDemoStep(tester, 'add a second account with its own seed');
        final recipient = await addBonsaiAccount(tester);
        await e2eDemoStep(tester, "open Receive on the second account");
        final recipientAddress = await readQuantumSafeAddress(tester);
        expect(recipientAddress, isNot(senderAddress));
        evidence['addresses'] = [senderAddress, recipientAddress];
        return (recipient, recipientAddress);
      },
    );
    await e2eDemoStep(tester, 'switch back to the first account');
    await switchBonsaiAccount(tester, sender);
    await waitForQuantumSafeBalance(
      tester,
      total: _funding,
      available: _funding,
    );

    final sendTxid = await checkProperty(driver, 'W-SEND-01', (evidence) async {
      await e2eDemoStep(
        tester,
        "send 0.2 ZEC to the second account's Quantum-Safe address",
      );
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
      e2eDemoProof(
        'Payment: 0.2 ZEC Quantum-Safe to Quantum-Safe',
        txid,
        height: tx['height'],
      );
      return txid;
    });

    await checkProperty(driver, 'W-CHANGE-01', (evidence) async {
      await e2eDemoStep(tester, 'the rest comes back as Quantum-Safe change');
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
      await e2eDemoStep(tester, 'the second account receives 0.2 ZEC');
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
      await e2eDemoStep(tester, 'Activity shows the payment on both accounts');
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
    await e2eDemoStep(tester, 'done: every check passed');
    await finishBonsaiScenario(tester);
  });
}
