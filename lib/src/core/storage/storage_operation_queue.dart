import 'dart:async';

/// Serializes calls to one store. A failed operation still releases its slot.
/// Each owner has its own queue so a mutation can call the Linux plugin.
final class StorageOperationQueue {
  Future<void>? _tail;

  /// A snapshot of all operations accepted so far, or null when idle.
  Future<void>? get pendingCompletion => _tail;

  Future<T> run<T>(Future<T> Function() action) {
    // A completed Future schedules callbacks in its original zone. Release it
    // when the queue drains so the next caller can use its own event loop.
    final previous = _tail ?? Future<void>.value();
    final done = Completer<void>();
    _tail = done.future;
    return previous.then((_) => action()).whenComplete(() {
      if (identical(_tail, done.future)) _tail = null;
      done.complete();
    });
  }
}
