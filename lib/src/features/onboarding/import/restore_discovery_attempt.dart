import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../rust/api/restore.dart' as rust_restore;

class RestoreDiscoveryException implements Exception {
  const RestoreDiscoveryException(
    this.failure, {
    this.primaryAccountAlreadyExists = false,
  });
  final bool primaryAccountAlreadyExists;
  final rust_restore.RestoreDiscoveryFailure failure;
}

class RestoreNoAdditionalAccountsException extends RestoreDiscoveryException {
  const RestoreNoAdditionalAccountsException()
    : super(
        rust_restore.RestoreDiscoveryFailure.local,
        primaryAccountAlreadyExists: true,
      );
}

/// One monotonic budget starts before endpoint preparation and survives
/// fallback. A private lookup that starts inside it brings its own, longer
/// deadline, which the native attempt reports through [_status].
class RestoreDiscoveryAttempt {
  RestoreDiscoveryAttempt({required bool tor})
    : this.withToken(
        rust_restore.beginRestoreDiscovery(tor: tor),
        Duration(seconds: tor ? 60 : 30),
        (id) => rust_restore.cancelRestoreDiscovery(attemptId: id),
        status: (id) => rust_restore.restoreDiscoveryStatus(attemptId: id),
      );

  RestoreDiscoveryAttempt.withToken(
    this.id,
    this.budget,
    this._release, {
    rust_restore.RestoreDiscoveryStatus? Function(BigInt id)? status,
  }) : _status = status;
  final BigInt id;

  /// How long a connection that cannot be made may take. A wait that outlasts
  /// it is a lookup in progress, which the user may skip.
  final Duration budget;
  final void Function(BigInt) _release;
  final rust_restore.RestoreDiscoveryStatus? Function(BigInt id)? _status;
  final Stopwatch _clock = Stopwatch()..start();
  final Completer<void> _cancelled = Completer<void>();
  bool _closed = false;
  rust_restore.RestoreDiscoveryFailure _closedFailure =
      rust_restore.RestoreDiscoveryFailure.cancelled;
  final _onClose = <void Function()>{};
  void Function() onClose(void Function() callback) {
    if (_closed) {
      callback();
      return () {};
    }
    _onClose.add(callback);
    return () => _onClose.remove(callback);
  }

  Duration get remaining {
    final own = budget - _clock.elapsed;
    final native = _closed ? null : _status?.call(id);
    if (native == null) return own;
    final extended = Duration(milliseconds: native.remainingMs.toInt());
    return extended > own ? extended : own;
  }

  /// Whether the wallet already holds this phrase's first account; `null`
  /// until the native attempt has checked.
  bool? get primaryAccountAlreadyExists =>
      _closed ? null : _status?.call(id)?.primaryAccountAlreadyExists;

  void check() {
    if (_closed) {
      throw RestoreDiscoveryException(_closedFailure);
    }
    if (remaining <= Duration.zero) {
      throw const RestoreDiscoveryException(
        rust_restore.RestoreDiscoveryFailure.timedOut,
      );
    }
  }

  Future<T> run<T>(Future<T> Function() action) async {
    check();
    final result = Completer<T>();
    Timer? timer;
    void arm() {
      timer = Timer(remaining, () {
        if (result.isCompleted) return;
        if (!_closed && remaining > Duration.zero) {
          // A private lookup moved the deadline while this waited.
          arm();
          return;
        }
        // Read before closing: a closed attempt no longer reports it.
        final primaryExists = primaryAccountAlreadyExists ?? false;
        close(failure: rust_restore.RestoreDiscoveryFailure.timedOut);
        result.completeError(
          RestoreDiscoveryException(
            rust_restore.RestoreDiscoveryFailure.timedOut,
            primaryAccountAlreadyExists: primaryExists,
          ),
          StackTrace.current,
        );
      });
    }

    arm();
    unawaited(
      Future.any<T>([
        Future<T>.sync(action),
        _cancelled.future.then<T>(
          (_) => throw const RestoreDiscoveryException(
            rust_restore.RestoreDiscoveryFailure.cancelled,
          ),
        ),
      ]).then<void>(
        (value) {
          if (!result.isCompleted) result.complete(value);
        },
        onError: (Object error, StackTrace stack) {
          if (!result.isCompleted) result.completeError(error, stack);
        },
      ),
    );
    try {
      return await result.future;
    } on TimeoutException {
      // An inner endpoint probe's shorter budget is a connectivity failure.
      check();
      throw const RestoreDiscoveryException(
        rust_restore.RestoreDiscoveryFailure.connection,
      );
    } finally {
      timer?.cancel();
    }
  }

  void cancel() {
    if (_closed) return;
    _cancelled.complete();
    close();
  }

  void close({rust_restore.RestoreDiscoveryFailure? failure}) {
    if (_closed) return;
    _closed = true;
    if (failure != null) _closedFailure = failure;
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
