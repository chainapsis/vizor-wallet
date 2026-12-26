import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/voting/voting_message.dart';

/// Marker for a vote submission that is using account state in this process.
///
/// Wallet mutations such as account deletion and reset must not run while a
/// guarded submission is active, because those mutations can remove the DB,
/// hotkeys, or Rust session state the submission still depends on.
@immutable
class VotingSubmissionGuard {
  const VotingSubmissionGuard({
    required this.token,
    required this.accountUuid,
    required this.roundId,
  });

  final int token;
  final String accountUuid;
  final String roundId;

  /// Why destructive wallet changes are blocked while this guard is held.
  VotingMessage get message =>
      const VotingNotice(VotingNoticeKind.submissionInProgress);
}

/// Thrown when a wallet mutation cannot run during vote submission.
class VotingSubmissionInProgressException
    implements Exception, VotingMessageSource {
  const VotingSubmissionInProgressException(this.guard);

  final VotingSubmissionGuard guard;

  @override
  VotingMessage get votingMessage => guard.message;

  @override
  String toString() =>
      'VotingSubmissionInProgressException(token: ${guard.token})';
}

/// Tracks active vote submissions that should block destructive wallet changes.
///
/// The guard is intentionally held only in memory. It protects active app work,
/// not persisted recovery state.
class VotingSubmissionGuardNotifier
    extends Notifier<List<VotingSubmissionGuard>> {
  int _nextToken = 0;
  final _databaseReleases = <int, VoidCallback>{};

  @override
  List<VotingSubmissionGuard> build() {
    ref.onDispose(() {
      for (final release in _databaseReleases.values) {
        _closeDatabase(release);
      }
      _databaseReleases.clear();
    });
    return const [];
  }

  // A bridge cleanup failure must not strand an account guard or prevent
  // disposal of the remaining independent database references.
  void _closeDatabase(VoidCallback close) {
    try {
      close();
    } catch (_) {
      debugPrint('Voting database reference could not be released.');
    }
  }

  /// Keep the connection alive across the short sessions and standalone
  /// plan reads in one submission. Each guard owns its own reference.
  void retainDatabase({
    required String accountUuid,
    required String roundId,
    required VoidCallback Function() retain,
  }) {
    for (final guard in state) {
      if (guard.accountUuid == accountUuid && guard.roundId == roundId) {
        try {
          _databaseReleases.putIfAbsent(guard.token, retain);
        } catch (_) {
          // The open session owns its connection. A later session can retry.
          debugPrint(
            'Voting database reference unavailable. Continuing without reuse.',
          );
        }
      }
    }
  }

  /// Registers a guarded submission for an account/round pair.
  ///
  /// Every acquisition gets its own release token, even for the same
  /// account/round pair, so nested or overlapping callers keep destructive
  /// wallet changes blocked until the last caller releases its token.
  VotingSubmissionGuard acquire({
    required String accountUuid,
    required String roundId,
  }) {
    final guard = VotingSubmissionGuard(
      token: _nextToken++,
      accountUuid: accountUuid,
      roundId: roundId,
    );
    state = [...state, guard];
    return guard;
  }

  /// Releases a previously acquired guard.
  ///
  /// Release is idempotent so cleanup paths can call it from `finally` blocks
  /// without first checking provider state.
  void release(VotingSubmissionGuard guard) {
    // Close before observers can see that wallet mutations are allowed.
    final close = _databaseReleases.remove(guard.token);
    if (close != null) _closeDatabase(close);
    state = [
      for (final activeGuard in state)
        if (activeGuard.token != guard.token) activeGuard,
    ];
  }

  /// Finds an active guard for one account/round pair.
  VotingSubmissionGuard? guardFor({
    required String accountUuid,
    required String roundId,
  }) {
    for (final guard in state) {
      if (guard.accountUuid == accountUuid && guard.roundId == roundId) {
        return guard;
      }
    }
    return null;
  }

  /// Finds any active guard for an account.
  VotingSubmissionGuard? guardForAccount(String accountUuid) {
    for (final guard in state) {
      if (guard.accountUuid == accountUuid) return guard;
    }
    return null;
  }

  /// Returns whether an account/round pair is currently guarded.
  bool isGuarded({required String accountUuid, required String roundId}) {
    return guardFor(accountUuid: accountUuid, roundId: roundId) != null;
  }

  /// Blocks destructive wallet mutations while any submission is active.
  void throwIfActive() {
    if (state.isEmpty) return;
    throw VotingSubmissionInProgressException(state.first);
  }
}

/// App-wide registry of in-flight voting submissions.
final votingSubmissionGuardProvider =
    NotifierProvider<
      VotingSubmissionGuardNotifier,
      List<VotingSubmissionGuard>
    >(VotingSubmissionGuardNotifier.new);
