import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/sync_provider.dart';
import '../send/services/send_flow.dart';

/// Survives a Vault route being removed by sidebar navigation. A failed release
/// stays owned here until a later Vault attempt confirms release and refresh.
final quantumVaultProposalCleanupProvider = Provider(
  (_) => QuantumVaultProposalCleanup(),
);

class QuantumVaultProposalCleanup {
  final _pending = <(String, BigInt), _PendingRelease>{};
  final _creators = <String, Set<Completer<void>>>{};

  /// The caller drains earlier work first. Keep this lease through publication
  /// or late-result cleanup so route removal cannot hide a native reservation.
  Future<void> trackCreation(
    String account,
    Future<void> Function() create,
  ) async {
    final done = Completer<void>();
    final creators = _creators.putIfAbsent(account, () => {});
    creators.add(done);
    try {
      await create();
    } finally {
      creators.remove(done);
      if (creators.isEmpty) _creators.remove(account);
      done.complete();
    }
  }

  Future<bool> release(SendReviewArgs args, SyncNotifier sync) {
    final key = (args.sendFlowId, args.proposalId);
    final pending = _pending.putIfAbsent(
      key,
      () => _PendingRelease(
        args.proposalAccountUuid,
        () => discardSendProposal(
          proposalId: args.proposalId,
          sendFlowId: args.sendFlowId,
          logContext: 'QuantumVault(review left)',
          syncNotifier: sync,
          accountUuid: args.proposalAccountUuid,
        ),
      ),
    );
    return _release(key, pending);
  }

  Future<bool> _release((String, BigInt) key, _PendingRelease pending) =>
      pending.inFlight ??= () async {
        try {
          final released = await pending.operation();
          if (released) _pending.remove(key);
          return released;
        } finally {
          pending.inFlight = null;
        }
      }();

  /// Never authorize a replacement from a false result, even if only the
  /// balance refresh failed after Rust released the inputs.
  Future<bool> reconcileAccount(String account) async {
    while (true) {
      final creators = _creators[account]?.toList() ?? [];
      if (creators.isNotEmpty) {
        await Future.wait(creators.map((done) => done.future));
        continue;
      }
      final entries = _pending.entries
          .where((entry) => entry.value.account == account)
          .toList();
      if (entries.isEmpty) return true;
      for (final entry in entries) {
        if (!await _release(entry.key, entry.value)) return false;
      }
    }
  }
}

class _PendingRelease {
  _PendingRelease(this.account, this.operation);

  final String account;
  final Future<bool> Function() operation;
  Future<bool>? inFlight;
}
