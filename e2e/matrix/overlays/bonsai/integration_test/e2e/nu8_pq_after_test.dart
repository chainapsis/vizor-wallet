// The Quantum-Safe vault after NU8, on bonsai only (e2e/matrix/overlays/bonsai
// copies it in; main has no vault). Desktop form factor.
//
// Phase "pq" of scripts/e2e/nu8-boundary-send.sh runs it on the lane and wallet
// that the send test's phases left after A. Through the UI it:
// - reads the vault address from Receive and takes a payment into it,
// - pays from the vault to the wallet's shielded address,
// - deposits shielded funds into the vault.
// Each transaction must mine after A. It then records the wallet state, so the
// next "resume" checks that a restart keeps it.
//
// The build needs VIZOR_BONSAI_REGTEST=1 and the Bonsai defines
// ZCASH_REGTEST_NU7_1_ACTIVATION_HEIGHT and ZCASH_REGTEST_BONSAI_ACTIVATION_HEIGHT
// set to A; the script passes them.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/src/core/config/bonsai_regtest.dart';
import 'package:zcash_wallet/src/core/storage/wallet_paths.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;
import 'package:zcash_wallet/src/rust/api/wallet.dart' as rust_wallet;

import '../support/bonsai_flow.dart' as bonsai;
import '../support/desktop_regtest_flow.dart' as desktop;
import 'support/nu8_lane.dart';
import 'support/nu8_wallet.dart';

const _receiveZatoshi = 50000000;
const _payAmount = '0.1';
const _depositAmount = '0.05';
const _depositZatoshi = 5000000;

late final LaneProfile _profile;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    _profile = await startLane();
  });

  testWidgets(
    'the Quantum-Safe vault receives, pays and takes deposits after NU8',
    _vault,
    timeout: const Timeout(Duration(minutes: 20)),
  );
}

Future<void> _vault(WidgetTester tester) async {
  expect(isMobileFormFactor, isFalse, reason: 'this phase drives desktop');
  expect(bonsaiConfigured, isTrue, reason: 'build with the Bonsai defines');
  final a = _profile.nu8;
  final minedByTxid = minedByTxidOf(await latestState());
  final highest = minedByTxid.values.reduce((x, y) => x > y ? x : y);

  await openLaneWallet(tester);
  final dbPath = await getWalletDbPath();
  final accountUuid = await desktop.firstDesktopRegtestAccountUuid();
  await waitForSyncedBalance(
    tester,
    _profile,
    dbPath,
    accountUuid,
    atLeastHeight: highest,
  );

  // Receive: the vault address from Receive takes a payment from the funder.
  await dismissUpgradeAnnouncement(tester);
  final vault = await bonsai.readQuantumSafeAddress(tester);
  final funding = await driver('POST', '/fund', {
    'address': vault,
    'zatoshi': _receiveZatoshi,
    'confirmations': bonsai.bonsaiSpendableConfirmations,
  });
  final received = await waitForMined(
    tester,
    dbPath,
    accountUuid,
    funding['txid']! as String,
    'the payment into the vault',
  );
  expect(received.height, greaterThan(a));
  await bonsai.waitForQuantumSafeBalance(
    tester,
    total: BigInt.from(_receiveZatoshi),
    available: BigInt.from(_receiveZatoshi),
  );
  minedByTxid[received.txid] = received.height;
  await record('U-PQ-RECEIVE', 'pass', {
    'address': vault,
    'txid': received.txid,
    'mined': received.height,
    'zatoshi': _receiveZatoshi,
  });
  desktop.e2eLog(
    'nu8-pq: vault received ${received.txid} at ${received.height}',
  );

  // Pay: Send, funded from the vault, pays the wallet's shielded address.
  final shielded = await rust_wallet.getUnifiedAddress(
    dbPath: dbPath,
    network: 'regtest',
    accountUuid: accountUuid,
  );
  var before = await historyTxids(dbPath, accountUuid);
  final paidLabel = await _send(
    tester,
    address: shielded,
    amount: _payAmount,
    funding: const ValueKey('send_funding_quantum_safe'),
  );
  final payTxid = await waitForNewTxid(tester, dbPath, accountUuid, before);
  await driver('POST', '/mine', {'blocks': 2});
  final paid = await waitForMined(
    tester,
    dbPath,
    accountUuid,
    payTxid,
    'the payment from the vault',
  );
  expect(paid.height, greaterThan(a));
  minedByTxid[paid.txid] = paid.height;
  await record('U-PQ-SEND', 'pass', {
    'txid': paid.txid,
    'mined': paid.height,
    'reviewSaysQuantumSafe': paidLabel,
  });
  desktop.e2eLog('nu8-pq: vault paid ${paid.txid} at ${paid.height}');
  await bonsai.openBonsaiHome(tester);

  // Deposit: Send, funded from the shielded pool, pays a vault address.
  await waitForSyncedBalance(
    tester,
    _profile,
    dbPath,
    accountUuid,
    atLeastHeight: paid.height,
  );
  // Send offers Shielded funding to a vault address only from spendable
  // Ironwood notes, not Orchard ones.
  await _waitForIronwood(tester, dbPath, accountUuid, _depositZatoshi);
  await dismissUpgradeAnnouncement(tester);
  final depositAddress = await bonsai.readQuantumSafeAddress(tester);
  before = await historyTxids(dbPath, accountUuid);
  final poolsBefore = await _pools(dbPath, accountUuid);
  final depositLabel = await _send(
    tester,
    address: depositAddress,
    amount: _depositAmount,
    funding: const ValueKey('send_funding_ironwood'),
    // Quantum-Safe change from the payment is not spendable yet, so Ironwood
    // can be the only source.
    soleSourceAllowed: true,
  );
  final depositTxid = await waitForNewTxid(tester, dbPath, accountUuid, before);
  await driver('POST', '/mine', {
    'blocks': bonsai.bonsaiSpendableConfirmations,
  });
  final deposited = await waitForMined(
    tester,
    dbPath,
    accountUuid,
    depositTxid,
    'the deposit into the vault',
  );
  expect(deposited.height, greaterThan(a));
  minedByTxid[deposited.txid] = deposited.height;
  // The balances show where the deposit came from, whether or not Send showed
  // a choice: Ironwood paid it and the vault holds it.
  await waitForSyncedBalance(
    tester,
    _profile,
    dbPath,
    accountUuid,
    atLeastHeight: deposited.height,
  );
  final poolsAfter = await _pools(dbPath, accountUuid);
  desktop.e2eLog('nu8-pq: deposit moved $poolsBefore to $poolsAfter');
  expect(
    poolsAfter.ironwood,
    lessThanOrEqualTo(poolsBefore.ironwood - _depositZatoshi),
    reason: 'Ironwood pays the deposit',
  );
  expect(
    poolsAfter.vault,
    greaterThanOrEqualTo(poolsBefore.vault + _depositZatoshi),
    reason: 'the vault holds the deposit',
  );
  await record('U-PQ-DEPOSIT', 'pass', {
    'ironwoodBefore': poolsBefore.ironwood,
    'ironwoodAfter': poolsAfter.ironwood,
    'vaultBefore': poolsBefore.vault,
    'vaultAfter': poolsAfter.vault,
    'address': depositAddress,
    'txid': deposited.txid,
    'mined': deposited.height,
    'reviewSaysQuantumSafe': depositLabel,
  });
  desktop.e2eLog(
    'nu8-pq: vault deposit ${deposited.txid} at ${deposited.height}',
  );
  await bonsai.openBonsaiHome(tester);

  final balance = await waitForSyncedBalance(
    tester,
    _profile,
    dbPath,
    accountUuid,
    atLeastHeight: deposited.height,
  );
  final history = await historyTxids(dbPath, accountUuid);
  await record(kAfterProperty, 'pass', {
    'minedByTxid': minedByTxid,
    'balance': balance,
    'history': history.toList()..sort(),
  });
  desktop.e2eLog(
    'nu8-pq: PASS; balance $balance, ${history.length} transactions',
  );
}

/// Sends through the desktop Send screen with [funding] as the funding source.
/// Returns whether Review names Quantum-Safe.
Future<bool> _send(
  WidgetTester tester, {
  required String address,
  required String amount,
  required ValueKey<String> funding,
  bool soleSourceAllowed = false,
}) async {
  await dismissUpgradeAnnouncement(tester);
  await desktop.tapAppWidget(
    tester,
    const ValueKey('home_desktop_send_button'),
  );
  await desktop.enterAppText(
    tester,
    const ValueKey('send_address_field'),
    address,
  );
  await desktop.enterAppText(
    tester,
    const ValueKey('send_amount_field'),
    amount,
  );
  // Send shows the funding choice only when more than one source can pay.
  // With one source it selects that source and shows no choice.
  final choice = find.byKey(const ValueKey('send_funding_pool'));
  final deadline = DateTime.now().add(
    soleSourceAllowed ? const Duration(seconds: 20) : const Duration(minutes: 1),
  );
  while (!tester.any(find.byKey(funding)) && DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 250));
  }
  if (tester.any(find.byKey(funding))) {
    await desktop.tapAppWidget(tester, funding);
  } else if (soleSourceAllowed && !tester.any(choice)) {
    desktop.e2eLog('nu8-pq: Send selected its only funding source itself');
  } else {
    logScreenText(tester, 'no funding source ${funding.value}');
    fail('Send offered no funding source ${funding.value}');
  }
  await desktop.tapAppButton(tester, const ValueKey('send_review_button'));
  await desktop.pumpUntil(
    tester,
    () => tester.any(find.byKey(const ValueKey('send_confirm_button'))),
    description: 'Review',
    timeout: const Duration(minutes: 2),
  );
  final quantumSafe = tester.any(find.textContaining('Quantum-Safe'));
  await desktop.tapAppButton(tester, const ValueKey('send_confirm_button'));
  await desktop.pumpUntil(
    tester,
    () {
      if (tester.any(find.byKey(const ValueKey('send_status_failed')))) {
        fail('the send from ${funding.value} failed');
      }
      return tester.any(find.byKey(const ValueKey('send_status_completed')));
    },
    description: 'the send from ${funding.value} to complete',
    timeout: const Duration(minutes: 5),
  );
  return quantumSafe;
}

/// Waits until the account can spend [zatoshi] of Ironwood, mining a block
/// every 20 seconds, and logs the shielded pools.
Future<void> _waitForIronwood(
  WidgetTester tester,
  String dbPath,
  String accountUuid,
  int zatoshi,
) async {
  final deadline = DateTime.now().add(const Duration(minutes: 3));
  var nextMine = DateTime.now().add(const Duration(seconds: 20));
  String? last;
  while (true) {
    final balance = await rust_sync.getBalance(
      dbPath: dbPath,
      network: 'regtest',
      accountUuid: accountUuid,
    );
    final pools =
        'ironwood ${balance.ironwood} (pending ${balance.ironwoodPending}), '
        'orchard ${balance.orchard} (pending ${balance.orchardPending}), '
        'sapling ${balance.sapling}, transparent ${balance.transparent}';
    if (pools != last) {
      desktop.e2eLog('nu8-pq: pools $pools');
      last = pools;
    }
    if (balance.ironwood.toInt() > zatoshi) return;
    if (DateTime.now().isAfter(deadline)) {
      fail('the account cannot spend $zatoshi zatoshi of Ironwood: $pools');
    }
    if (DateTime.now().isAfter(nextMine)) {
      await driver('POST', '/mine', {'blocks': 1});
      nextMine = DateTime.now().add(const Duration(seconds: 20));
    }
    await tester.pump(const Duration(milliseconds: 500));
    await Future<void>.delayed(const Duration(milliseconds: 500));
  }
}

/// The account's Ironwood and vault totals, pending value included.
Future<({int ironwood, int vault})> _pools(
  String dbPath,
  String accountUuid,
) async {
  final balance = await rust_sync.getBalance(
    dbPath: dbPath,
    network: 'regtest',
    accountUuid: accountUuid,
  );
  return (
    ironwood: (balance.ironwood + balance.ironwoodPending).toInt(),
    vault: (balance.quantumSafeTotal ?? BigInt.zero).toInt(),
  );
}
