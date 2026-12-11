// Bonsai scenario: leaving Review without confirming releases everything it
// held. After each way out, the same Send, Move in or Move out opens Review
// again and completes with the same coins. Desktop leaves by Cancel and Back,
// the sidebar and an account switch. A phone has no sidebar, so it leaves by
// Back, Cancel and tapping outside Move out's dialog. Run with
// scripts/e2e/flutter-macos-bonsai-review-exits.sh. Checks catalog properties
// W-EXIT-01, W-EXIT-02 and W-EXIT-03.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/app.dart';
import 'package:zcash_wallet/src/core/widgets/mobile/mobile_list_row.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/quantum_safe_storage_screens.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/quantum_vault_screens.dart';

import 'support/bonsai_flow.dart';
import 'support/bonsai_vault_flow.dart';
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

  testWidgets('leaving Review any way lets the next attempt complete', (
    tester,
  ) async {
    final driver = BonsaiDriver.fromEnvironment();
    e2eLog('profile ${(await driver.profile())['name']}');
    await cleanupBonsaiWallet();
    await tester.pumpWidget(
      withE2eDemoOverlay(await buildBootstrappedZcashWalletApp()),
    );

    await e2eDemoStep(tester, 'create a wallet');
    await createBonsaiWallet(tester);
    final account = (await bonsaiAccounts()).single.uuid;
    final pq = await readQuantumSafeAddress(tester);
    // One coin, so a reservation left behind leaves nothing to pay with.
    await e2eDemoStep(tester, 'fund it with a single 0.3 TAZ coin');
    final funding = await driver.fund(pq, _funding);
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
    await e2eDemoStep(tester, 'add a second account, then switch back');
    final other = await addBonsaiAccount(tester);
    final recipient = await readQuantumSafeAddress(tester);
    await switchBonsaiAccount(tester, account);

    final change = await checkProperty(driver, 'W-EXIT-01', (evidence) async {
      if (bonsaiOnPhone) {
        await e2eDemoStep(tester, 'open Review for 0.1 TAZ, then go Back');
        await openSendReview(tester, address: recipient, amount: _paymentText);
        await tapPhoneBack(
          tester,
          arrived: () =>
              !sendReviewShown(tester) &&
              tester.any(
                find.byKey(const ValueKey('mobile_send_review_button')),
              ),
          where: 'Send amount step',
        );
        await e2eDemoStep(tester, 'open Review again, then back out to Home');
        await reviewSend(tester, _paymentText);
        await openBonsaiHome(tester);
      } else {
        await e2eDemoStep(
          tester,
          'open Review for 0.1 TAZ, then leave by Home',
        );
        await openSendReview(tester, address: recipient, amount: _paymentText);
        await openBonsaiHome(tester);
        await e2eDemoStep(
          tester,
          'open Review again, then switch accounts and back',
        );
        await openSendReview(tester, address: recipient, amount: _paymentText);
        await switchBonsaiAccount(tester, other);
        await switchBonsaiAccount(tester, account);
      }
      await e2eDemoStep(tester, 'send 0.1 TAZ with the same coin');
      await sendFromHome(tester, address: recipient, amount: _paymentText);
      await openBonsaiHome(tester);
      final coin = await driver.waitForCoinOf(recipient, _payment);
      final tx = await driver.confirm(
        coin['txid']! as String,
        bonsaiSpendableConfirmations,
      );
      evidence.addAll({'txid': coin['txid'], 'height': tx['height']});
      e2eDemoProof(
        'Payment of 0.1 TAZ after leaving Review twice',
        coin['txid']! as String,
        height: tx['height'],
      );
      // Change returns to the input key, so this is what the vault keeps.
      final index = await driver.address(pq);
      return BigInt.from((index['balance']! as Map)['balance']! as int);
    });

    await checkProperty(driver, 'W-EXIT-02', (evidence) async {
      await e2eDemoStep(tester, 'fund the transparent address with 0.3 TAZ');
      final legacy = await readLegacyAddress(account);
      final legacyFunding = await driver.fund(legacy, _funding);
      final legacyFunded = await driver.confirm(
        legacyFunding['txid']! as String,
        bonsaiSpendableConfirmations,
      );
      e2eDemoProof(
        'Funding 0.3 TAZ of transparent funds',
        legacyFunding['txid']! as String,
        height: legacyFunded['height'],
      );
      await waitForLegacyBalance(tester, _funding);
      BigInt? firstAmount;
      if (bonsaiOnPhone) {
        bool shows(Type screen) => tester.any(find.byType(screen));
        await e2eDemoStep(
          tester,
          'open Move in Review, then go Back to the vault',
        );
        await openQuantumVault(tester);
        await openPhoneMoveReview(tester, 'transparent');
        await tapPhoneBack(
          tester,
          arrived: () =>
              !sendReviewShown(tester) && shows(QuantumSafeBeforeMoveScreen),
          where: 'Before you move',
        );
        await tapPhoneBack(
          tester,
          arrived: () =>
              !shows(QuantumSafeBeforeMoveScreen) &&
              shows(QuantumSafeMoveInScreen),
          where: 'Move in page',
        );
        await tapPhoneBack(
          tester,
          arrived: () =>
              !shows(QuantumSafeMoveInScreen) &&
              shows(QuantumSafeStorageScreen),
          where: 'vault page',
        );
        await e2eDemoStep(tester, 'open Review again, then Cancel');
        await openPhoneMoveReview(tester, 'transparent');
        await tapPhoneButton(tester, const ValueKey('mobile_send_cancel'));
        await pumpUntil(
          tester,
          () => !sendReviewShown(tester) && shows(QuantumSafeStorageScreen),
          description: 'vault page after cancelling Review',
          timeout: const Duration(minutes: 1),
        );
      } else {
        await e2eDemoStep(tester, 'open Move in Review, then Cancel and Back');
        await openQuantumVault(tester);
        firstAmount = (await openMoveInReview(
          tester,
          source: QuantumVaultSource.transparent,
        )).amount;
        await backOutOfMoveIn(tester);
        // The sidebar ignores a tap on the section already open, so go via
        // Home.
        await openBonsaiHome(tester);
        await e2eDemoStep(tester, 'open Review again, then leave by Home');
        await openQuantumVault(tester);
        await openMoveInReview(tester, source: QuantumVaultSource.transparent);
        await openBonsaiHome(tester);
        await e2eDemoStep(
          tester,
          'open Review again, then switch accounts and back',
        );
        await openQuantumVault(tester);
        await openMoveInReview(tester, source: QuantumVaultSource.transparent);
        await switchBonsaiAccount(tester, other);
        await switchBonsaiAccount(tester, account);
        await openQuantumVault(tester);
      }
      await e2eDemoStep(tester, 'move all transparent funds in');
      final move = await moveIntoVault(
        tester,
        source: QuantumVaultSource.transparent,
      );
      // Max still takes every coin, so no exit kept any of them reserved. The
      // empty Transparent balance below checks the same on a phone.
      if (firstAmount != null) {
        expect(move.amount, firstAmount, reason: 'Max after the exits');
      }
      await openBonsaiHome(tester);
      final coin = await driver.waitForCoinOf(move.address, move.amount);
      final tx = await driver.confirm(
        coin['txid']! as String,
        bonsaiSpendableConfirmations,
      );
      evidence.addAll({'txid': coin['txid'], 'height': tx['height']});
      e2eDemoProof(
        'Move in after leaving Review',
        coin['txid']! as String,
        height: tx['height'],
      );
      await e2eDemoStep(tester, 'Home shows the move in the vault');
      await waitForLegacyBalance(tester, BigInt.zero);
      await waitForQuantumSafeBalance(
        tester,
        total: change + move.amount,
        available: change + move.amount,
      );
    });

    await checkProperty(driver, 'W-EXIT-03', (evidence) async {
      await e2eDemoStep(tester, 'open Move out, then Cancel');
      await openQuantumVault(tester);
      if (bonsaiOnPhone) {
        const confirm = ValueKey('send_confirm_button');
        final row = find.descendant(
          of: find.byKey(const ValueKey('quantum_safe_storage_move_out_row')),
          matching: find.byType(MobileListRow),
        );
        // The row stays disabled until the dialog's proposal is released.
        Future<void> waitForClosedDialog(String how) => pumpUntil(
          tester,
          () =>
              !tester.any(find.byKey(confirm)) &&
              tester.widget<MobileListRow>(row).enabled,
          description: 'Move out row after $how',
          timeout: const Duration(minutes: 1),
        );
        await openPhoneMoveReview(tester, null);
        final cancel = find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Cancel'),
        );
        // The dialog is taller than a phone screen, so Cancel starts below it.
        await tester.ensureVisible(cancel);
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(cancel);
        await waitForClosedDialog('Cancel');
        await e2eDemoStep(tester, 'open Move out again, then tap outside it');
        await openPhoneMoveReview(tester, null);
        await tester.tapAt(const Offset(8, 200));
        await waitForClosedDialog('tapping outside');
      } else {
        await openMoveOut(tester);
        await cancelMoveOut(tester);
        await e2eDemoStep(tester, 'open Move out again, then leave by Home');
        await openMoveOut(tester);
        await openBonsaiHome(tester);
        await openQuantumVault(tester);
      }
      await e2eDemoStep(tester, 'move everything out to Shielded');
      final txid = await moveOutOfVault(tester, accountUuid: account);
      await openBonsaiHome(tester);
      final tx = await driver.confirm(txid, bonsaiSpendableConfirmations);
      evidence.addAll({'txid': txid, 'height': tx['height']});
      e2eDemoProof(
        'Move out after leaving it twice',
        txid,
        height: tx['height'],
      );
      await e2eDemoStep(tester, 'Home shows the vault empty');
      await waitForQuantumSafeBalance(tester, total: BigInt.zero);
    });
    await e2eDemoStep(tester, 'all checks passed');
    await finishBonsaiScenario(tester);
  });
}
