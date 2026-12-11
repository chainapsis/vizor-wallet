// Quantum vault steps for the Bonsai vault scenarios: moving funds into the
// vault from Transparent or Shielded, and moving everything back out to
// Shielded. See bonsai_flow.dart for the driver and the shared wallet steps.
// A phone opens the vault's storage page instead of the desktop vault views,
// and its Move in moves everything in the chosen pool.
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/config/network_config.dart';
import 'package:zcash_wallet/src/core/storage/wallet_paths.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/quantum_safe_storage_screens.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/quantum_vault_flow.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/quantum_vault_screens.dart';
import 'package:zcash_wallet/src/features/send/screens/mobile/mobile_send_status_screen.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;

import 'bonsai_flow.dart';
import 'desktop_regtest_flow.dart';
import 'e2e_demo.dart';

/// Sync state read from the app root, so it works on any screen.
SyncState? vaultSyncState(WidgetTester tester) => ProviderScope.containerOf(
  tester.element(find.byType(WidgetsApp).first),
).read(syncProvider).value;

/// Opens the Quantum vault from the sidebar, or on a phone from Home's
/// Quantum-Safe breakdown.
Future<void> openQuantumVault(WidgetTester tester) async {
  if (bonsaiOnPhone) {
    if (!tester.any(
      find.byKey(const ValueKey('home_balance_breakdown_rows')),
    )) {
      await tapAppWidget(
        tester,
        const ValueKey('home_balance_breakdown_toggle'),
      );
    }
    await tapAppButton(
      tester,
      const ValueKey('home_quantum_safe_open_storage'),
    );
    await pumpUntil(
      tester,
      () => tester.any(find.byType(QuantumSafeStorageScreen)),
      description: 'Quantum vault',
      timeout: const Duration(minutes: 1),
    );
    return;
  }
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

/// Waits until the [AppButton] labelled [label] is enabled, looking only
/// inside [within] when given, and returns its finder.
Future<Finder> _enabledButton(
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
  return button();
}

/// Taps the [AppButton] labelled [label] once it is enabled, looking only
/// inside [within] when given.
Future<void> _tapLabelled(
  WidgetTester tester,
  String label, {
  Type? within,
  Duration timeout = const Duration(minutes: 2),
}) async {
  final target = (await _enabledButton(
    tester,
    label,
    within: within,
    timeout: timeout,
  )).first;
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
  final failed = find.byKey(
    const ValueKey(
      bonsaiOnPhone ? 'mobile_send_status_failed' : 'send_status_failed',
    ),
  );
  final sent = find.byKey(
    const ValueKey(
      bonsaiOnPhone ? 'mobile_send_status_succeeded' : 'send_status_completed',
    ),
  );
  await pumpUntil(
    tester,
    () {
      if (tester.any(failed)) fail('Move failed.');
      return tester.any(sent);
    },
    description: 'move to complete',
    timeout: const Duration(minutes: 5),
  );
  await e2eDemoDetail(tester, 'The status screen shows the move sent');
}

/// A phone's Move in from [source] and its Move out, from the storage page to
/// the status screen. Each moves everything in its pool. Returns what the
/// status screen sends: the destination address and the amount it gets.
Future<({String address, BigInt amount})> _movePhone(
  WidgetTester tester,
  String? source,
) async {
  await tapPhoneButton(tester, await openPhoneMoveReview(tester, source));
  await pumpUntil(
    tester,
    () => tester.any(find.byType(MobileSendStatusScreen)),
    description: 'move status screen',
    timeout: const Duration(minutes: 1),
  );
  final args = tester
      .widget<MobileSendStatusScreen>(find.byType(MobileSendStatusScreen))
      .args;
  e2eLog(
    'move ${args.amountZatoshi} fee ${args.feeZatoshi} '
    'pool ${args.fundingPool} to ${args.address}',
  );
  await _waitForMoveSent(tester);
  return (address: args.address, amount: args.amountZatoshi);
}

/// A phone's Move in from [source] (`transparent` or `ironwood`), or its Move
/// out when null, from the storage page to Review without confirming. Move in
/// from Transparent reviews on phone Send's review page, the others in a
/// dialog. Returns the key of Review's confirm button.
Future<ValueKey<String>> openPhoneMoveReview(
  WidgetTester tester,
  String? source,
) async {
  if (source == null) {
    await tapAppWidget(
      tester,
      const ValueKey('quantum_safe_storage_move_out_row'),
    );
  } else {
    await tapAppWidget(
      tester,
      tester.any(
            find.byKey(const ValueKey('quantum_safe_storage_move_in_button')),
          )
          ? const ValueKey('quantum_safe_storage_move_in_button')
          : const ValueKey('quantum_safe_storage_move_in_row'),
    );
    await pumpUntil(
      tester,
      () => tester.any(find.byType(QuantumSafeMoveInScreen)),
      description: 'Move in page',
    );
  }
  if (source == 'transparent') {
    await e2eDemoDetail(tester, 'Move in takes everything in Transparent');
    await tapPhoneButton(
      tester,
      const ValueKey('quantum_safe_move_in_continue'),
    );
    await pumpUntil(
      tester,
      () => tester.any(find.byType(QuantumSafeBeforeMoveScreen)),
      description: 'Before you move',
      timeout: const Duration(minutes: 2),
    );
    await e2eDemoDetail(tester, 'The wallet explains vault funds are public');
    await tapAppWidget(
      tester,
      const ValueKey('quantum_safe_before_understand'),
    );
    await tapPhoneButton(
      tester,
      const ValueKey('quantum_safe_before_continue'),
    );
    await pumpUntil(
      tester,
      () => tester.any(find.byKey(const ValueKey('mobile_send_confirm'))),
      description: 'Review move',
      timeout: const Duration(minutes: 3),
    );
    await e2eDemoDetail(tester, 'Review shows the move into the vault');
    return const ValueKey('mobile_send_confirm');
  } else {
    if (source == 'ironwood') {
      await tapAppWidget(
        tester,
        const ValueKey('quantum_safe_move_in_shielded'),
      );
    }
    // Move out and Move in from Shielded review in a dialog.
    await pumpUntil(
      tester,
      () => tester.any(find.byKey(const ValueKey('send_confirm_button'))),
      description: 'Review move',
      timeout: const Duration(minutes: 3),
    );
    await e2eDemoDetail(
      tester,
      source == null
          ? 'Review shows everything moving out to Shielded'
          : 'Review shows everything in Shielded moving into the vault',
    );
    return const ValueKey('send_confirm_button');
  }
}

/// Moves funds from [source] into the vault: [amount] (a decimal ZEC string),
/// or Max when null. A phone always moves everything, so [amount] must be null
/// there. Starts on the vault page and ends on the status screen. Returns what
/// Review proposed: the vault address and the amount it gets.
Future<({String address, BigInt amount})> moveIntoVault(
  WidgetTester tester, {
  required QuantumVaultSource source,
  String? amount,
}) async {
  if (bonsaiOnPhone) {
    expect(amount, isNull, reason: 'a phone moves everything in a pool');
    return _movePhone(
      tester,
      source == QuantumVaultSource.shielded ? 'ironwood' : 'transparent',
    );
  }
  final review = await openMoveInReview(tester, source: source, amount: amount);
  await _tapLabelled(tester, 'Confirm & move', within: QuantumVaultReviewView);
  await _waitForMoveSent(tester);
  return review;
}

/// Desktop only: fills in Move in from [source] as [moveIntoVault] does and
/// stops on Review without confirming. Returns what Review proposes.
Future<({String address, BigInt amount})> openMoveInReview(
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
  return (address: args.address, amount: args.amountZatoshi);
}

/// Desktop only: leaves Move in's Review with Cancel, then Before you move
/// with Back, ending on the amount page.
Future<void> backOutOfMoveIn(WidgetTester tester) async {
  await _tapLabelled(tester, 'Cancel', within: QuantumVaultReviewView);
  // Routes under the top one stay in the tree, so wait for Review to go.
  await pumpUntil(
    tester,
    () =>
        !tester.any(find.byType(QuantumVaultReviewView)) &&
        tester.any(find.byType(QuantumVaultBeforeMoveView)),
    description: 'Before you move after cancelling Review',
    timeout: const Duration(minutes: 1),
  );
  await _tapLabelled(tester, 'Back', within: QuantumVaultBeforeMoveView);
  await pumpUntil(
    tester,
    () =>
        !tester.any(find.byType(QuantumVaultBeforeMoveView)) &&
        tester.any(find.byType(QuantumVaultMoveInView)),
    description: 'Move in page after Back',
    timeout: const Duration(minutes: 1),
  );
}

/// Moves everything in the vault back out to Shielded. Starts on the vault
/// page and ends on the status screen. Returns the move's txid.
Future<String> moveOutOfVault(
  WidgetTester tester, {
  required String accountUuid,
}) async {
  final before = await historyTxids(accountUuid);
  if (bonsaiOnPhone) {
    await _movePhone(tester, null);
    return waitForNewTxid(tester, accountUuid, before, 'move out');
  }
  await openMoveOut(tester);
  await _tapLabelled(
    tester,
    'Confirm & move out',
    within: QuantumVaultMoveOutView,
  );
  await _waitForMoveSent(tester);
  return waitForNewTxid(tester, accountUuid, before, 'move out');
}

/// Desktop only: opens Move out from the vault page and waits until it can be
/// confirmed, without confirming.
Future<void> openMoveOut(WidgetTester tester) async {
  await _tapLabelled(tester, 'Move out', within: QuantumVaultView);
  await pumpUntil(
    tester,
    () => tester.any(find.byType(QuantumVaultMoveOutView)),
    description: 'Move out page',
  );
  // It shows "Preparing the move…" until the move is ready.
  await _enabledButton(
    tester,
    'Confirm & move out',
    within: QuantumVaultMoveOutView,
    timeout: const Duration(minutes: 3),
  );
  await e2eDemoDetail(tester, 'Move out is ready to confirm');
}

/// Desktop only: leaves Move out with Cancel, back to the vault page.
Future<void> cancelMoveOut(WidgetTester tester) async {
  await _tapLabelled(tester, 'Cancel', within: QuantumVaultMoveOutView);
  await pumpUntil(
    tester,
    () =>
        !tester.any(find.byType(QuantumVaultMoveOutView)) &&
        tester.any(find.byType(QuantumVaultView)),
    description: 'vault page after cancelling Move out',
    timeout: const Duration(minutes: 1),
  );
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
