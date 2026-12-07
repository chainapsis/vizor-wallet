// Bonsai scenario: a Keystone account shares its Quantum-Safe keys with Vizor
// over QR, pays a software account's Quantum-Safe address from legacy
// transparent funds, receives a Quantum-Safe payment, and pays the software
// account again from it, each payment signed by the Keystone simulator. Run with
// scripts/e2e/flutter-macos-bonsai-keystone.sh. Records catalog properties
// W-RECV-01, W-SEND-03, W-RECV-02, W-SEND-01, H-PQ-01, W-CHANGE-01 and H-E2E-01
// for the Keystone signer.
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/app.dart';
import 'package:zcash_wallet/src/core/widgets/untranslated_details.dart';
import 'package:zcash_wallet/src/features/keystone/widgets/keystone_pczt_qr_stage.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/api/keystone.dart' as rust_keystone;

import 'support/bonsai_flow.dart';
import 'support/desktop_regtest_flow.dart';
import 'support/keystone_signing_fixture.dart';

const _accountUr = String.fromEnvironment('KEYSTONE_ACCOUNT_UR');
const _firmware = String.fromEnvironment('KEYSTONE_FIRMWARE');
final _legacyFunding = BigInt.from(30_000_000);
final _fromLegacy = BigInt.from(10_000_000);
const _fromLegacyText = '0.1';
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
  setUp(installFixtureCamera);

  testWidgets('shares keys with Keystone and pays with its signature', (
    tester,
  ) async {
    expect(
      _accountUr,
      isNotEmpty,
      reason: 'Run scripts/e2e/flutter-macos-bonsai-keystone.sh',
    );
    final driver = BonsaiDriver.fromEnvironment(
      device: {'signer': 'keystone', 'firmware': _firmware, 'role': 'nu8'},
    );
    e2eLog('profile ${(await driver.profile())['name']}');
    await cleanupBonsaiWallet();
    await tester.pumpWidget(await buildBootstrappedZcashWalletApp());
    await placeBesideKeystone(tester);

    // A software account receives the Keystone's payment.
    await createBonsaiWallet(tester);
    final software = (await bonsaiAccounts()).single.uuid;
    final softwareAddress = await readQuantumSafeAddress(tester);
    final keystone = await _importKeystone(tester, driver);
    var keyRequests = 0;

    final keystoneAddress = await checkProperty(driver, 'W-RECV-01', (
      evidence,
    ) async {
      final (address, rounds) = await _keystoneReceive(tester);
      keyRequests += rounds;
      expect(rounds, greaterThan(0), reason: 'a new account has no keys');
      await waitForQuantumSafeBalance(
        tester,
        total: BigInt.zero,
        available: BigInt.zero,
      );
      evidence.addAll({'address': address, 'keyRequests': rounds});
      return address;
    });

    // Before any Quantum-Safe funds, so the payment can only spend the legacy coin.
    final legacyTxid = await checkProperty(driver, 'W-SEND-03', (
      evidence,
    ) async {
      final legacy = await driver.fund(
        await readLegacyAddress(keystone),
        _legacyFunding,
      );
      await driver.confirm(
        legacy['txid']! as String,
        bonsaiSpendableConfirmations,
      );
      await waitForLegacyBalance(tester, _legacyFunding);
      final labelled = await openSendReview(
        tester,
        address: softwareAddress,
        amount: _fromLegacyText,
      );
      expect(labelled, isTrue, reason: 'Review label');
      await _signOnKeystone(tester);
      await driver.mine(1);
      final coin = await driver.waitForCoinOf(softwareAddress, _fromLegacy);
      final txid = coin['txid']! as String;
      await driver.confirm(txid, bonsaiSpendableConfirmations);
      final tx = await driver.tx(txid);
      evidence.addAll({'txid': txid, 'height': tx['height'], 'tx': tx});
      expect(tx['legacyInputs'], greaterThan(0), reason: 'spends legacy coins');
      expect(tx['pqInputs'], 0, reason: 'spends no PQ coins');
      expect(tx['version'], 7);
      return txid;
    });

    // The legacy payment's Quantum-Safe change is the balance the rest builds on.
    await openBonsaiHome(tester);
    keyRequests += (await _keystoneReceive(tester)).$2;
    await pumpUntil(
      tester,
      () {
        final balance = quantumSafeBalance(tester);
        if (balance == null) return false;
        final fee = _legacyFunding - _fromLegacy - balance.total;
        return fee > BigInt.zero && fee <= _maxFee;
      },
      description: 'Keystone Quantum-Safe change from the legacy payment',
      timeout: const Duration(minutes: 5),
    );
    final start = quantumSafeBalance(tester)!.total;
    await waitForQuantumSafeBalance(tester, total: start, available: start);

    final fundingTxid = await checkProperty(driver, 'W-RECV-02', (
      evidence,
    ) async {
      final funding = await driver.fund(keystoneAddress, _funding);
      final txid = funding['txid']! as String;
      await driver.confirm(txid, bonsaiSpendableConfirmations);
      // A settled receipt moves the key window, which can need another key.
      final (_, rounds) = await _keystoneReceive(tester);
      keyRequests += rounds;
      await waitForQuantumSafeBalance(
        tester,
        total: start + _funding,
        available: start + _funding,
      );
      final indexed = await driver.address(keystoneAddress);
      expect((indexed['balance']! as Map)['balance'], _funding.toInt());
      final tx = await driver.tx(txid);
      evidence.addAll({
        'txid': txid,
        'height': tx['height'],
        'keyRequests': rounds,
      });
      return txid;
    });

    final sendTxid = await checkProperty(driver, 'W-SEND-01', (evidence) async {
      final labelled = await openSendReview(
        tester,
        address: softwareAddress,
        amount: _paymentText,
      );
      expect(labelled, isTrue, reason: 'Review label');
      await _signOnKeystone(tester);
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
      // The change settles at the device's next key, which moves the window again.
      final (_, rounds) = await _keystoneReceive(tester);
      keyRequests += rounds;
      await pumpUntil(
        tester,
        () {
          final balance = quantumSafeBalance(tester);
          if (balance == null) return false;
          final fee = start + _funding - _payment - balance.total;
          return fee > BigInt.zero && fee <= _maxFee;
        },
        description: 'Keystone Quantum-Safe change',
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
        'fee': (start + _funding - _payment - change).toInt(),
        'keyRequests': rounds,
      });
    });

    await checkProperty(driver, 'H-E2E-01', (evidence) async {
      await switchBonsaiAccount(tester, software);
      await waitForQuantumSafeBalance(
        tester,
        total: _fromLegacy + _payment,
        available: _fromLegacy + _payment,
      );
      evidence.addAll({
        'txids': [legacyTxid, fundingTxid, sendTxid],
        'keyRequests': keyRequests,
      });
    });
    await finishBonsaiScenario(tester);
  });
}

/// Imports the Keystone simulator's account from its account QR
/// (KEYSTONE_ACCOUNT_UR, frames separated by spaces) with its birthday at the
/// indexer's tip, makes it active, and returns its UUID.
Future<String> _importKeystone(WidgetTester tester, BonsaiDriver driver) async {
  rust_keystone.resetUrSession();
  var complete = false;
  Uint8List? cbor;
  for (final part in _accountUr.split(' ').where((p) => p.isNotEmpty)) {
    final decoded = await rust_keystone.decodeUrPart(
      part_: part,
      expectedUrType: 'zcash-accounts',
    );
    complete = decoded.complete;
    cbor = decoded.data;
  }
  expect(complete, isTrue, reason: 'Keystone account QR');
  final account = (await rust_keystone.decodeAccountsFromCbor(
    cbor: cbor!,
  )).single;
  final before = {for (final a in await bonsaiAccounts()) a.uuid};
  final birthday = (await driver.status())['lightwalletdHeight']! as int;
  final card = find.byKey(const ValueKey('home_quantum_safe_card'));
  await ProviderScope.containerOf(tester.element(card))
      .read(accountProvider.notifier)
      .importKeystoneAccount(
        name: 'Keystone',
        ufvk: account.ufvk,
        seedFingerprint: account.seedFingerprint,
        zip32Index: account.index,
        birthdayHeight: birthday,
      );
  final uuid = (await bonsaiAccounts())
      .map((a) => a.uuid)
      .singleWhere((uuid) => !before.contains(uuid));
  await switchBonsaiAccount(tester, uuid);
  e2eLog('imported Keystone account $uuid at birthday $birthday');
  return uuid;
}

/// Opens Home's Quantum-Safe Receive for the active Keystone account, answers
/// each key request with the Keystone simulator, and returns the address
/// Receive shows and how many key requests the device answered.
Future<(String, int)> _keystoneReceive(WidgetTester tester) async {
  // Receive runs its own discovery, which can race the one sync runs.
  await _waitForSyncIdle(tester);
  const scan = ValueKey('keystone_bonsai_keys_scan');
  const addressKey = ValueKey('bonsai_receive_address_text');
  final details = find.byType(UntranslatedDetailsButton);
  final stage = find.byType(KeystonePcztQrStage);
  String? error() => tester.any(details)
      ? tester.widget<UntranslatedDetailsButton>(details).details
      : null;

  await tapAppButton(
    tester,
    const ValueKey('home_quantum_safe_receive_button'),
  );
  var rounds = 0;
  while (true) {
    await pumpUntil(
      tester,
      () =>
          tester.any(find.byKey(scan)) ||
          tester.any(find.byKey(addressKey)) ||
          tester.any(details),
      description: 'a Keystone key request or the Quantum-Safe address',
      timeout: const Duration(minutes: 3),
    );
    if (!tester.any(find.byKey(scan))) break;
    if (error() case final message?) {
      fail('Keystone key sharing failed: $message');
    }
    final parts = tester.widget<KeystonePcztQrStage>(stage).urParts;
    await exchangeKeystoneSignature(
      tester,
      parts,
      batch: false,
      keys: true,
      openScanner: () => tapWhenReady(tester, find.byKey(scan)),
    );
    rounds++;
    // The dialog stores the keys, then closes or shows the next request.
    await pumpUntil(
      tester,
      () =>
          !tester.any(find.byKey(scan)) ||
          tester.any(details) ||
          (tester.widget<TextButton>(find.byKey(scan)).onPressed != null &&
              !listEquals(
                tester.widget<KeystonePcztQrStage>(stage).urParts,
                parts,
              )),
      description: 'the Keystone keys to be stored',
      timeout: const Duration(minutes: 3),
    );
  }
  if (error() case final message?) {
    fail('Quantum-Safe address did not load: $message');
  }
  final address = tester.widget<SelectableText>(find.byKey(addressKey)).data!;
  expect(address, startsWith('turegtest1'));
  const close = ValueKey('bonsai_receive_close_button');
  await tapAppWidget(tester, close);
  await pumpUntil(
    tester,
    () => !tester.any(find.byKey(close)),
    description: 'Quantum-Safe receive dialog to close',
  );
  e2eLog('Keystone Quantum-Safe address $address after $rounds key requests');
  return (address, rounds);
}

/// Waits until the active account's sync has finished and is idle.
Future<void> _waitForSyncIdle(WidgetTester tester) => pumpUntil(
  tester,
  () {
    final card = find.byKey(const ValueKey('home_quantum_safe_card'));
    if (!tester.any(card)) return false;
    final container = ProviderScope.containerOf(tester.element(card));
    final state = container.read(syncProvider).value;
    return state != null &&
        state.accountUuid ==
            container.read(accountProvider).value?.activeAccountUuid &&
        !state.isSyncing &&
        state.isSyncComplete;
  },
  description: 'sync to finish',
  timeout: const Duration(minutes: 3),
);

/// Confirms the open Review on the Keystone simulator: it approves the signing
/// request, Vizor scans the signed payment back, and the send completes.
Future<void> _signOnKeystone(WidgetTester tester) async {
  await tapAppButton(tester, const ValueKey('send_confirm_button'));
  final action = find.text('Get signature');
  await waitForWidget(tester, action.hitTestable());
  await exchangeKeystoneSignature(
    tester,
    tester
        .widget<KeystonePcztQrStage>(find.byType(KeystonePcztQrStage))
        .urParts,
    batch: false,
    openScanner: () => tapWhenReady(tester, action),
  );
  const completed = ValueKey('send_status_completed');
  const failed = ValueKey('send_status_failed');
  await pumpUntil(
    tester,
    () => tester.any(find.byKey(completed)) || tester.any(find.byKey(failed)),
    description: 'the Keystone send to finish',
    timeout: const Duration(minutes: 5),
  );
  expect(find.byKey(completed), findsOneWidget, reason: 'Keystone send status');
  e2eLog('Keystone send completed');
}
