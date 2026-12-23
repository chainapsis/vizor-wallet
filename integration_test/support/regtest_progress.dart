import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;

/// Only fixed step names and elapsed times may be emitted to the suite report.
enum RegtestStep {
  runtimeSetup,
  walletCleanup,
  appBootstrap,
  firstImport,
  initialBalance,
  openAddAccount,
  additionalImport,
  prepareSend,
  send,
  pendingReceipt,
  minePayment,
  confirmedReceipt,
  fundRefund,
  refundReady,
  shield,
  confirmShield,
}

/// Measures consecutive, non-overlapping intervals in one scenario or helper.
class RegtestStepTimer {
  RegtestStepTimer() : _clock = Stopwatch()..start();

  final Stopwatch _clock;

  void finish(RegtestStep step) {
    final ms = _clock.elapsedMilliseconds;
    debugPrintSynchronously(
      '[regtest-timing] step=${step.name} elapsed_ms=$ms',
    );
    _clock.reset();
  }
}

/// A timeout ends the wait but cannot cancel a pump or Rust read. Callers
/// must propagate it without retrying. Do not log the request or result.
Future<T> observeRegtestStep<T>(
  String operation,
  Future<T> pending, {
  Duration? timeout,
}) async {
  final elapsed = Stopwatch()..start();
  final timer = Timer.periodic(const Duration(seconds: 30), (_) {
    debugPrintSynchronously(
      '[regtest-wait] operation=$operation pending_s=${elapsed.elapsed.inSeconds}',
    );
  });
  try {
    if (timeout == null) return await pending;
    return await pending.timeout(
      timeout,
      onTimeout: () {
        debugPrintSynchronously(
          '[regtest-wait] operation=$operation timed out',
        );
        throw TimeoutException(
          'Regtest deadline exceeded during $operation',
          timeout,
        );
      },
    );
  } finally {
    timer.cancel();
    if (timer.tick > 0) {
      debugPrintSynchronously(
        '[regtest-wait] operation=$operation ended_s=${elapsed.elapsed.inSeconds}',
      );
    }
  }
}

Future<void> pumpRegtestFrame(WidgetTester tester, {Duration? timeout}) =>
    observeRegtestStep(
      'pump',
      tester.pump(const Duration(milliseconds: 100)),
      timeout: timeout,
    );

Future<List<rust_sync.TransactionInfo>> readRegtestHistory({
  required String dbPath,
  required String network,
  required String accountUuid,
  required int limit,
  Duration? timeout,
}) => observeRegtestStep(
  'getTransactionHistory',
  rust_sync.getTransactionHistory(
    dbPath: dbPath,
    network: network,
    accountUuid: accountUuid,
    limit: limit,
  ),
  timeout: timeout,
);
