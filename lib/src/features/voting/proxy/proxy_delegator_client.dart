import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/app_security_provider.dart';
import '../../../providers/voting/voting_config_provider.dart';
import '../../../providers/voting/voting_participation_provider.dart';
import '../../../providers/voting/voting_service_providers.dart';
import '../../../providers/voting/voting_session_provider.dart';
import '../../../providers/voting/voting_share_tracking_registry_provider.dart';
import '../../../providers/voting/voting_state.dart';
import '../../../rust/api/proxy_delegator.dart' as rust;
import '../../../rust/api/voting_session.dart' show ApiProposalRosterEntry;
import '../../../services/voting/resolved_voting_config_extensions.dart';
import '../../../services/voting/voting_models.dart';
import '../voting_flow_models.dart';
import 'proxy_delegation_models.dart';
import 'proxy_delegation_providers.dart';

/// zcash_voting's delegator calls (contracts-v1 §15.1) for one round and
/// account: round facts, availability, preview, commit and status. Each reads the round as [key]'s submission session
/// authenticated it, and the vote chain through the configured vote
/// servers.
class ProxyDelegatorClient {
  /// Creates the client for [key].
  ProxyDelegatorClient(this._ref, this.key);

  final Ref _ref;

  /// The round and account the calls read.
  final VotingSessionKey key;

  /// How long a fetched delegate ballot list serves status reads before the
  /// next read fetches it again.
  static const ballotListMaxAge = Duration(seconds: 15);

  /// Keeps the session loaded from the first call for as long as the
  /// client's provider lives.
  ProviderSubscription<Object?>? _held;

  /// The round's delegate ballot list, and when it was fetched.
  ({DateTime at, Uint8List body})? _ballots;

  /// The session notifier the calls read.
  VotingSessionNotifier get _session {
    final session = votingSubmissionSessionProvider(key);
    _held ??= _ref.listen(session, (_, _) {});
    return _ref.read(session.notifier);
  }

  DateTime _now() => _ref.read(proxyClockProvider)();

  /// [key]'s round id as the vote chain's paths name it.
  String get _roundPath => normalizeVotingRoundId(key.roundId);

  /// The round's vote end and the account's voting power.
  ///
  /// Throws [ProxyDelegationError] when the vote server reports no vote
  /// end.
  Future<ProxyRoundContext> roundContext() async {
    final round = (await _session.proxyRoundAccess()).round;
    final voteEnd = round.voteEndTime;
    if (voteEnd == null) {
      throw const ProxyDelegationError(
        kind: ProxyDelegationErrorKind.other,
        detail: 'the round has no vote end',
      );
    }
    final weight = await _session.refreshEligibleWeight();
    return ProxyRoundContext(
      voteEndTime: voteEnd,
      eligibleBallots: (weight ?? BigInt.zero) ~/ kProxyZatoshiPerBallot,
    );
  }

  /// The first availability result that applies (contracts-v1 §11.4),
  /// decided by zcash_voting from the chain's answers fetched in the order
  /// it reads them: protocol capabilities, the round, then the proxy params.
  ///
  /// The participation reader runs only when zcash_voting needs its proof:
  /// the first evaluation says the proof is unavailable, which zcash_voting
  /// reads only after every earlier gate passed and no local cast settled
  /// it.
  ///
  /// With [fresh], the participation reader reads notes it cached as
  /// unspent again, as a commit needs: the seed may have voted elsewhere.
  ///
  /// Throws [ProxyDelegationError] with
  /// [ProxyDelegationErrorKind.cannotVerify] when the participation reader
  /// cannot verify the chain against its bundled anchor.
  Future<ProxyAvailability> availability({bool fresh = false}) async {
    final config = await _ref.read(votingConfigProvider.future);
    final api = _ref.read(votingApiClientProvider(config.apiServers));
    final protocolCapabilities = (await api.getChainBody([
      'protocol-capabilities',
    ]))!;
    final voteRound = (await api.getChainBody(['round', _roundPath]))!;
    final proxyDelegationParams = await api.getChainBody([
      'proxy-delegation-params',
    ], allowNotFound: true);
    final access = await _session.proxyRoundAccess();
    Future<ProxyAvailability> evaluate(bool? govNullifierSpent) {
      final timing = _timing(access.round);
      return rust.proxyDelegationAvailability(
        dbPath: access.apiContext.dbPath,
        accountUuid: key.accountUuid,
        roundId: key.roundId,
        protocolCapabilities: protocolCapabilities,
        voteRound: voteRound,
        proxyDelegationParams: proxyDelegationParams,
        govNullifierSpent: govNullifierSpent,
        nowSeconds: timing.now,
        ceremonyStartSeconds: timing.ceremonyStart,
        voteEndTimeSeconds: timing.voteEnd,
      );
    }

    try {
      return await evaluate(null);
    } on ProxyDelegationError catch (error) {
      if (error.kind != ProxyDelegationErrorKind.cannotVerify) rethrow;
    }
    final spent = await _govNullifierSpent(access, fresh: fresh);
    if (spent == null) {
      throw const ProxyDelegationError(
        kind: ProxyDelegationErrorKind.cannotVerify,
        detail:
            "the account's governance nullifiers could not be proven unspent",
      );
    }
    return evaluate(spent);
  }

  /// The participation reader's check of the account's notes: any proven or
  /// locally confirmed use is spent (true); a check that could not finish,
  /// or failed, proves nothing (null). [fresh] reads cached unspent notes
  /// again. The check writes account state, so it runs under the drainable
  /// lease Home's participation check takes, which account deletion and
  /// reset wait for, and stops once the wallet locks.
  Future<bool?> _govNullifierSpent(
    VotingProxyRoundAccess access, {
    required bool fresh,
  }) async {
    final account = key.accountUuid;
    final registry = _ref.read(votingShareTrackingRegistryProvider);
    final release = registry.beginBackgroundWork(accountUuid: account);
    if (release == null) return null;
    try {
      final result = await _ref
          .read(votingParticipationClientProvider)
          .check(
            access.apiContext,
            _now,
            () =>
                _ref.mounted &&
                !_ref.read(appSecurityProvider).requiresUnlock &&
                !registry.isQuiesced(account),
            requeryUnspent: fresh,
          );
      if (result.usedCount > 0) return true;
      return result.complete ? false : null;
    } catch (_) {
      // The reader's errors may name queried keys; never log them.
      return null;
    } finally {
      release();
    }
  }

  /// The planner's exact split of [request], after setting up the round's
  /// bundles for delegation (see `ensureProxyBundleSetup`). Nothing else is
  /// recorded.
  Future<ProxyAllocationPreview> preview(ProxyAllocationRequest request) async {
    await _session.ensureProxyBundleSetup();
    final access = await _session.proxyRoundAccess();
    final timing = _timing(access.round);
    return rust.previewProxyAllocation(
      dbPath: access.apiContext.dbPath,
      accountUuid: key.accountUuid,
      request: request,
      nowSeconds: timing.now,
      ceremonyStartSeconds: timing.ceremonyStart,
      voteEndTimeSeconds: timing.voteEnd,
    );
  }

  /// Proves [request]'s delegates again right before committing
  /// (contracts-v1 §11.11), then records [request] as the round's one
  /// allocation with that check's verdicts. [confirmed] is the preview the
  /// delegator confirmed. The round's timing is the one ordinary votes use,
  /// and its proposals are the roster. [answers] are the kept share's
  /// answers, every other roster proposal skipped, which zcash_voting
  /// records only with the allocation: a plan that keeps ballots needs
  /// them, and one that delegates everything takes none. The caller starts
  /// the job that carries it (see `submitProxyBallot`).
  ///
  /// Throws [ProxyReviewChangedException], having committed nothing, unless
  /// every verdict is ok, so the review shows the new check;
  /// [ProxyDelegationError] with [ProxyDelegationErrorKind.planChanged] when
  /// the plan no longer splits as [confirmed] does, and with
  /// [ProxyDelegationErrorKind.keptShareUnanswered] when a kept share's
  /// answers are missing.
  Future<void> commit(
    ProxyAllocationRequest request, {
    required ProxyAllocationPreview confirmed,
    List<VotingDraftVote> answers = const [],
  }) async {
    final checks = [
      for (final delegate
          in await _ref
              .read(proxyRegistryClientProvider)
              .check(request.roundId, request.choices))
        delegate.check,
    ];
    if (checks.any((check) => check != DelegateCheck.ok)) {
      throw const ProxyReviewChangedException();
    }
    await _session.ensureProxyBundleSetup();
    final access = await _session.proxyRoundAccess();
    final timing = _timing(access.round);
    final proposals = proposalsFromRound(access.round);
    await rust.commitProxyAllocation(
      dbPath: access.apiContext.dbPath,
      accountUuid: key.accountUuid,
      request: request,
      confirmed: confirmed,
      checks: checks,
      nowSeconds: timing.now,
      ceremonyStartSeconds: timing.ceremonyStart,
      voteEndTimeSeconds: timing.voteEnd,
      roster: [
        for (final proposal in proposals)
          ApiProposalRosterEntry(
            proposalId: proposal.id,
            numOptions: proposal.options.length,
          ),
      ],
      keptAnswers: answers.isEmpty
          ? const []
          : VotingSessionNotifier.ballotIntentsFor(
              draftVotes: answers,
              allProposalIds: [for (final proposal in proposals) proposal.id],
            ),
      hotkeySecret: await _session.proxyHotkeySecret(),
    );
    _ballots = null;
  }

  /// The committed allocation with its delegates' ballots, as the screens
  /// read it, or null before the account delegates. The ballot list is
  /// fetched only once local state holds an allocation, which most rounds
  /// lack.
  Future<ApiProxyAllocation?> status() async {
    final now = _now();
    if (await readProxyAllocation(_session, key, now) == null) return null;
    return readProxyAllocation(
      _session,
      key,
      now,
      ballots: await _ballotList(),
    );
  }

  /// The body of the round's whole delegate ballot list (contract §8
  /// `DelegateBallots`), in one response, fetched again once older than
  /// [ballotListMaxAge].
  Future<Uint8List> _ballotList() async {
    final now = _now();
    final cached = _ballots;
    if (cached != null && now.difference(cached.at) < ballotListMaxAge) {
      return cached.body;
    }
    final config = await _ref.read(votingConfigProvider.future);
    final api = _ref.read(votingApiClientProvider(config.apiServers));
    final body = (await api.getChainBody(
      ['delegate-ballots', _roundPath],
      query: {'limit': '$kProxyListLimit'},
    ))!;
    _ballots = (at: now, body: body);
    return body;
  }

  /// [round]'s timing at the client's clock, in unix seconds.
  ({BigInt now, BigInt? ceremonyStart, BigInt? voteEnd}) _timing(
    VotingRoundDetails round,
  ) => (
    now: proxyUnixSeconds(_now()),
    ceremonyStart: switch (round.ceremonyStart) {
      final start? => proxyUnixSeconds(start),
      null => null,
    },
    voteEnd: switch (round.voteEndTime) {
      final end? => proxyUnixSeconds(end),
      null => null,
    },
  );
}

/// [key]'s committed allocation from local state, read through [session],
/// with its outcome at [now], or null before the account delegates. Each
/// delegate shows the ballot [ballots] (the round's whole delegate ballot
/// list) holds for it, or none without a list.
Future<ApiProxyAllocation?> readProxyAllocation(
  VotingSessionNotifier session,
  VotingSessionKey key,
  DateTime now, {
  Uint8List? ballots,
}) async {
  final access = await session.proxyRoundAccess();
  return rust.proxyAllocationStatus(
    dbPath: access.apiContext.dbPath,
    accountUuid: key.accountUuid,
    roundId: key.roundId,
    ballots: ballots,
    roundClosed: proxyRoundClosed(access.round.status),
    nowSeconds: proxyUnixSeconds(now),
    voteEndTimeSeconds: switch (access.round.voteEndTime) {
      final end? => proxyUnixSeconds(end),
      null => null,
    },
  );
}

/// Whether a vote server [status] says the round closed: `TALLYING` and
/// `FINALIZED` are closed, `PENDING` and `ACTIVE` not. Statuses arrive as
/// enum names or numbers; anything else reads as open, so no delegation is
/// reported "Not counted" before the round closes.
bool proxyRoundClosed(String status) {
  final value = status.trim().toUpperCase();
  const closed = {
    '2',
    '3',
    'SESSION_STATUS_TALLYING',
    'SESSION_STATUS_FINALIZED',
    'TALLYING', // l10n-ignore: protocol status
    'FINALIZED', // l10n-ignore: protocol status
  };
  return closed.contains(value);
}
