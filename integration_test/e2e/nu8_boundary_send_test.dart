// Plan A3: the Send flow across NU8, then a real restart. The desktop build drives
// the desktop Send screen; a build with VIZOR_FORM_FACTOR=mobile drives the mobile
// wizard.
//
// Phase "prepare" (the default) imports a wallet and funds it with Ironwood
// coinbase. At A-3 it checks that Review shows the hold copy. At A-1 it sends
// through the same screen, then mines through A and records the balance and
// history.
//
// Phase "resume" runs in a new process on the same lane and desktop state. It
// unlocks the wallet, syncs, checks that the balance and history match what
// prepare recorded, and checks that the A-1 send was mined in block A.
//
// NU8_E2E_PHASE (environment, else dart-define) picks the phase.
// scripts/e2e/nu8-boundary-send.sh runs both phases.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/app.dart';
import 'package:zcash_wallet/src/core/storage/wallet_paths.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;
import 'package:zcash_wallet/src/rust/api/wallet.dart' as rust_wallet;

import '../support/desktop_regtest_flow.dart' as desktop;
import '../support/mobile_regtest_flow.dart' as mobile;
import 'support/nu8_lane.dart';

const _definedPhase = String.fromEnvironment('NU8_E2E_PHASE');
final _phase =
    Platform.environment['NU8_E2E_PHASE'] ??
    (_definedPhase.isEmpty ? 'prepare' : _definedPhase);

/// The Dart copy for Rust's send hold (`sendPaymentRequestCheckUpgradeHold`).
const _holdCopy = 'Paused for the network upgrade';
const _sendAmount = '0.01';
const _prepareProperty = 'U-A3-PREPARE';

late final LaneProfile _profile;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    _profile = await startLane();
  });

  if (_phase == 'resume') {
    testWidgets(
      'balances and history survive a restart after NU8',
      _resume,
      timeout: const Timeout(Duration(minutes: 10)),
    );
  } else {
    testWidgets(
      'Send holds before NU8 and works at A-1',
      _prepare,
      timeout: const Timeout(Duration(minutes: 15)),
    );
  }
}

Future<void> _prepare(WidgetTester tester) async {
  await cleanupLaneWallet();
  await writeLaneEndpoint(_profile);
  final a = _profile.nu8;

  await tester.pumpWidget(await buildBootstrappedZcashWalletApp());
  await importLaneWallet(tester);
  final dbPath = await getWalletDbPath();
  final accountUuid = await desktop.firstDesktopRegtestAccountUuid();
  final address = await rust_wallet.getUnifiedAddress(
    dbPath: dbPath,
    network: 'regtest',
    accountUuid: accountUuid,
  );
  expect(
    await laneTip(_profile) + 3 + 100 + 10,
    lessThan(a - 3),
    reason: 'the lane has no room to fund before A-3; reset it',
  );
  await driver('POST', '/fund-coinbase', {
    'address': address,
    'blocks': 3,
    'maturity': 100,
  });
  final funded = await waitForSyncedBalance(
    tester,
    _profile,
    dbPath,
    accountUuid,
  );
  desktop.e2eLog('nu8-send: funded $funded zatoshi');

  // A-3: Review refuses with the hold copy.
  await driver('POST', '/mine-to', {'height': a - 3});
  await waitForSyncedBalance(
    tester,
    _profile,
    dbPath,
    accountUuid,
    atLeastHeight: a - 3,
  );
  await _composeSend(tester, address);
  await _expectHold(tester);
  await record('U-A3-HOLD', 'pass', {'tip': a - 3, 'nu8': a});
  desktop.e2eLog('nu8-send: A-3 shows "$_holdCopy"');

  // A-1: the same screen sends on the NU8 branch.
  await driver('POST', '/mine-to', {'height': a - 1});
  await waitForSyncedBalance(
    tester,
    _profile,
    dbPath,
    accountUuid,
    atLeastHeight: a - 1,
  );
  final before = await _historyTxids(dbPath, accountUuid);
  await _sendFromCompose(tester);
  final sent = (await _historyTxids(dbPath, accountUuid)).difference(before);
  expect(sent, hasLength(1), reason: 'the A-1 send adds one transaction');
  final txid = sent.single;
  await record('U-A3-EDGE-SEND', 'pass', {'tip': a - 1, 'txid': txid});
  desktop.e2eLog('nu8-send: A-1 send $txid completed');

  // Through A: the send mines in block A.
  await driver('POST', '/mine-to', {'height': a + 2});
  final balance = await waitForSyncedBalance(
    tester,
    _profile,
    dbPath,
    accountUuid,
    atLeastHeight: a + 2,
  );
  final mined = await _minedHeight(dbPath, accountUuid, txid);
  expect(mined, a, reason: 'the A-1 send mines in block A');
  final history = await _historyTxids(dbPath, accountUuid);
  await record(_prepareProperty, 'pass', {
    'txid': txid,
    'mined': mined,
    'balance': balance,
    'history': history.toList()..sort(),
  });
  desktop.e2eLog('nu8-send: PASS prepare; A-1 send mined at $mined');
}

Future<void> _resume(WidgetTester tester) async {
  final prepared = (await driver('GET', '/records'))['records']! as List;
  final last = prepared.cast<Map<String, Object?>>().lastWhere(
    (record) => record['property'] == _prepareProperty,
    orElse: () => fail('run the prepare phase on this lane first'),
  );
  final evidence = last['evidence']! as Map<String, Object?>;

  await tester.pumpWidget(await buildBootstrappedZcashWalletApp());
  if (isMobileFormFactor) {
    await mobile.enterPasscode(tester, mobile.mobileE2ePasscode);
    await mobile.waitForHome(tester);
  } else {
    await desktop.unlockDesktopRegtestWallet(tester);
  }
  final dbPath = await getWalletDbPath();
  final accountUuid = await desktop.firstDesktopRegtestAccountUuid();
  final a = _profile.nu8;
  final balance = await waitForSyncedBalance(
    tester,
    _profile,
    dbPath,
    accountUuid,
    atLeastHeight: a + 2,
  );
  final history = (await _historyTxids(dbPath, accountUuid)).toList()..sort();
  expect(balance, evidence['balance'], reason: 'balance after restart');
  expect(history, evidence['history'], reason: 'history after restart');
  final txid = evidence['txid']! as String;
  expect(await _minedHeight(dbPath, accountUuid, txid), a);
  await record('U-A3-RESTART', 'pass', {
    'balance': balance,
    'transactions': history.length,
  });
  desktop.e2eLog(
    'nu8-send: PASS resume; balance $balance, ${history.length} transactions',
  );
}

/// Opens Send and fills in the recipient and amount.
Future<void> _composeSend(WidgetTester tester, String address) async {
  if (isMobileFormFactor) {
    await mobile.tapAppButton(tester, const ValueKey('mobile_home_send'));
    await mobile.enterText(
      tester,
      const ValueKey('mobile_send_address_field'),
      address,
    );
    await mobile.tapAppButton(
      tester,
      const ValueKey('mobile_send_continue'),
      timeout: const Duration(minutes: 1),
    );
    await mobile.enterText(
      tester,
      const ValueKey('mobile_send_amount_input'),
      _sendAmount,
    );
  } else {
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
      _sendAmount,
    );
  }
}

/// Asks for Review inside the hold. Desktop refuses at Review; mobile proposes
/// at Confirm and shows the refusal on its failure page. Either way the user
/// sees the hold copy, and the flow returns to the filled-in form.
Future<void> _expectHold(WidgetTester tester) async {
  if (isMobileFormFactor) {
    await mobile.tapAppButton(
      tester,
      const ValueKey('mobile_send_review_button'),
      timeout: const Duration(minutes: 1),
    );
    await mobile.pumpUntil(
      tester,
      () =>
          tester.any(find.textContaining(_holdCopy)) ||
          tester.any(find.byKey(const ValueKey('mobile_send_confirm'))),
      description: 'Review or the hold copy at A-3',
      timeout: const Duration(minutes: 1),
    );
    if (!tester.any(find.textContaining(_holdCopy))) {
      await mobile.tapAppButton(tester, const ValueKey('mobile_send_confirm'));
    }
    await mobile.pumpUntil(
      tester,
      () => tester.any(find.textContaining(_holdCopy)),
      description: 'the hold copy at A-3',
      timeout: const Duration(minutes: 1),
    );
    expect(
      find.byKey(const ValueKey('mobile_send_status_succeeded')),
      findsNothing,
    );
    await mobile.tapAppButton(tester, const ValueKey('mobile_send_try_again'));
  } else {
    await desktop.tapAppButton(tester, const ValueKey('send_review_button'));
    await desktop.pumpUntil(
      tester,
      () => tester.any(find.textContaining(_holdCopy)),
      description: 'the hold copy at A-3',
      timeout: const Duration(minutes: 1),
    );
    expect(
      find.byKey(const ValueKey('send_confirm_button')),
      findsNothing,
      reason: 'Review must not open inside the hold',
    );
  }
}

/// Sends what the form holds and waits for the success page.
Future<void> _sendFromCompose(WidgetTester tester) async {
  if (isMobileFormFactor) {
    // "Try again" after the hold returns to the review step with the same
    // recipient and amount, so retrying is Confirm again. A form that dropped
    // back to the amount step goes through Review first.
    const confirmKey = ValueKey('mobile_send_confirm');
    const reviewKey = ValueKey('mobile_send_review_button');
    await mobile.pumpUntil(
      tester,
      () =>
          tester.any(find.byKey(confirmKey)) ||
          tester.any(find.byKey(reviewKey)),
      description: 'the review step or the amount step after Try again',
      timeout: const Duration(minutes: 1),
    );
    final fromReview = tester.any(find.byKey(confirmKey));
    if (!fromReview) {
      await mobile.tapAppButton(
        tester,
        reviewKey,
        timeout: const Duration(minutes: 1),
      );
    }
    desktop.e2eLog(
      'nu8-send: retrying from the ${fromReview ? 'review' : 'amount'} step',
    );
    await mobile.tapAppButton(
      tester,
      const ValueKey('mobile_send_confirm'),
      timeout: const Duration(minutes: 1),
    );
    await mobile.pumpUntil(
      tester,
      () => tester.any(
        find.byKey(const ValueKey('mobile_send_status_succeeded')),
      ),
      description: 'the A-1 send to succeed',
      timeout: const Duration(minutes: 4),
    );
  } else {
    await desktop.tapAppButton(tester, const ValueKey('send_review_button'));
    await desktop.tapAppButton(tester, const ValueKey('send_confirm_button'));
    await desktop.pumpUntil(
      tester,
      () => tester.any(find.byKey(const ValueKey('send_status_completed'))),
      description: 'the A-1 send to complete',
      timeout: const Duration(minutes: 4),
    );
  }
}

Future<Set<String>> _historyTxids(String dbPath, String accountUuid) async {
  final history = await rust_sync.getTransactionHistory(
    dbPath: dbPath,
    network: 'regtest',
    accountUuid: accountUuid,
  );
  return history.map((tx) => tx.txidHex).toSet();
}

Future<int?> _minedHeight(
  String dbPath,
  String accountUuid,
  String txid,
) async {
  final history = await rust_sync.getTransactionHistory(
    dbPath: dbPath,
    network: 'regtest',
    accountUuid: accountUuid,
  );
  final tx = history.where((tx) => tx.txidHex == txid).firstOrNull;
  if (tx == null || tx.minedHeight == BigInt.zero) return null;
  return tx.minedHeight.toInt();
}
