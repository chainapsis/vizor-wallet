// Quantum vault steps for the Bonsai vault scenarios: moving funds into the
// vault from Transparent or Shielded, and moving everything back out to
// Shielded. See bonsai_flow.dart for the driver and the shared wallet steps.
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/config/network_config.dart';
import 'package:zcash_wallet/src/core/storage/wallet_paths.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/quantum_vault_flow.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/quantum_vault_screens.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;

import 'desktop_regtest_flow.dart';
import 'e2e_demo.dart';

/// Sync state read from the app root, so it works on any screen.
SyncState? vaultSyncState(WidgetTester tester) => ProviderScope.containerOf(
  tester.element(find.byType(WidgetsApp).first),
).read(syncProvider).value;

/// Opens the Quantum vault from the sidebar.
Future<void> openQuantumVault(WidgetTester tester) async {
  await tapAppWidget(tester, const ValueKey('sidebar_quantum_safe_button'));
  await pumpUntil(
    tester,
    () =>
        tester.any(find.byType(QuantumVaultView)) ||
        tester.any(find.byType(QuantumVaultEmptyView)),
    description: 'Quantum vault',
    timeout: const Duration(minutes: 1),
  );
}

/// Taps the [AppButton] labelled [label] once it is enabled, looking only
/// inside [within] when given.
Future<void> _tapLabelled(
  WidgetTester tester,
  String label, {
  Type? within,
  Duration timeout = const Duration(minutes: 2),
}) async {
  Finder button() {
    final labelled = find.widgetWithText(AppButton, label);
    return within == null
        ? labelled
        : find.descendant(of: find.byType(within), matching: labelled);
  }

  await pumpUntil(
    tester,
    () => tester
        .widgetList<AppButton>(button())
        .any((button) => button.onPressed != null),
    description: '"$label" to be enabled',
    timeout: timeout,
  );
  final target = button().first;
  await tester.ensureVisible(target);
  await tester.pump(const Duration(milliseconds: 50));
  await tester.tap(target);
  await tester.pump(const Duration(milliseconds: 250));
  e2eLog('tapped "$label"');
  await e2eDemoPause(tester);
}

/// Txids of [accountUuid]'s Activity rows, in the node's display order.
Future<Set<String>> historyTxids(String accountUuid) async {
  final rows = await rust_sync.getTransactionHistory(
    dbPath: await getWalletDbPath(),
    network: kZcashDefaultNetworkName,
    accountUuid: accountUuid,
  );
  // Rows carry txids in internal byte order; the node reports them reversed.
  return {
    for (final row in rows)
      [
        for (var i = row.txidHex.length - 2; i >= 0; i -= 2)
          row.txidHex.substring(i, i + 2),
      ].join(),
  };
}

/// Waits for the send status screen to report the move done.
Future<void> _waitForMoveSent(WidgetTester tester) async {
  await pumpUntil(
    tester,
    () {
      if (tester.any(find.byKey(const ValueKey('send_status_failed')))) {
        fail('Move failed.');
      }
      return tester.any(find.byKey(const ValueKey('send_status_completed')));
    },
    description: 'move to complete',
    timeout: const Duration(minutes: 5),
  );
  await e2eDemoDetail(tester, 'The status screen shows the move sent');
}

/// Moves funds from [source] into the vault: [amount] (a decimal ZEC string),
/// or Max when null. Starts on the vault page and ends on the status screen.
/// Returns what Review proposed: the vault address and the amount it gets.
Future<({String address, BigInt amount})> moveIntoVault(
  WidgetTester tester, {
  required QuantumVaultSource source,
  String? amount,
}) async {
  if (tester.any(find.byType(QuantumVaultEmptyView))) {
    await _tapLabelled(tester, 'Move funds in');
  } else {
    await _tapLabelled(tester, 'Move in', within: QuantumVaultView);
  }
  await pumpUntil(
    tester,
    () => tester.any(find.byType(QuantumVaultMoveInView)),
    description: 'Move in page',
  );
  final pool = source == QuantumVaultSource.shielded
      ? 'Shielded ·'
      : 'Transparent ·';
  final segment = find.descendant(
    of: find.byType(QuantumVaultMoveInView),
    matching: find.textContaining(pool),
  );
  await pumpUntil(tester, () => tester.any(segment), description: pool);
  await tester.tap(segment.first);
  await tester.pump(const Duration(milliseconds: 250));
  await e2eDemoDetail(
    tester,
    source == QuantumVaultSource.shielded
        ? 'Move from: Shielded'
        : 'Move from: Transparent',
  );
  final field = find.descendant(
    of: find.byType(QuantumVaultMoveInView),
    matching: find.byType(EditableText),
  );
  if (amount == null) {
    await _tapLabelled(tester, 'Max', within: QuantumVaultMoveInView);
    await pumpUntil(
      tester,
      () => tester.widget<EditableText>(field).controller.text.isNotEmpty,
      description: 'Max to fill in the amount',
      timeout: const Duration(minutes: 2),
    );
    await e2eDemoDetail(tester, 'Max fills in everything movable');
  } else {
    await tester.tap(field);
    await tester.enterText(field, amount);
    await tester.pump(const Duration(milliseconds: 250));
  }
  await _tapLabelled(tester, 'Continue', within: QuantumVaultMoveInView);
  await pumpUntil(
    tester,
    () => tester.any(find.byType(QuantumVaultBeforeMoveView)),
    description: 'Before you move',
    timeout: const Duration(minutes: 2),
  );
  await e2eDemoDetail(tester, 'The wallet explains vault funds are public');
  await tester.tap(find.text('I understand my funds will be public'));
  await tester.pump(const Duration(milliseconds: 250));
  await _tapLabelled(tester, 'Continue', within: QuantumVaultBeforeMoveView);
  await pumpUntil(
    tester,
    () => tester.any(find.byType(QuantumVaultReviewView)),
    description: 'Review move',
    timeout: const Duration(minutes: 3),
  );
  final args = tester
      .widget<QuantumVaultReviewRoute>(find.byType(QuantumVaultReviewRoute))
      .args;
  e2eLog(
    'review move ${args.amountZatoshi} fee ${args.feeZatoshi} '
    'pool ${args.fundingPool} to ${args.address}',
  );
  await e2eDemoDetail(tester, 'Review shows the move into the vault');
  await _tapLabelled(tester, 'Confirm & move', within: QuantumVaultReviewView);
  await _waitForMoveSent(tester);
  return (address: args.address, amount: args.amountZatoshi);
}

/// Moves everything in the vault back out to Shielded. Starts on the vault
/// page and ends on the status screen. Returns the move's txid.
Future<String> moveOutOfVault(
  WidgetTester tester, {
  required String accountUuid,
}) async {
  final before = await historyTxids(accountUuid);
  await _tapLabelled(tester, 'Move out', within: QuantumVaultView);
  await pumpUntil(
    tester,
    () => tester.any(find.byType(QuantumVaultMoveOutView)),
    description: 'Move out page',
  );
  await _tapLabelled(
    tester,
    'Confirm & move out',
    within: QuantumVaultMoveOutView,
    timeout: const Duration(minutes: 3),
  );
  await _waitForMoveSent(tester);
  return waitForNewTxid(tester, accountUuid, before, 'move out');
}

/// Waits for [accountUuid]'s Activity to list one transaction not in
/// [before] (see [historyTxids]), and returns its txid. [what] names it in
/// the log and on failure.
Future<String> waitForNewTxid(
  WidgetTester tester,
  String accountUuid,
  Set<String> before,
  String what,
) async {
  final deadline = DateTime.now().add(const Duration(minutes: 2));
  while (DateTime.now().isBefore(deadline)) {
    final added = (await historyTxids(accountUuid)).difference(before);
    if (added.isNotEmpty) {
      e2eLog('$what txid ${added.single}');
      return added.single;
    }
    await tester.pump(const Duration(milliseconds: 500));
    await Future<void>.delayed(const Duration(milliseconds: 500));
  }
  fail('Activity never listed the $what.');
}

/// Waits until the active account's spendable Shielded (Ironwood) balance
/// [matches], with nothing pending.
Future<void> waitForShieldedBalance(
  WidgetTester tester,
  bool Function(BigInt spendable) matches, {
  required String description,
  Duration timeout = const Duration(minutes: 5),
}) => pumpUntil(
  tester,
  () {
    final state = vaultSyncState(tester);
    return state != null &&
        state.ironwoodPendingBalance == BigInt.zero &&
        matches(state.displayIronwoodBalance);
  },
  description: description,
  timeout: timeout,
);
