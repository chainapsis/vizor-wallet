import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../rust/api/sync.dart' as rust_sync;

final quantumSafeOperationLifecycleProvider = Provider(
  (ref) => QuantumSafeOperationLifecycle(
    pauseDiscovery: (paused) =>
        rust_sync.pausePrivatePostQuantumDiscovery(paused: paused),
  ),
);

/// Account deletion/reset waits for discovery, secret use and accepted broadcasts.
/// Private discovery can take a minute, so a drain stops it instead.
class QuantumSafeOperationLifecycle {
  QuantumSafeOperationLifecycle({this.pauseDiscovery});

  final void Function(bool paused)? pauseDiscovery;
  bool _discoveryPaused = false;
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
    // Nothing new starts while paused, so an idle drain has nothing to stop.
    if (_active.isNotEmpty && !_discoveryPaused) {
      _discoveryPaused = true;
      pauseDiscovery?.call(true);
    }
    while (_active.isNotEmpty) {
      await Future.wait(_active.map((c) => c.future).toList());
    }
  }

  void resume() {
    if (_pauses > 0) _pauses--;
    if (_pauses == 0 && _discoveryPaused) {
      _discoveryPaused = false;
      pauseDiscovery?.call(false);
    }
  }
}
