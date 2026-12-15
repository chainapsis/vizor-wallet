// Wallet steps that several NU8 phases share: reopening the lane's wallet,
// reading the state an earlier phase recorded, and waiting for transactions.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/app.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;

import '../../support/desktop_regtest_flow.dart' as desktop;
import '../../support/mobile_regtest_flow.dart' as mobile;
import 'nu8_lane.dart';

/// The record prepare writes: balance, history and each transaction's block.
const kPrepareProperty = 'U-A3-PREPARE';

/// The record each later phase that changes the wallet writes, in the same shape.
const kAfterProperty = 'U-AFTER-STATE';

/// The latest state record from prepare or a later phase.
Future<Map<String, Object?>> latestState() async {
  final records = (await driver('GET', '/records'))['records']! as List;
  return records.cast<Map<String, Object?>>().lastWhere(
    (record) =>
        record['property'] == kPrepareProperty ||
        record['property'] == kAfterProperty,
    orElse: () => fail('run the prepare phase on this lane first'),
  );
}

/// The block of each transaction in a state record.
Map<String, int> minedByTxidOf(Map<String, Object?> state) {
  final evidence = state['evidence']! as Map<String, Object?>;
  return {...(evidence['minedByTxid']! as Map).cast<String, int>()};
}

/// Starts the app on the existing wallet and unlocks it.
Future<void> openLaneWallet(WidgetTester tester) async {
  await tester.pumpWidget(await buildBootstrappedZcashWalletApp());
  if (isMobileFormFactor) {
    await mobile.enterPasscode(tester, mobile.mobileE2ePasscode);
    await mobile.waitForHome(tester);
  } else {
    await desktop.unlockDesktopRegtestWallet(tester);
  }
}

Future<Set<String>> historyTxids(String dbPath, String accountUuid) async {
  final history = await rust_sync.getTransactionHistory(
    dbPath: dbPath,
    network: 'regtest',
    accountUuid: accountUuid,
  );
  return history.map((tx) => tx.txidHex).toSet();
}

Future<int?> minedHeight(String dbPath, String accountUuid, String txid) async {
  final history = await rust_sync.getTransactionHistory(
    dbPath: dbPath,
    network: 'regtest',
    accountUuid: accountUuid,
  );
  final tx = history.where((tx) => tx.txidHex == txid).firstOrNull;
  if (tx == null || tx.minedHeight == BigInt.zero) return null;
  return tx.minedHeight.toInt();
}

/// Txids match in either byte order. History holds internal order; the node
/// and its tools print display order, which reverses the bytes.
bool sameTxid(String x, String y) {
  if (x == y) return true;
  final bytes = [
    for (var i = 0; i + 2 <= y.length; i += 2) y.substring(i, i + 2),
  ];
  return x == bytes.reversed.join();
}

/// Waits for one transaction that [before] lacks and returns its txid.
Future<String> waitForNewTxid(
  WidgetTester tester,
  String dbPath,
  String accountUuid,
  Set<String> before,
) async {
  final deadline = DateTime.now().add(const Duration(minutes: 4));
  while (DateTime.now().isBefore(deadline)) {
    final added = (await historyTxids(dbPath, accountUuid)).difference(before);
    if (added.isNotEmpty) {
      expect(added, hasLength(1), reason: 'one new transaction');
      return added.single;
    }
    await tester.pump(const Duration(milliseconds: 200));
    await Future<void>.delayed(const Duration(milliseconds: 300));
  }
  logScreenText(tester, 'no new transaction');
  fail('no new transaction in history');
}

/// The text on screen, or under [within], one entry per distinct string.
String screenText(WidgetTester tester, {Finder? within}) {
  final texts = find.byType(RichText);
  final found = <String>{
    for (final widget in tester.widgetList<RichText>(
      within == null ? texts : find.descendant(of: within, matching: texts),
    ))
      widget.text.toPlainText().trim(),
  }..remove('');
  final joined = found.join(' | ');
  return joined.length > 2000 ? '${joined.substring(0, 2000)}...' : joined;
}

/// Logs the text on screen, to show which state a wait stopped in.
void logScreenText(WidgetTester tester, String why) {
  desktop.e2eLog('$why; screen: ${screenText(tester)}');
}

/// Closes the announcement home shows once an upgrade is live, with its
/// "Got it" button as a user would. Returns whether it was showing.
Future<bool> dismissUpgradeAnnouncement(WidgetTester tester) async {
  final gotIt = find.byKey(const ValueKey('nu7_announcement_got_it_button'));
  if (!tester.any(gotIt)) return false;
  final text = screenText(
    tester,
    within: find.byKey(const ValueKey('nu7_announcement')),
  );
  desktop.e2eLog('closing the upgrade announcement: $text');
  await tester.ensureVisible(gotIt);
  await tester.pump(const Duration(milliseconds: 100));
  await tester.tap(gotIt);
  await desktop.pumpUntil(
    tester,
    () => !tester.any(gotIt),
    description: 'the upgrade announcement to close',
    timeout: const Duration(seconds: 15),
  );
  return true;
}

/// Taps [key] once no other widget covers its center. Logs the covering
/// widget, which a fixed delay would hide.
Future<void> tapUncovered(
  WidgetTester tester,
  Key key, {
  Duration timeout = const Duration(seconds: 30),
}) async {
  final finder = find.byKey(key);
  await tester.ensureVisible(finder);
  await tester.pump(const Duration(milliseconds: 100));
  final deadline = DateTime.now().add(timeout);
  String? cover;
  while (true) {
    if (await dismissUpgradeAnnouncement(tester)) {
      await tester.ensureVisible(finder);
      await tester.pump(const Duration(milliseconds: 100));
    }
    final box = tester.renderObject<RenderBox>(finder);
    final center = box.localToGlobal(box.size.center(Offset.zero));
    final path = tester.hitTestOnBinding(center).path;
    if (path.any((entry) => identical(entry.target, box))) break;
    final top = path.isEmpty ? null : path.first.target;
    final now = top is RenderObject ? '${top.debugCreator}' : '$top';
    if (now != cover) {
      cover = now;
      desktop.e2eLog(
        '$key is covered at $center by '
        '${now.length > 600 ? now.substring(0, 600) : now}',
      );
      logScreenText(tester, 'while $key is covered');
    }
    if (DateTime.now().isAfter(deadline)) fail('$key stayed covered');
    await tester.pump(const Duration(milliseconds: 500));
  }
  await tester.tap(finder);
  await tester.pump(const Duration(milliseconds: 250));
  desktop.e2eLog('tapped $key');
}

/// Waits until [txid] (either byte order) is mined, pumping frames so the app's
/// sync loop runs and mining a block every 20 seconds until it is. Returns the
/// txid as history holds it and its block.
Future<({String txid, int height})> waitForMined(
  WidgetTester tester,
  String dbPath,
  String accountUuid,
  String txid,
  String what,
) async {
  final deadline = DateTime.now().add(const Duration(minutes: 5));
  // A block mined right after a broadcast can miss the transaction, which the
  // node may still be verifying. A chain keeps mining, so mine another.
  var nextMine = DateTime.now().add(const Duration(seconds: 20));
  while (DateTime.now().isBefore(deadline)) {
    if (DateTime.now().isAfter(nextMine)) {
      await driver('POST', '/mine', {'blocks': 1});
      desktop.e2eLog('mined a block for $what');
      nextMine = DateTime.now().add(const Duration(seconds: 20));
    }
    final history = await rust_sync.getTransactionHistory(
      dbPath: dbPath,
      network: 'regtest',
      accountUuid: accountUuid,
    );
    final tx = history.where((tx) => sameTxid(tx.txidHex, txid)).firstOrNull;
    if (tx != null && tx.minedHeight > BigInt.zero) {
      return (txid: tx.txidHex, height: tx.minedHeight.toInt());
    }
    await tester.pump(const Duration(milliseconds: 200));
    await Future<void>.delayed(const Duration(milliseconds: 300));
  }
  fail('$what ($txid) did not mine');
}
