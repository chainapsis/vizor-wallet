import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/config/proxy_delegation_feature_config.dart';
import '../../features/voting/proxy/proxy_delegator_client.dart';
import '../../features/voting/voting_flow_models.dart';
import '../../rust/api/proxy_delegator.dart' as rust_delegator;
import '../../rust/api/voting.dart' as rust_api;
import '../../rust/third_party/zcash_voting/wire.dart' show ProxyRoundPhase;
import '../../services/voting/resolved_voting_config_extensions.dart';
import '../account_provider.dart';
import '../app_security_provider.dart';
import 'voting_config_provider.dart';
import 'voting_service_providers.dart';
import 'voting_session_provider.dart';
import 'voting_share_tracking_registry_provider.dart';
import 'voting_state.dart';
import 'voting_submission_job_provider.dart';

typedef VotingPendingShareRoundLoader =
    Future<List<rust_api.ApiPendingShareRound>> Function({
      required String dbPath,
      required List<String> accountUuids,
    });

@visibleForTesting
final votingPendingShareRoundLoaderProvider =
    Provider<VotingPendingShareRoundLoader>((ref) {
      return ({required dbPath, required accountUuids}) {
        return rust_api.listPendingShareRounds(
          dbPath: dbPath,
          accountUuids: accountUuids,
        );
      };
    });

@visibleForTesting
final votingPendingShareRestoreRetryDelayProvider = Provider((ref) {
  return const Duration(seconds: 15);
});

/// Lists the rounds whose committed proxy allocation still owes work, or
/// whose kept share's recorded answers are not all cast, for the accounts
/// given; tests replace it.
typedef VotingPendingProxyRoundLoader =
    Future<List<rust_delegator.ApiPendingProxyRound>> Function({
      required String dbPath,
      required List<String> accountUuids,
    });

/// zcash_voting's list of rounds with unfinished proxy work.
@visibleForTesting
final votingPendingProxyRoundLoaderProvider =
    Provider<VotingPendingProxyRoundLoader>(
      (ref) =>
          ({required dbPath, required accountUuids}) =>
              rust_delegator.listPendingProxyRounds(
                dbPath: dbPath,
                accountUuids: accountUuids,
              ),
    );

/// Whether a round is still open: authenticated by the voting config,
/// active on the vote server and before its vote end. Tests replace it.
@visibleForTesting
final votingProxyRoundOpenProvider = Provider<Future<bool> Function(String)>(
  (ref) => (roundId) async {
    final config = await ref.read(votingConfigProvider.future);
    if (!config.isRoundAuthenticated(roundId)) return false;
    final round = VotingRoundDetails.fromStatus(
      await ref
          .read(votingApiClientProvider(config.apiServers))
          .getRoundStatus(roundId),
    );
    final voteEnd = round.voteEndTime;
    return voteEnd != null &&
        DateTime.now().isBefore(voteEnd) &&
        proxyRoundPhaseForStatus(round.status) == ProxyRoundPhase.active;
  },
);

class VotingShareTrackingRestorer {
  VotingShareTrackingRestorer(this._ref);

  final Ref _ref;
  Future<void>? _restoreInFlight;
  Future<void> _pauseInFlight = Future.value();
  Timer? _retryTimer;
  bool _isPaused = false;
  int _pauseGeneration = 0;

  Future<void> restore() {
    final inFlight = _restoreInFlight;
    if (inFlight != null) return inFlight;

    _cancelRetry();
    if (_ref.read(appSecurityProvider).requiresUnlock) return Future.value();
    final registry = _ref.read(votingShareTrackingRegistryProvider);
    final releaseDiscovery = registry.beginDiscovery();
    // A request rejected by quiescence is not active work. Recording its
    // already-completed future would swallow a request made just after resume.
    if (releaseDiscovery == null) return Future.value();

    late final Future<void> restore;
    restore = _restoreTracked(registry)
        .then((_) => _restoreProxyJobs(registry))
        .whenComplete(() {
          try {
            releaseDiscovery();
          } finally {
            if (identical(_restoreInFlight, restore)) _restoreInFlight = null;
          }
        });
    _restoreInFlight = restore;
    return restore;
  }

  Future<void> pause() {
    _cancelRetry();
    _pauseGeneration++;
    if (_isPaused) return _pauseInFlight;
    _isPaused = true;
    final pause = _ref
        .read(votingShareTrackingRegistryProvider)
        .quiesceAndDrain();
    return _pauseInFlight = pause.catchError((Object error, StackTrace stack) {
      debugPrint('[zcash] Voting: share tracking pause failed: $error\n$stack');
    });
  }

  Future<void> resume() async {
    final pauseGeneration = _pauseGeneration;
    if (_isPaused) {
      try {
        await _pauseInFlight;
      } finally {
        // A newer pause owns the desired state even when it reused this drain.
        if (_isPaused && pauseGeneration == _pauseGeneration) {
          _isPaused = false;
          _ref.read(votingShareTrackingRegistryProvider).resume();
        }
      }
    }
    await _restoreInFlight;
    await restore();
  }

  Future<void> _restoreTracked(VotingShareTrackingRegistry registry) async {
    var failed = false;
    try {
      final accounts = (await _ref.read(accountProvider.future)).accounts;
      final accountUuids = accounts
          .map((account) => account.uuid)
          .toList(growable: false);
      if (accountUuids.isEmpty) return;
      final dbPath = await _ref.read(votingWalletDbPathProvider).call();
      final pending = await _ref
          .read(votingPendingShareRoundLoaderProvider)
          .call(dbPath: dbPath, accountUuids: accountUuids);
      if (pending.isEmpty) return;

      final accountSet = accountUuids.toSet();
      final now = DateTime.now().toUtc();
      final candidates = pending
          .where((round) {
            final voteEnd = votingSessionVoteEndTime(round.sessionJson);
            return accountSet.contains(round.accountUuid) &&
                !registry.isQuiesced(round.accountUuid) &&
                voteEnd != null &&
                now.isBefore(voteEnd);
          })
          .toList(growable: false);
      if (candidates.isEmpty) return;

      if (_ref.exists(votingConfigProvider)) {
        await _ref.read(votingConfigProvider.notifier).refresh();
      }
      if (_ref.read(appSecurityProvider).requiresUnlock) return;
      final config = await _ref.read(votingConfigProvider.future);
      for (final round in candidates) {
        if (!config.isRoundAuthenticated(round.roundId) ||
            registry.isQuiesced(round.accountUuid)) {
          continue;
        }
        final key = VotingSessionKey(
          accountUuid: round.accountUuid,
          roundId: round.roundId,
        );
        final provider = votingSubmissionSessionProvider(key);
        // Hold the auto-disposed session through asynchronous initialization.
        final subscription = _ref.listen<AsyncValue<VotingSessionState>>(
          provider,
          (_, _) {},
          fireImmediately: true,
        );
        try {
          await _ref.read(provider.future);
          if (_ref.read(appSecurityProvider).requiresUnlock) break;
          if (registry.isQuiesced(round.accountUuid)) continue;
          final notifier = _ref.read(provider.notifier);
          notifier.resumeShareTracking();
          // Returns once the run is under way, so one round's tracking does
          // not hold up restoring the next.
          await notifier.startShareTracking();
        } catch (error, stackTrace) {
          failed = true;
          debugPrint(
            '[zcash] Voting: pending share restore failed '
            'round=${round.roundId} account=${round.accountUuid} '
            'error=$error\n$stackTrace',
          );
        } finally {
          subscription.close();
        }
      }
    } catch (error, stackTrace) {
      failed = true;
      debugPrint(
        '[zcash] Voting: pending share discovery failed: $error\n$stackTrace',
      );
    }
    if (failed && !_ref.read(appSecurityProvider).requiresUnlock) {
      _scheduleRetry();
    }
  }

  /// Starts the vote job of every open round whose committed proxy
  /// allocation still owes work (approved review item 10.7), unless a job
  /// is already visible: a job runs in memory, yet a DC's shares must reach
  /// the helpers before the round closes. The job's round driver binds the
  /// round hotkey from secure storage, so nothing starts while the wallet is
  /// locked. Reads nothing while the dormant flag is off.
  Future<void> _restoreProxyJobs(VotingShareTrackingRegistry registry) async {
    if (!_ref.read(proxyDelegationFeatureEnabledProvider)) return;
    var failed = false;
    try {
      final accounts = [
        for (final account in (await _ref.read(
          accountProvider.future,
        )).accounts)
          account.uuid,
      ];
      if (accounts.isEmpty) return;
      final pending = await _ref.read(votingPendingProxyRoundLoaderProvider)(
        dbPath: await _ref.read(votingWalletDbPathProvider)(),
        accountUuids: accounts,
      );
      for (final round in pending) {
        if (_ref.read(appSecurityProvider).requiresUnlock) break;
        if (!accounts.contains(round.accountUuid) ||
            registry.isQuiesced(round.accountUuid)) {
          continue;
        }
        try {
          if (!await _ref.read(votingProxyRoundOpenProvider)(round.roundId) ||
              _ref.read(appSecurityProvider).requiresUnlock) {
            continue;
          }
          await _ref
              .read(votingSubmissionJobsProvider.notifier)
              .start(round.roundId, accountUuid: round.accountUuid);
        } catch (error) {
          failed = true;
          debugPrint(
            '[zcash] Voting: proxy job restore failed '
            'round=${round.roundId} error=${error.runtimeType}',
          );
        }
      }
    } catch (error) {
      failed = true;
      debugPrint(
        '[zcash] Voting: proxy job discovery failed: ${error.runtimeType}',
      );
    }
    if (failed && !_ref.read(appSecurityProvider).requiresUnlock) {
      _scheduleRetry();
    }
  }

  void _scheduleRetry() {
    if (_retryTimer?.isActive ?? false) return;
    final configured = _ref.read(votingPendingShareRestoreRetryDelayProvider);
    final delay = configured.isNegative ? Duration.zero : configured;
    _retryTimer = Timer(delay, () {
      _retryTimer = null;
      unawaited(restore());
    });
  }

  void _cancelRetry() {
    _retryTimer?.cancel();
    _retryTimer = null;
  }
}

final votingShareTrackingRestorerProvider = Provider((ref) {
  final restorer = VotingShareTrackingRestorer(ref);
  final registry = ref.read(votingShareTrackingRegistryProvider);
  void requestRestore() => unawaited(restorer.restore());
  registry.addRestoreRequestListener(requestRestore);
  ref.listen<AppSecurityState>(appSecurityProvider, (previous, next) {
    if (next.requiresUnlock) {
      unawaited(restorer.pause());
    } else if (previous?.requiresUnlock == true) {
      unawaited(restorer.resume());
    }
  });
  unawaited(restorer.restore());
  final lifecycleListener = AppLifecycleListener(
    onResume: () => unawaited(restorer.restore()),
  );
  ref.onDispose(() {
    registry.removeRestoreRequestListener(requestRestore);
    lifecycleListener.dispose();
    restorer._cancelRetry();
  });
  return restorer;
});
