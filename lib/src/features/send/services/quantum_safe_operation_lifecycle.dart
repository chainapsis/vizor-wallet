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
  int _discoveryStops = 0;
  bool _drainStopsDiscovery = false;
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
    if (_active.isNotEmpty && !_drainStopsDiscovery) {
      _drainStopsDiscovery = true;
      stopDiscovery();
    }
    while (_active.isNotEmpty) {
      await Future.wait(_active.map((c) => c.future).toList());
    }
  }

  void resume() {
    if (_pauses > 0) _pauses--;
    if (_pauses == 0 && _drainStopsDiscovery) {
      _drainStopsDiscovery = false;
      allowDiscovery();
    }
  }

  /// Stops private discovery, and any that starts, until [allowDiscovery].
  /// Unlike a drain it neither waits for other accepted work, such as a
  /// broadcast, nor refuses new work.
  void stopDiscovery() {
    if (_discoveryStops++ == 0) pauseDiscovery?.call(true);
  }

  void allowDiscovery() {
    if (--_discoveryStops == 0) pauseDiscovery?.call(false);
  }
}
