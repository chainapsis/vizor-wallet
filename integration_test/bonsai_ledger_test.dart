// Bonsai scenario: a Ledger account (the Zcash app's Regtest build in Speculos)
// sets up Quantum-Safe keys on the device, receives a Quantum-Safe payment, and
// pays a software account with a payment the device reviews and signs. Run with
// scripts/e2e/flutter-macos-bonsai-ledger.sh. Records catalog properties
// W-RECV-01, W-RECV-02, W-SEND-01, H-PQ-01, W-CHANGE-01 and H-E2E-01 for the
// Ledger signer.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/app.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/rust/api/ledger.dart' as rust_ledger;

import 'support/bonsai_flow.dart';
import 'support/desktop_regtest_flow.dart';
import 'support/speculos_review.dart';

const _speculosUrl = String.fromEnvironment('LEDGER_SPECULOS_URL');
const _firmware = String.fromEnvironment('LEDGER_FIRMWARE');
final _funding = BigInt.from(50_000_000);
final _payment = BigInt.from(20_000_000);
const _paymentText = '0.2';
// ZIP 317 fees for this payment are far below this bound.
final _maxFee = BigInt.from(100_000);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initializeZcashWalletRuntime();
  });

  testWidgets('sets up keys on a Ledger and pays with its signature', (
    tester,
  ) async {
    expect(
      _speculosUrl,
      isNotEmpty,
      reason: 'Run scripts/e2e/flutter-macos-bonsai-ledger.sh',
    );
    final driver = BonsaiDriver.fromEnvironment(
      device: {'signer': 'ledger', 'firmware': _firmware, 'role': 'nu8'},
    );
    e2eLog('profile ${(await driver.profile())['name']}');
    await cleanupBonsaiWallet();
    await tester.pumpWidget(await buildBootstrappedZcashWalletApp());

    // A software account receives the Ledger's payment.
    await createBonsaiWallet(tester);
    final software = (await bonsaiAccounts()).single.uuid;
    final softwareAddress = await readQuantumSafeAddress(tester);
    await _importLedger(tester, driver);

    final ledgerAddress = await checkProperty(driver, 'W-RECV-01', (
      evidence,
    ) async {
      // Discovery sets up the account's first keys on the device, unprompted.
      final address = await readQuantumSafeAddress(tester);
      await waitForQuantumSafeBalance(
        tester,
        total: BigInt.zero,
        available: BigInt.zero,
      );
      evidence['address'] = address;
      return address;
    });

    final fundingTxid = await checkProperty(driver, 'W-RECV-02', (
      evidence,
    ) async {
      final funding = await driver.fund(ledgerAddress, _funding);
      final txid = funding['txid']! as String;
      await driver.confirm(txid, bonsaiSpendableConfirmations);
      await waitForQuantumSafeBalance(
        tester,
        total: _funding,
        available: _funding,
      );
      final indexed = await driver.address(ledgerAddress);
      expect((indexed['balance']! as Map)['balance'], _funding.toInt());
      final tx = await driver.tx(txid);
      evidence.addAll({'txid': txid, 'height': tx['height']});
      return txid;
    });

    final sendTxid = await checkProperty(driver, 'W-SEND-01', (evidence) async {
      final labelled = await openSendReview(
        tester,
        address: softwareAddress,
        amount: _paymentText,
      );
      expect(labelled, isTrue, reason: 'Review label');
      await _signOnLedger(tester);
      // The node's address index lists only mined coins, so mine the payment first.
      await driver.mine(1);
      final coin = await driver.waitForCoinOf(softwareAddress, _payment);
      final txid = coin['txid']! as String;
      await driver.confirm(txid, bonsaiSpendableConfirmations);
      final tx = await driver.tx(txid);
      evidence.addAll({'txid': txid, 'height': tx['height'], 'tx': tx});
      expect(tx['pqInputs'], greaterThan(0), reason: 'spends PQ coins');
      expect(tx['legacyInputs'], 0, reason: 'spends no legacy coins');
      return txid;
    });

    await checkProperty(driver, 'H-PQ-01', (evidence) async {
      final tx = await driver.tx(sendTxid);
      expect(tx['version'], 7);
      expect(tx['confirmations'], greaterThan(0));
      evidence.addAll({'txid': sendTxid, 'height': tx['height']});
    });

    await checkProperty(driver, 'W-CHANGE-01', (evidence) async {
      await openBonsaiHome(tester);
      await pumpUntil(
        tester,
        () {
          final balance = quantumSafeBalance(tester);
          if (balance == null) return false;
          final fee = _funding - _payment - balance.total;
          return fee > BigInt.zero && fee <= _maxFee;
        },
        description: 'Ledger Quantum-Safe change',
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

    await checkProperty(driver, 'H-E2E-01', (evidence) async {
      await switchBonsaiAccount(tester, software);
      await waitForQuantumSafeBalance(
        tester,
        total: _payment,
        available: _payment,
      );
      evidence['txids'] = [fundingTxid, sendTxid];
    });
    await finishBonsaiScenario(tester);
  });
}

/// Pairs the Speculos Ledger's first account through its UFVK, approving the
/// export on the device, imports it with its birthday at the indexer's tip,
/// which makes it active.
Future<void> _importLedger(WidgetTester tester, BonsaiDriver driver) async {
  final app = await rust_ledger.ledgerDeviceApp();
  expect(app.appName, 'Zcash Test', reason: 'the Regtest build of the app');
  final approval = approveNextSpeculosReview(_speculosUrl);
  final export = await rust_ledger.ledgerExportAccount(
    accountIndex: 0,
    network: 'regtest',
    appVersion: app.appVersion,
  );
  expect(await approval, isTrue, reason: 'UFVK export approved');
  final before = {for (final a in await bonsaiAccounts()) a.uuid};
  final birthday = (await driver.status())['lightwalletdHeight']! as int;
  final card = find.byKey(const ValueKey('home_quantum_safe_card'));
  final container = ProviderScope.containerOf(tester.element(card));
  await container
      .read(accountProvider.notifier)
      .importLedgerAccount(
        name: 'Ledger',
        ufvk: export.ufvk,
        seedFingerprint: export.seedFingerprint,
        zip32Index: export.accountIndex,
        birthdayHeight: birthday,
      );
  final uuid = (await bonsaiAccounts())
      .map((a) => a.uuid)
      .singleWhere((uuid) => !before.contains(uuid));
  // A Ledger import makes the new account active.
  await pumpUntil(
    tester,
    () =>
        container.read(accountProvider).value?.activeAccountUuid == uuid &&
        tester.any(card),
    description: 'the Ledger account to be active',
  );
  e2eLog('imported Ledger ${app.appVersion} account $uuid at $birthday');
}

/// Confirms the open Review and approves the payment on the Speculos Ledger,
/// then waits for the send to complete.
Future<void> _signOnLedger(WidgetTester tester) async {
  await tapAppButton(tester, const ValueKey('send_confirm_button'));
  final approval = approveNextSpeculosReview(_speculosUrl);
  const completed = ValueKey('send_status_completed');
  const failed = ValueKey('send_status_failed');
  await pumpUntil(
    tester,
    () => tester.any(find.byKey(completed)) || tester.any(find.byKey(failed)),
    description: 'the Ledger send to finish',
    timeout: const Duration(minutes: 5),
  );
  expect(await approval, isTrue, reason: 'payment approved on the Ledger');
  expect(find.byKey(completed), findsOneWidget, reason: 'Ledger send status');
  e2eLog('Ledger send completed');
}
