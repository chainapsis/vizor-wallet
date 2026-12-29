import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'regtest_rpc_client.dart';

/// A deposit can be mined after the wallet's UTXO lookup but before the
/// current scan completes. Keep producing blocks while waiting for the UI so
/// normal tip polling can start the next sync. Stop before testing pending
/// transactions, which need explicit control over confirmation.
Future<void> waitForConfirmedTransparentBalance(
  WidgetTester tester, {
  required RegtestRpcClient rpc,
  required String expected,
  required Duration timeout,
}) async {
  const blockInterval = Duration(seconds: 25);
  final clock = tester.binding.clock.stopwatch()..start();
  var nextBlock = blockInterval;
  final balance = find.byWidgetPredicate(
    (widget) =>
        widget is Text &&
        widget.key == const ValueKey('home_transparent_balance_text') &&
        widget.data == expected,
  );

  while (clock.elapsed < timeout) {
    if (tester.any(balance)) {
      rpc.log?.call('transparent balance matched: $expected');
      return;
    }

    if (clock.elapsed >= nextBlock) {
      rpc.log?.call('waiting for transparent deposit, advancing the chain');
      await rpc.mineViaDriver(1);
      // The driver waits for lightwalletd. Never mine a burst to catch up.
      nextBlock = clock.elapsed + blockInterval;
    }
    await tester.pump(const Duration(milliseconds: 200));
  }
  fail('Timed out waiting for transparent balance to show $expected.');
}

/// Advance the tip once if the TEX refund is missing. Poll the wallet between
/// blocks so a completed sync can unblock shielding immediately.
Future<void> waitForTexReturnedFunds(
  WidgetTester tester, {
  required RegtestRpcClient rpc,
  required Future<bool> Function() canShield,
}) async {
  const pollInterval = Duration(milliseconds: 500);
  const blockInterval = Duration(seconds: 12);
  const maxBlocks = 12;
  final clock = tester.binding.clock.stopwatch()..start();
  var nextBlock = Duration.zero;
  var blocks = 0;

  while (!await canShield()) {
    if (clock.elapsed >= nextBlock) {
      if (blocks == maxBlocks) {
        fail(
          'Returned TEX funds were not detected after $blocks extra blocks.',
        );
      }
      await rpc.mine(1);
      blocks++;
      nextBlock = clock.elapsed + blockInterval;
    }
    await Future<void>.delayed(pollInterval);
  }
  rpc.log?.call(
    'returned funds visible after $blocks extra block(s) '
    'in ${clock.elapsedMilliseconds}ms',
  );
}
