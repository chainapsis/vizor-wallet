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
// unlocks the wallet, syncs, and checks that the balance, the history and each
// transaction's block match the latest phase's record.
//
// Phase "after" uses the wallet after A. It receives a transparent payment,
// shields it and sends through the UI, and each transaction must mine after A.
// A second "resume" then checks that a restart keeps all of it.
//
// A different build may run each phase on the same state, for example a release
// for prepare and the next build for resume and after (an app update across NU8).
//
// NU8_E2E_PHASE (environment, else dart-define) picks the phase.
// scripts/e2e/nu8-boundary-send.sh runs the phases.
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
import 'support/nu8_wallet.dart';

const _definedPhase = String.fromEnvironment('NU8_E2E_PHASE');
final _phase =
    Platform.environment['NU8_E2E_PHASE'] ??
    (_definedPhase.isEmpty ? 'prepare' : _definedPhase);

/// The Dart copy for Rust's send hold (`sendPaymentRequestCheckUpgradeHold`).
const _holdCopy = 'Paused for the network upgrade';
const _sendAmount = '0.01';
const _receiveZatoshi = 50000000;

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
  } else if (_phase == 'after') {
    testWidgets(
      'receive, shield and send work after NU8',
      _after,
      timeout: const Timeout(Duration(minutes: 20)),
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
  final before = await historyTxids(dbPath, accountUuid);
  await _sendFromCompose(tester);
  final sent = (await historyTxids(dbPath, accountUuid)).difference(before);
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
  final mined = await minedHeight(dbPath, accountUuid, txid);
  expect(mined, a, reason: 'the A-1 send mines in block A');
  final history = await historyTxids(dbPath, accountUuid);
  await record(kPrepareProperty, 'pass', {
    'txid': txid,
    'mined': mined,
    'minedByTxid': {txid: mined},
    'balance': balance,
    'history': history.toList()..sort(),
  });
  desktop.e2eLog('nu8-send: PASS prepare; A-1 send mined at $mined');
}

Future<void> _resume(WidgetTester tester) async {
  final state = await latestState();
  final evidence = state['evidence']! as Map<String, Object?>;
  final minedByTxid = minedByTxidOf(state);

  await openLaneWallet(tester);
  final dbPath = await getWalletDbPath();
  final accountUuid = await desktop.firstDesktopRegtestAccountUuid();
  final highest = minedByTxid.values.reduce((x, y) => x > y ? x : y);
  final balance = await waitForSyncedBalance(
    tester,
    _profile,
    dbPath,
    accountUuid,
    atLeastHeight: highest,
  );
  final history = (await historyTxids(dbPath, accountUuid)).toList()..sort();
  expect(balance, evidence['balance'], reason: 'balance after restart');
  expect(history, evidence['history'], reason: 'history after restart');
  for (final MapEntry(key: txid, value: height) in minedByTxid.entries) {
    expect(
      await minedHeight(dbPath, accountUuid, txid),
      height,
      reason: '$txid after restart',
    );
  }
  final afterPhase = state['property'] == kAfterProperty;
  await record(afterPhase ? 'U-AFTER-RESTART' : 'U-A3-RESTART', 'pass', {
    'balance': balance,
    'transactions': history.length,
  });
  desktop.e2eLog(
    'nu8-send: PASS resume after ${state['property']}; balance $balance, '
    '${history.length} transactions',
  );
}

Future<void> _after(WidgetTester tester) async {
  final minedByTxid = minedByTxidOf(await latestState());
  final a = _profile.nu8;

  await openLaneWallet(tester);
  final dbPath = await getWalletDbPath();
  final accountUuid = await desktop.firstDesktopRegtestAccountUuid();
  await waitForSyncedBalance(
    tester,
    _profile,
    dbPath,
    accountUuid,
    atLeastHeight: a + 2,
  );

  // Receive: a transparent payment from the lane's funder, mined after A.
  final transparent = await rust_wallet.getTransparentReceiveAddress(
    dbPath: dbPath,
    network: 'regtest',
    accountUuid: accountUuid,
  );
  final funding = await driver('POST', '/fund', {
    'address': transparent,
    'zatoshi': _receiveZatoshi,
    'confirmations': 2,
  });
  final received = await waitForMined(
    tester,
    dbPath,
    accountUuid,
    funding['txid']! as String,
    'the transparent payment',
  );
  expect(received.height, greaterThan(a));
  minedByTxid[received.txid] = received.height;
  await record('U-AFTER-RECEIVE', 'pass', {
    'txid': received.txid,
    'mined': received.height,
    'zatoshi': _receiveZatoshi,
  });
  desktop.e2eLog('nu8-send: received ${received.txid} at ${received.height}');

  // Shield: the received funds move into the shielded pool after A.
  await _waitUntilShieldable(tester, dbPath, accountUuid);
  var before = await historyTxids(dbPath, accountUuid);
  await _shieldFromHome(tester);
  final shieldTxid = await waitForNewTxid(tester, dbPath, accountUuid, before);
  await driver('POST', '/mine', {'blocks': 2});
  final shielded = await waitForMined(
    tester,
    dbPath,
    accountUuid,
    shieldTxid,
    'the shielding transaction',
  );
  expect(shielded.height, greaterThan(a));
  minedByTxid[shielded.txid] = shielded.height;
  await record('U-AFTER-SHIELD', 'pass', {
    'txid': shielded.txid,
    'mined': shielded.height,
  });
  desktop.e2eLog('nu8-send: shielded ${shielded.txid} at ${shielded.height}');

  // Send: the Send screen pays the wallet's own address after A.
  final address = await rust_wallet.getUnifiedAddress(
    dbPath: dbPath,
    network: 'regtest',
    accountUuid: accountUuid,
  );
  await waitForSyncedBalance(
    tester,
    _profile,
    dbPath,
    accountUuid,
    atLeastHeight: shielded.height,
  );
  before = await historyTxids(dbPath, accountUuid);
  await _composeSend(tester, address);
  await _sendFromCompose(tester);
  final sendTxid = await waitForNewTxid(tester, dbPath, accountUuid, before);
  await driver('POST', '/mine', {'blocks': 2});
  final sent = await waitForMined(
    tester,
    dbPath,
    accountUuid,
    sendTxid,
    'the send after A',
  );
  expect(sent.height, greaterThan(a));
  minedByTxid[sent.txid] = sent.height;
  await record('U-AFTER-SEND', 'pass', {
    'txid': sent.txid,
    'mined': sent.height,
  });
  desktop.e2eLog('nu8-send: sent ${sent.txid} at ${sent.height}');

  final balance = await waitForSyncedBalance(
    tester,
    _profile,
    dbPath,
    accountUuid,
    atLeastHeight: sent.height,
  );
  final history = await historyTxids(dbPath, accountUuid);
  await record(kAfterProperty, 'pass', {
    'minedByTxid': minedByTxid,
    'balance': balance,
    'history': history.toList()..sort(),
  });
  desktop.e2eLog(
    'nu8-send: PASS after; balance $balance, ${history.length} transactions',
  );
}

Future<void> _waitUntilShieldable(
  WidgetTester tester,
  String dbPath,
  String accountUuid,
) async {
  final deadline = DateTime.now().add(const Duration(minutes: 3));
  var reason = '';
  while (DateTime.now().isBefore(deadline)) {
    final status = await rust_sync.getShieldTransparentStatus(
      dbPath: dbPath,
      network: 'regtest',
      accountUuid: accountUuid,
    );
    if (status.canShield) return;
    reason = status.reason;
    await tester.pump(const Duration(milliseconds: 200));
    await Future<void>.delayed(const Duration(milliseconds: 300));
  }
  fail('the received funds never became shieldable: $reason');
}

/// Shields the transparent balance from Home. Desktop has a button; mobile opens
/// a scene with a slider.
Future<void> _shieldFromHome(WidgetTester tester) async {
  if (!isMobileFormFactor) {
    // Bonsai's home folds the transparent balance and its Shield button into a
    // balance breakdown that opens with Expand. Main's home shows them.
    const toggle = ValueKey('home_balance_breakdown_toggle');
    if (tester.any(find.byKey(toggle)) &&
        !tester.any(find.byKey(const ValueKey('home_balance_breakdown_rows')))) {
      await tapUncovered(tester, toggle);
      await tester.pump(const Duration(milliseconds: 600));
    }
    // Wait for the button to enable rather than for its copy, which changes.
    try {
      await desktop.pumpUntil(
        tester,
        () {
          final button = find.byKey(
            const ValueKey('home_shield_balance_button'),
          );
          return tester.any(button) &&
              tester.widget<Semantics>(button).properties.enabled == true;
        },
        description: 'the Shield button to enable',
        timeout: const Duration(minutes: 2),
      );
    } on TestFailure {
      logScreenText(tester, 'the Shield button stayed disabled');
      rethrow;
    }
    await tapUncovered(tester, const ValueKey('home_shield_balance_button'));
    return;
  }
  await mobile.tapAppButton(
    tester,
    const ValueKey('mobile_home_shield_balance_button'),
    timeout: const Duration(minutes: 2),
  );
  const slide = ValueKey('mobile_shield_slide');
  const complete = ValueKey('mobile_shield_complete');
  await mobile.pumpUntil(
    tester,
    () => tester.any(find.byKey(slide)),
    description: 'the shield slider',
    timeout: const Duration(minutes: 1),
  );
  // The slider ignores input until the review state settles, so drag until the
  // scene leaves it.
  final deadline = DateTime.now().add(const Duration(minutes: 1));
  while (tester.any(find.byKey(slide)) && DateTime.now().isBefore(deadline)) {
    final box = tester.getRect(find.byKey(slide));
    await tester.timedDragFrom(
      Offset(box.left + 24, box.center.dy),
      Offset(box.width, 0),
      const Duration(milliseconds: 400),
    );
    await mobile.settle(tester, const Duration(seconds: 2));
  }
  await mobile.pumpUntil(
    tester,
    () => tester.any(find.byKey(complete)),
    description: 'the shield to complete',
    timeout: const Duration(minutes: 4),
  );
  await mobile.tapAppButton(tester, complete);
  await mobile.waitForHome(tester);
}

/// Opens Send and fills in the recipient and amount.
Future<void> _composeSend(WidgetTester tester, String address) async {
  await dismissUpgradeAnnouncement(tester);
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
