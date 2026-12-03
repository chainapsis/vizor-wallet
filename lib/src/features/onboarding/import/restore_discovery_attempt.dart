import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../rust/api/restore.dart' as rust_restore;

class RestoreDiscoveryException implements Exception {
  const RestoreDiscoveryException(this.failure);
  final rust_restore.RestoreDiscoveryFailure failure;
}

/// One monotonic budget starts before endpoint preparation and survives fallback.
class RestoreDiscoveryAttempt {
  RestoreDiscoveryAttempt({required bool tor})
    : this.withToken(
        rust_restore.beginRestoreDiscovery(tor: tor),
        Duration(seconds: tor ? 60 : 30),
        (id) => rust_restore.cancelRestoreDiscovery(attemptId: id),
      );

  RestoreDiscoveryAttempt.withToken(this.id, this.budget, this._release);
  final BigInt id;
  final Duration budget;
  final void Function(BigInt) _release;
  final Stopwatch _clock = Stopwatch()..start();
  final Completer<void> _cancelled = Completer<void>();
  bool _closed = false;
  final _onClose = <void Function()>{};
  void Function() onClose(void Function() callback) {
    if (_closed) {
      callback();
      return () {};
    }
    _onClose.add(callback);
    return () => _onClose.remove(callback);
  }

  Duration get remaining => budget - _clock.elapsed;

  void check() {
    if (_closed) {
      throw const RestoreDiscoveryException(
        rust_restore.RestoreDiscoveryFailure.cancelled,
      );
    }
    if (remaining <= Duration.zero) {
      throw const RestoreDiscoveryException(
        rust_restore.RestoreDiscoveryFailure.timedOut,
      );
    }
  }

  Future<T> run<T>(Future<T> Function() action) async {
    check();
    try {
      return await Future.any<T>([
        action(),
        _cancelled.future.then<T>(
          (_) => throw const RestoreDiscoveryException(
            rust_restore.RestoreDiscoveryFailure.cancelled,
          ),
        ),
      ]).timeout(remaining);
    } on TimeoutException {
      close();
      throw const RestoreDiscoveryException(
        rust_restore.RestoreDiscoveryFailure.timedOut,
      );
    }
  }

  void cancel() {
    if (_closed) return;
    _cancelled.complete();
    close();
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _release(id);
    for (final callback in _onClose.toList()) {
      callback();
    }
    _onClose.clear();
  }
}

final restoreDiscoveryAttemptFactoryProvider =
    Provider<RestoreDiscoveryAttempt Function(bool tor)>(
      (ref) =>
          (tor) => RestoreDiscoveryAttempt(tor: tor),
    );
