import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'ledger_device_request.dart';

enum LedgerReceiveStep { approving, preparing }

typedef LedgerReceiveProgress = ({String accountUuid, LedgerReceiveStep step});

final ledgerReceiveProgressProvider =
    NotifierProvider<LedgerReceiveController, LedgerReceiveProgress?>(
      LedgerReceiveController.new,
    );

/// The explicit Receive action owns the modal through the final address read.
/// Like LedgerConnectionScope, only work spawned by this operation can report
/// progress. Background discovery and payment requests never open this modal.
class LedgerReceiveController extends Notifier<LedgerReceiveProgress?> {
  static final _key = Object();
  Object? _owner;

  @override
  LedgerReceiveProgress? build() {
    final requests = ref.watch(ledgerDeviceRequestsProvider);
    void cancel() {
      if (_owner == null) return;
      _owner = null;
      // Device requests also cancel from provider disposal callbacks.
      scheduleMicrotask(() {
        if (ref.mounted && _owner == null) state = null;
      });
    }

    requests.addCancellationListener(cancel);
    ref.onDispose(() => requests.removeCancellationListener(cancel));
    return null;
  }

  static void Function(LedgerReceiveStep)? reporter(String accountUuid) =>
      Zone.current[(_key, accountUuid)] as void Function(LedgerReceiveStep)?;

  Future<T> run<T>(String accountUuid, Future<T> Function() action) async {
    final owner = Object();
    _owner = owner;
    state = null;
    void report(LedgerReceiveStep step) {
      if (ref.mounted && identical(_owner, owner) && state?.step != step) {
        state = (accountUuid: accountUuid, step: step);
      }
    }

    try {
      return await runZoned(action, zoneValues: {(_key, accountUuid): report});
    } finally {
      if (ref.mounted && identical(_owner, owner)) {
        _owner = null;
        state = null;
      }
    }
  }
}
