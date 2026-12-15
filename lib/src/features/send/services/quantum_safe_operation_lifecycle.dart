import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

final quantumSafeOperationLifecycleProvider = Provider(
  (ref) => QuantumSafeOperationLifecycle(),
);

/// Account deletion/reset waits for discovery, secret use and accepted broadcasts.
class QuantumSafeOperationLifecycle {
  final Set<Completer<void>> _active = {};
  int _pauses = 0;

  Future<T> run<T>(Future<T> Function() operation) async {
    if (_pauses > 0) {
      throw StateError(
        'Quantum-Safe operations are paused for wallet changes.',
      );
    }
    final completion = Completer<void>();
    _active.add(completion);
    try {
      return await operation();
    } finally {
      _active.remove(completion);
      completion.complete();
    }
  }

  Future<void> quiesceAndDrain() async {
    _pauses++;
    while (_active.isNotEmpty) {
      await Future.wait(_active.map((c) => c.future).toList());
    }
  }

  void resume() {
    if (_pauses > 0) _pauses--;
  }
}
