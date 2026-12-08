// Bonsai scenario: Send pays across Shielded and Quantum-Safe. One account pays
// another's Quantum-Safe address from its Shielded funds, and the other pays
// back to a Shielded address from its Quantum-Safe funds. Activity lists each
// payment on both accounts. Run with
// scripts/e2e/flutter-macos-bonsai-cross-pool-send.sh. Checks catalog
// properties W-SEND-06 and W-SEND-07.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/app.dart';
import 'package:zcash_wallet/src/features/receive/widgets/receive_address_widgets.dart';

import 'support/bonsai_flow.dart';
import 'support/bonsai_vault_flow.dart';
import 'support/desktop_regtest_flow.dart';
import 'support/e2e_demo.dart';
import 'support/mobile_regtest_flow.dart' as mobile;

final _funding = BigInt.from(50_000_000);
final _toQuantumSafe = BigInt.from(10_000_000);
const _toQuantumSafeText = '0.1';
final _toShielded = BigInt.from(5_000_000);
const _toShieldedText = '0.05';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initializeZcashWalletRuntime();
  });

  testWidgets('pays across Shielded and Quantum-Safe', (tester) async {
    final driver = BonsaiDriver.fromEnvironment();
    e2eLog('profile ${(await driver.profile())['name']}');
    await cleanupBonsaiWallet();
    await tester.pumpWidget(
      withE2eDemoOverlay(await buildBootstrappedZcashWalletApp()),
    );

    await e2eDemoStep(tester, 'create a wallet with two accounts');
    await createBonsaiWallet(tester);
    final first = (await bonsaiAccounts()).single.uuid;
    final firstShielded = await _readShieldedAddress(tester);
    final second = await addBonsaiAccount(tester);
    final secondQuantumSafe = await readQuantumSafeAddress(tester);
    await switchBonsaiAccount(tester, first);

    await e2eDemoStep(
      tester,
      'give the first account Shielded funds: fund its vault with 0.5 TAZ, '
      'then move it out',
    );
    final pq = await readQuantumSafeAddress(tester);
    final funding = await driver.fund(pq, _funding);
    final funded = await driver.confirm(
      funding['txid']! as String,
      bonsaiSpendableConfirmations,
    );
    e2eDemoProof(
      'Funding the vault with 0.5 TAZ',
      funding['txid']! as String,
      height: funded['height'],
    );
    await waitForQuantumSafeBalance(
      tester,
      total: _funding,
      available: _funding,
    );
    await openQuantumVault(tester);
    final out = await moveOutOfVault(tester, accountUuid: first);
    await openBonsaiHome(tester);
    final outTx = await driver.confirm(out, bonsaiSpendableConfirmations);
    e2eDemoProof('Move out to Shielded', out, height: outTx['height']);
    await waitForShieldedBalance(
      tester,
      (spendable) => spendable > _toQuantumSafe,
      description: 'spendable Shielded funds',
    );
    final shieldedBefore = vaultSyncState(tester)!.displayIronwoodBalance;

    final shieldedAfterPaying = await checkProperty(driver, 'W-SEND-06', (
      evidence,
    ) async {
      await e2eDemoStep(
        tester,
        "pay 0.1 TAZ from Shielded to the second account's Quantum-Safe address",
      );
      await sendFromHome(
        tester,
        address: secondQuantumSafe,
        amount: _toQuantumSafeText,
        from: 'ironwood',
        quantumSafeLabel: false,
      );
      await e2eDemoStep(tester, 'back on Home, wait for 6 confirmations');
      await openBonsaiHome(tester);
      final coin = await driver.waitForCoinOf(
        secondQuantumSafe,
        _toQuantumSafe,
      );
      final txid = coin['txid']! as String;
      final tx = await driver.confirm(txid, bonsaiSpendableConfirmations);
      evidence.addAll({'txid': txid, 'height': tx['height']});
      e2eDemoProof(
        'Shielded to Quantum-Safe payment',
        txid,
        height: tx['height'],
      );
      final shape = await driver.tx(txid);
      evidence['shape'] = shape;
      expect(shape['legacyInputs'], 0, reason: 'spends no legacy coins');
      expect(shape['pqInputs'], 0, reason: 'spends no PQ coins');
      expect(shape['pqOutputs'], 1, reason: 'one coin to the recipient');
      expect(shape['legacyOutputs'], 0, reason: 'no legacy outputs');

      await e2eDemoStep(tester, 'Activity lists it on both accounts');
      evidence['senderSent'] = await waitForActivityRow(
        tester,
        txid: txid,
        role: 'sent',
        shows: [_toQuantumSafeText, 'Quantum-Safe'],
      );
      await openBonsaiHome(tester);
      await waitForShieldedBalance(
        tester,
        (spendable) => spendable < shieldedBefore - _toQuantumSafe,
        description: 'Shielded change after paying 0.1 TAZ',
      );
      final shieldedAfter = vaultSyncState(tester)!.displayIronwoodBalance;
      await switchBonsaiAccount(tester, second);
      await waitForQuantumSafeBalance(
        tester,
        total: _toQuantumSafe,
        available: _toQuantumSafe,
      );
      evidence['recipientReceived'] = await waitForActivityRow(
        tester,
        txid: txid,
        role: 'received',
        shows: [_toQuantumSafeText, 'Quantum-Safe'],
      );
      await openBonsaiHome(tester);
      return shieldedAfter;
    });

    await checkProperty(driver, 'W-SEND-07', (evidence) async {
      await e2eDemoStep(
        tester,
        "pay 0.05 TAZ from Quantum-Safe to the first account's Shielded address",
      );
      final before = await historyTxids(second);
      await sendFromHome(
        tester,
        address: firstShielded,
        amount: _toShieldedText,
        from: 'quantum_safe',
        quantumSafeLabel: false,
      );
      await e2eDemoStep(tester, 'back on Home, wait for 6 confirmations');
      await openBonsaiHome(tester);
      final txid = await waitForNewTxid(
        tester,
        second,
        before,
        'payment to Shielded',
      );
      final tx = await driver.confirm(txid, bonsaiSpendableConfirmations);
      evidence.addAll({'txid': txid, 'height': tx['height']});
      e2eDemoProof(
        'Quantum-Safe to Shielded payment',
        txid,
        height: tx['height'],
      );
      final shape = await driver.tx(txid);
      evidence['shape'] = shape;
      expect(shape['legacyInputs'], 0, reason: 'spends no legacy coins');
      expect(shape['pqInputs'], greaterThan(0), reason: 'spends PQ coins');
      expect(shape['legacyOutputs'], 0, reason: 'no legacy outputs');

      await e2eDemoStep(tester, 'Activity lists it on both accounts');
      evidence['senderSent'] = await waitForActivityRow(
        tester,
        txid: txid,
        role: 'sent',
        shows: [_toShieldedText, 'Shielded'],
      );
      await openBonsaiHome(tester);
      await switchBonsaiAccount(tester, first);
      await e2eDemoStep(
        tester,
        "the first account's Shielded balance grows by 0.05 TAZ",
      );
      await waitForShieldedBalance(
        tester,
        (spendable) => spendable == shieldedAfterPaying + _toShielded,
        description: 'Shielded balance plus 0.05 TAZ',
      );
      evidence['recipientReceived'] = await waitForActivityRow(
        tester,
        txid: txid,
        role: 'received',
        shows: [_toShieldedText, 'Shielded'],
      );
      await openBonsaiHome(tester);
    });
    await e2eDemoStep(tester, 'all checks passed');
    await finishBonsaiScenario(tester);
  });
}

/// Opens Receive on its Shielded tab and returns the active account's
/// Shielded address.
Future<String> _readShieldedAddress(WidgetTester tester) async {
  if (bonsaiOnPhone) {
    await mobile.openReceiveScreen(tester);
  } else {
    const receive = ValueKey('home_desktop_receive_button');
    await tapAppWidget(
      tester,
      tester.any(find.byKey(receive))
          ? receive
          : const ValueKey('home_desktop_receive_first_button'),
    );
  }
  await tapAppWidget(
    tester,
    const ValueKey('receive_address_type_tab_shielded'),
  );
  final qr = find.descendant(
    of: find.byKey(
      const ValueKey(
        bonsaiOnPhone ? 'mobile_receive_qr_shielded' : 'receive_qr_shielded',
      ),
    ),
    matching: find.byType(ReceiveQrSurface),
  );
  await pumpUntil(
    tester,
    () =>
        tester.any(qr) &&
        tester.widget<ReceiveQrSurface>(qr).address.startsWith('uregtest1'),
    description: 'Shielded address on Receive',
    timeout: const Duration(minutes: 1),
  );
  final address = tester.widget<ReceiveQrSurface>(qr).address;
  await e2eDemoDetail(tester, 'Receive shows its Shielded address');
  bonsaiOnPhone
      ? await mobile.tapBack(tester)
      : await tapAppWidget(tester, const ValueKey('receive_pane_back_button'));
  await openBonsaiHome(tester);
  e2eLog('Shielded address $address');
  return address;
}
