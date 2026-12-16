/// A block arriving during PQ discovery/planning is recoverable after sync.
bool isQuantumSafeTipRace(Object error) {
  final text = error.toString();
  return text.contains('wallet and address index are at different tips') ||
      text.contains(
        'Sync Quantum-Safe funds before sending',
      ) || // l10n-ignore: native protocol error
      text.contains(
        'Sync Post-quantum funds before sending',
      ) || // l10n-ignore: native protocol error
      text.contains('Quantum-Safe node and indexed wallet tips differ') ||
      text.contains('chain changed during discovery') ||
      text.contains('wallet scan changed during discovery') ||
      text.contains('wallet and index disagree on the current block') ||
      text.contains('chain changed during receiver history read') ||
      text.contains('the chain or the wallet changed during the operation');
}

Future<T> retryAfterQuantumSafeTipRace<T>(
  Future<T> Function() step, {
  required Future<void> Function() catchUp,
  Future<void> Function()? beforeRetry,
  bool Function()? canRetry,
  bool Function(Object) retryStep = isQuantumSafeTipRace,
  bool catchUpFirst = false,
  int attempts = 3,
}) async {
  for (var attempt = 1; ; attempt++) {
    if (attempt > 1 || catchUpFirst) {
      await beforeRetry?.call();
      try {
        // Another block can arrive during discovery. Count that against the
        // same budget without running the operation on a stale index.
        await catchUp();
      } catch (error) {
        if (attempt >= attempts || !isQuantumSafeTipRace(error)) rethrow;
        continue;
      }
      await beforeRetry?.call();
    }
    try {
      return await step();
    } catch (error) {
      if (attempt >= attempts ||
          !(canRetry?.call() ?? true) ||
          !retryStep(error)) {
        rethrow;
      }
    }
  }
}
