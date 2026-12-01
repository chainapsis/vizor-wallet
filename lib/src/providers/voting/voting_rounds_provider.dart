import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/voting/voting_flow_models.dart';
import '../../features/voting/voting_resume_plan.dart';
import '../../rust/third_party/zcash_voting/wire.dart' as rust_voting;
import '../../services/voting/voting_api_client.dart';
import '../../services/voting/resolved_voting_config_extensions.dart';
import '../../services/voting/voting_models.dart';
import '../../services/voting/voting_rust_exception.dart';
import 'voting_config_provider.dart';
import 'voting_home_cache_provider.dart';
import 'voting_share_tracking_registry_provider.dart';
import 'voting_config_source_provider.dart';
import 'voting_round_visibility_provider.dart';
import 'voting_service_providers.dart';
import 'voting_state.dart';

const kVotingPollListRecentRefreshWindow = Duration(seconds: 10);
DateTime? _lastVotingPollListRefreshAt;

class VotingPollListRefreshRequestNotifier extends Notifier<int> {
  @override
  int build() => 0;

  void request() {
    state++;
  }
}

final votingPollListRefreshRequestProvider =
    NotifierProvider<VotingPollListRefreshRequestNotifier, int>(
      VotingPollListRefreshRequestNotifier.new,
    );

bool wasVotingPollListRecentlyRefreshed() {
  final refreshedAt = _lastVotingPollListRefreshAt;
  if (refreshedAt == null) return false;
  return DateTime.now().difference(refreshedAt) <=
      kVotingPollListRecentRefreshWindow;
}

void markVotingPollListRecentlyRefreshed() {
  _lastVotingPollListRefreshAt = DateTime.now();
}

@visibleForTesting
void resetVotingPollListRecentRefreshForTests() {
  _lastVotingPollListRefreshAt = null;
}

/// Refreshes the dynamic voting config and then reloads the poll list.
///
/// Call this before returning to the poll menu after completing voting work so
/// row statuses are current before `/voting` becomes visible.
Future<void> refreshVotingPollList({
  required VotingConfigNotifier config,
  required VotingRoundsNotifier Function() readRounds,
  bool Function()? shouldReload,
}) async {
  await config.refresh();
  if (shouldReload != null && !shouldReload()) return;
  await readRounds().reload();
  markVotingPollListRecentlyRefreshed();
}

/// Provides poll-list rows with explicit, route-driven reloads.
class VotingRoundsNotifier extends AsyncNotifier<List<VotingRoundView>> {
  Future<void>? _reloadFuture;
  bool _reloadQueued = false;

  @override
  Future<List<VotingRoundView>> build() async {
    ref.watch(votingActiveAccountUuidProvider);
    final showTestRounds = await ref.watch(showTestVotingRoundsProvider.future);
    return _load(showTestRounds: showTestRounds);
  }

  Future<void> reload() async {
    final inFlight = _reloadFuture;
    if (inFlight != null) {
      _reloadQueued = true;
      return inFlight;
    }

    final run = () async {
      // AsyncValue.guard captures load failures into AsyncError state, so reload
      // completion only signals that refresh work is done (not that it succeeded).
      do {
        _reloadQueued = false;
        state = const AsyncLoading<List<VotingRoundView>>();
        state = await AsyncValue.guard(() async {
          final showTestRounds = await ref.read(
            showTestVotingRoundsProvider.future,
          );
          return _load(showTestRounds: showTestRounds);
        });
      } while (_reloadQueued);
    }();
    _reloadFuture = run;
    try {
      await run;
    } finally {
      _reloadFuture = null;
    }
  }

  Future<List<VotingRoundView>> _load({required bool showTestRounds}) async {
    final release = ref
        .read(votingShareTrackingRegistryProvider)
        .beginBackgroundWork();
    if (release == null) return const [];
    try {
      return await _loadWithCache(showTestRounds: showTestRounds);
    } finally {
      release();
    }
  }

  Future<List<VotingRoundView>> _loadWithCache({
    required bool showTestRounds,
  }) async {
    final source = (await ref.read(
      votingConfigSourceProvider.future,
    )).sourceUrl;
    final network = ref.read(votingRpcEndpointConfigProvider).networkName;
    final config = await ref.read(votingConfigProvider.future);
    final api = ref.read(votingApiClientProvider(config.apiServers));
    final checkedAt = ref.read(votingHomeClockProvider)();
    final rounds = await api.listRounds();
    final authenticatedRoundIds = config.authenticatedRounds
        .map((round) => round.roundId)
        .toSet();
    final authenticatedRounds = rounds
        .where((round) => authenticatedRoundIds.contains(round.roundId))
        .toList(growable: false);
    if (authenticatedRounds.length != rounds.length) {
      debugPrint(
        '[zcash] Voting: filtered rounds '
        '(unauthenticated) '
        'shown=${authenticatedRounds.length} total=${rounds.length}',
      );
    }
    if (ref.mounted &&
        ref.read(votingConfigSourceProvider).value?.sourceUrl == source &&
        identical(ref.read(votingConfigProvider).value, config) &&
        ref.read(votingConfigRefreshFailureProvider) == null) {
      await ref
          .read(votingHomeCacheProvider.notifier)
          .recordList(
            votingHomeListKey(network, source),
            VotingHomeRoundList(
              checkedAt: checkedAt,
              fingerprint: config.sourceFingerprint,
              rounds: authenticatedRounds,
            ),
          );
    }
    final visibleRounds = showTestRounds
        ? authenticatedRounds
        : authenticatedRounds
              .where((round) => !isHiddenTestVotingRoundTitle(round.title))
              .toList(growable: false);
    if (visibleRounds.length != authenticatedRounds.length) {
      debugPrint(
        '[zcash] Voting: filtered test rounds '
        'shown=${visibleRounds.length} '
        'authenticated=${authenticatedRounds.length}',
      );
    }
    final recoveryStates = await _roundListRecoveryStates(
      visibleRounds,
      api: api,
      network: network,
      fingerprint: config.sourceFingerprint,
    );
    return [
      for (final round in visibleRounds)
        VotingRoundView.fromSummary(
          round,
          voted: recoveryStates[round.roundId]?.voted ?? false,
          delegated: recoveryStates[round.roundId]?.delegated ?? false,
          inProgress: recoveryStates[round.roundId]?.inProgress ?? false,
          recoveryError: recoveryStates[round.roundId]?.recoveryError ?? false,
        ),
    ];
  }

  Future<Map<String, _RoundListRecoveryState>> _roundListRecoveryStates(
    Iterable<VotingRoundSummary> rounds, {
    required VotingApiClient api,
    required String network,
    required String fingerprint,
  }) async {
    final String accountUuid;
    final String dbPath;
    try {
      final activeAccountUuid = await ref
          .read(votingActiveAccountUuidProvider)
          .call();
      if (activeAccountUuid == null) return const {};
      accountUuid = activeAccountUuid;
      dbPath = await ref.read(votingWalletDbPathProvider).call();
    } catch (error) {
      debugPrint('[zcash] Voting: skipped poll-state lookup: $error');
      return const {};
    }
    final states = <String, _RoundListRecoveryState>{};
    for (final round in rounds) {
      try {
        final recoveryState = await _roundListRecoveryState(
          api: api,
          dbPath: dbPath,
          accountUuid: accountUuid,
          round: round,
          factKey: votingHomeFactKey(
            network,
            fingerprint,
            accountUuid,
            round.roundId,
          ),
        );
        if (recoveryState.voted ||
            recoveryState.delegated ||
            recoveryState.inProgress ||
            recoveryState.recoveryError) {
          states[round.roundId] = recoveryState;
        }
      } catch (error) {
        // Opening and migrating the voting sidecar is global to the wallet,
        // not specific to one round. Retrying the same structural failure for
        // every visible round can keep the poll list on its entry spinner for
        // a long time and flood the logs without producing useful state.
        if (_isVotingDatabaseOpenFailure(error)) {
          debugPrint('[zcash] Voting: poll-state database unavailable: $error');
          rethrow;
        }
        debugPrint(
          '[zcash] Voting: recovery lookup failed for round '
          '${round.roundId}: '
          '$error',
        );
        states[round.roundId] = const _RoundListRecoveryState(
          voted: false,
          inProgress: true,
          recoveryError: true,
        );
      }
    }
    return states;
  }

  Future<_RoundListRecoveryState> _roundListRecoveryState({
    required VotingApiClient api,
    required VotingRoundSummary round,
    required String dbPath,
    required String accountUuid,
    required String factKey,
  }) async {
    final recovery = ref.read(votingRecoveryServiceProvider);
    final proposalIds = await _proposalIdsForRound(api, round);
    rust_voting.RoundPlanView? roundPlan;
    if (proposalIds.isNotEmpty) {
      roundPlan = await observeVotingHomeResult(
        ref,
        operation: () => recovery.loadRoundPlan(
          dbPath: dbPath,
          accountUuid: accountUuid,
          roundId: round.roundId,
          proposalIds: proposalIds,
        ),
        record: (cache, plan) => cache.recordPlan(factKey, plan),
      );
    }
    // Delegates took every bundle's weight; pending DC shares are the proxy
    // job's, not a vote to resume. Until its batch lands the round is an
    // unfinished vote, as the round's own screen shows.
    if (roundPlanNothingLeftToVote(roundPlan)) {
      final landed = !roundPlan!.hasUnlandedProxyBatch;
      return _RoundListRecoveryState(
        voted: false,
        delegated: landed,
        inProgress: !landed,
        recoveryError: false,
      );
    }
    if (hasBlockingRoundRecoveryWork(roundPlan)) {
      return const _RoundListRecoveryState(
        voted: false,
        inProgress: true,
        recoveryError: false,
      );
    }
    if (hasCompletedVoteForDisplay(roundPlan)) {
      return const _RoundListRecoveryState(
        voted: true,
        inProgress: false,
        recoveryError: false,
      );
    }

    return _RoundListRecoveryState(
      voted: false,
      inProgress: roundPlan?.pendingRecovery ?? false,
      recoveryError: false,
    );
  }

  List<int> _proposalIdsFromRoundJson(Map<String, dynamic> json) {
    try {
      return proposalsFromJson(json).map((proposal) => proposal.id).toList();
    } catch (error) {
      debugPrint(
        '[zcash] Voting: skipped proposal-id lookup for poll list row: $error',
      );
      return const [];
    }
  }

  Future<List<int>> _proposalIdsForRound(
    VotingApiClient api,
    VotingRoundSummary round,
  ) async {
    final summaryProposalIds = _proposalIdsFromRoundJson(round.rawJson);
    if (summaryProposalIds.isNotEmpty) return summaryProposalIds;

    try {
      final status = await api.getRoundStatus(round.roundId);
      return _proposalIdsFromRoundJson(status.rawJson);
    } catch (error) {
      debugPrint(
        '[zcash] Voting: skipped round detail lookup for poll-state lookup '
        'for round ${round.roundId}: $error',
      );
      return const [];
    }
  }
}

/// Whether [error] is a wallet-global voting-storage failure rather than one
/// round's own lookup failing.
///
/// Opening and migrating the sidecar is global to the wallet, so the answer
/// has to come from the SDK's error kind: the bridge returns the SDK failure
/// unchanged, and the legacy `Error opening voting database:` wrapper text
/// this used to match no longer exists anywhere. `dbBusy` is another writer
/// holding the sidecar, `storage` is the sidecar itself failing — neither
/// becomes true for one round by retrying it for the next.
bool _isVotingDatabaseOpenFailure(Object error) {
  final kind = votingRustExceptionOf(error)?.kind;
  return kind == rust_voting.VotingErrorKindView.dbBusy ||
      kind == rust_voting.VotingErrorKindView.storage;
}

final votingRoundsProvider =
    AsyncNotifierProvider<VotingRoundsNotifier, List<VotingRoundView>>(
      VotingRoundsNotifier.new,
    );

class _RoundListRecoveryState {
  const _RoundListRecoveryState({
    required this.voted,
    required this.inProgress,
    required this.recoveryError,
    this.delegated = false,
  });

  final bool voted;

  /// Delegates took every bundle's weight, so nothing is left to vote.
  final bool delegated;

  final bool inProgress;
  final bool recoveryError;
}
