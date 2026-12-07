// Bonsai scenario: a Quantum-Safe send keeps going when a block lands while
// Send checks the recipient, between Review and Confirm, and while the status
// screen waits. Run with scripts/e2e/flutter-macos-bonsai-block-mid-send.sh.
// Checks catalog property W-SEND-05.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/app.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';

import 'support/bonsai_flow.dart';
import 'support/desktop_regtest_flow.dart';
import 'support/e2e_demo.dart';

final _funding = BigInt.from(50_000_000);
final _payment = BigInt.from(10_000_000);
const _paymentText = '0.1';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initializeZcashWalletRuntime();
  });

  testWidgets('a Quantum-Safe send survives blocks landing mid-send', (
    tester,
  ) async {
    final driver = BonsaiDriver.fromEnvironment();
    e2eLog('profile ${(await driver.profile())['name']}');
    await cleanupBonsaiWallet();
    await tester.pumpWidget(
      withE2eDemoOverlay(await buildBootstrappedZcashWalletApp()),
    );

    await e2eDemoStep(tester, 'create a wallet with two accounts');
    await createBonsaiWallet(tester);
    final sender = (await bonsaiAccounts()).single.uuid;
    await addBonsaiAccount(tester);
    final recipient = await readQuantumSafeAddress(tester);
    await switchBonsaiAccount(tester, sender);
    await e2eDemoStep(tester, 'fund the first account with 0.5 TAZ');
    final address = await readQuantumSafeAddress(tester);
    final funding = await driver.fund(address, _funding);
    final funded = await driver.confirm(
      funding['txid']! as String,
      bonsaiSpendableConfirmations,
    );
    e2eDemoProof(
      'Funding of 0.5 TAZ to the Quantum-Safe address',
      funding['txid']! as String,
      height: funded['height'],
    );
    await waitForQuantumSafeBalance(
      tester,
      total: _funding,
      available: _funding,
    );

    await checkProperty(driver, 'W-SEND-05', (evidence) async {
      await e2eDemoStep(
        tester,
        "enter the second account's address, then mine a block",
      );
      await tapAppWidget(tester, const ValueKey('home_desktop_send_button'));
      await enterAppText(
        tester,
        const ValueKey('send_address_field'),
        recipient,
      );
      evidence['recipientBlock'] = await _mineAndWait(tester, driver);
      await enterAppText(
        tester,
        const ValueKey('send_amount_field'),
        _paymentText,
      );
      await tapAppButton(tester, const ValueKey('send_review_button'));
      await pumpUntil(
        tester,
        () => tester.any(find.byKey(const ValueKey('send_confirm_button'))),
        description: 'send review',
        timeout: const Duration(minutes: 2),
      );
      expect(tester.any(find.text('Quantum-Safe')), isTrue);

      await e2eDemoStep(tester, 'mine a block before confirming');
      evidence['reviewBlock'] = await _mineAndWait(tester, driver);
      await tapAppButton(tester, const ValueKey('send_confirm_button'));

      await e2eDemoStep(tester, 'mine a block while the status screen waits');
      // Not awaited yet: the block lands while the wallet signs and broadcasts.
      final statusBlock = driver.mine(1);
      await pumpUntil(
        tester,
        () {
          if (tester.any(find.byKey(const ValueKey('send_status_failed')))) {
            fail('Send failed after blocks landed mid-send');
          }
          return tester.any(
            find.byKey(const ValueKey('send_status_completed')),
          );
        },
        description: 'send to complete',
        timeout: const Duration(minutes: 5),
      );
      evidence['statusBlock'] = await statusBlock;
      await e2eDemoDetail(tester, 'The status screen shows the payment sent');

      await driver.mine(1);
      final coin = await driver.waitForCoinOf(recipient, _payment);
      final tx = await driver.tx(coin['txid']! as String);
      evidence.addAll({'txid': coin['txid'], 'tx': tx});
      expect(tx['pqInputs'], greaterThan(0), reason: 'spends PQ coins');
      e2eDemoProof(
        'Payment of 0.1 TAZ sent while blocks landed',
        coin['txid']! as String,
        height: tx['height'],
      );
    });
    await e2eDemoStep(tester, 'all checks passed');
    await finishBonsaiScenario(tester);
  });
}

/// Mines one block and waits until the wallet's sync state has seen it, so
/// the next step runs against a tip newer than the one Send started on.
/// Returns the block's height.
Future<int> _mineAndWait(WidgetTester tester, BonsaiDriver driver) async {
  final height = await driver.mine(1);
  final container = ProviderScope.containerOf(
    tester.element(find.byType(Scaffold).first),
  );
  await pumpUntil(
    tester,
    () => (container.read(syncProvider).value?.chainTipHeight ?? 0) >= height,
    description: 'wallet to see block $height',
    timeout: const Duration(minutes: 2),
  );
  await e2eDemoDetail(tester, 'Block $height landed');
  return height;
}
