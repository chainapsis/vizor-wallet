// Bonsai interrupted, part 2: the app starts again after part 1
// (bonsai_interrupted_send_test.dart) stopped it with a signed payment it never
// broadcast. The wallet broadcasts that payment once (W-RESTART-01). Then a
// payment to the wallet's Quantum-Safe address makes it issue the next one, and
// the app stops right after saving that address, before showing it, for part 3
// (bonsai_interrupted_receive_test.dart).
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/app.dart';

import 'support/bonsai_flow.dart';
import 'support/desktop_regtest_flow.dart';
import 'support/e2e_demo.dart';

final _payment = BigInt.from(10_000_000);
const _paymentText = '0.1';
final _funding = BigInt.from(20_000_000);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initializeZcashWalletRuntime();
  });

  testWidgets('a restarted wallet broadcasts the payment it signed', (
    tester,
  ) async {
    final driver = BonsaiDriver.fromEnvironment();
    final saved =
        (await driver.stashGet('interrupted'))! as Map<String, Object?>;
    final recipient = saved['recipient']! as String;
    final stop = await takeAppStop();

    final change = await checkProperty(driver, 'W-RESTART-01', (
      evidence,
    ) async {
      expect(stop.point, 'pq-payment-signed');
      final txid = stop.detail;
      evidence['txid'] = txid;
      final before = await driver.tx(txid);
      expect(
        before['known'],
        isFalse,
        reason: 'the node has not seen the payment before the restart',
      );
      // No cleanup: this is the same install, started again.
      await tester.pumpWidget(
        withE2eDemoOverlay(await buildBootstrappedZcashWalletApp()),
      );
      await e2eDemoStep(
        tester,
        'part 2: start the app again and unlock the same wallet',
      );
      await unlockDesktopRegtestWallet(tester);
      expect((await bonsaiAccounts()).single.uuid, saved['account']);

      await e2eDemoStep(
        tester,
        'the wallet broadcasts the saved payment on its own',
      );
      final coin = await driver.waitForCoinOf(recipient, _payment);
      expect(coin['txid'], txid, reason: 'the payment signed before the stop');
      final tx = await driver.confirm(txid, bonsaiSpendableConfirmations);
      evidence['height'] = tx['height'];
      e2eDemoProof(
        'The payment signed before the stop',
        txid,
        height: tx['height'],
      );
      final utxos =
          ((await driver.address(recipient))['utxos']! as List<Object?>)
              .cast<Map<String, Object?>>();
      expect(
        utxos.where((u) => u['satoshis'] == _payment.toInt()),
        hasLength(1),
        reason: 'the payment arrived once',
      );

      await e2eDemoStep(
        tester,
        'Activity lists it once, and the change is spendable',
      );
      evidence['activity'] = await waitForActivityRow(
        tester,
        txid: txid,
        role: 'sent',
        shows: [_paymentText],
      );
      await openBonsaiHome(tester);
      await pumpUntil(
        tester,
        () {
          final balance = quantumSafeBalance(tester);
          return balance != null &&
              balance.total > BigInt.zero &&
              balance.total == balance.spendable;
        },
        description: 'the change to be spendable',
        timeout: const Duration(minutes: 5),
      );
      return quantumSafeBalance(tester)!.total;
    });

    await e2eDemoStep(
      tester,
      'pay 0.2 TAZ to the Quantum-Safe address. The wallet issues the next '
      'address, and the app quits right after saving it, before showing it',
    );
    final address = await readQuantumSafeAddress(tester);
    await driver.stashPut('interruptedReceive', {
      'paid': address,
      'balance': (change + _funding).toString(),
    });
    await armAppStop(driver, 'pq-receiver-issued');
    final funding = await driver.fund(address, _funding);
    await driver.confirm(funding['txid']! as String, 1);
    await waitForAppStop(tester);
  });
}
