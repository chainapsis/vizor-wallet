import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/voting/voting_config_provider.dart';
import '../../../providers/voting/voting_participation_provider.dart';
import '../../../providers/voting/voting_service_providers.dart';
import '../../../providers/voting/voting_session_provider.dart';
import '../../../providers/voting/voting_state.dart';
import '../../../rust/api/proxy_delegator.dart' as rust;
import '../../../services/voting/resolved_voting_config_extensions.dart';
import '../../../services/voting/voting_models.dart';
import '../voting_flow_models.dart';
import 'proxy_delegation_models.dart';
import 'proxy_delegation_providers.dart';
import 'proxy_registry_client.dart';

/// zcash_voting's delegator calls (contracts-v1 §15.1) for one round and
/// account: round facts, availability, preview, commit, status and
/// progress. Each reads the round as [key]'s submission session
/// authenticated it, and the vote chain through the configured vote
/// servers.
class ProxyDelegatorClient {
  /// Creates the client for [key].
  ProxyDelegatorClient(this._ref, this.key);

  final Ref _ref;

  /// The round and account the calls read.
  final VotingSessionKey key;

  /// How long a fetched delegate ballot list serves status and progress
  /// reads before the next read fetches it again.
  static const ballotListMaxAge = Duration(seconds: 15);

  /// Most pages one round's ballot list may take: 1,000 ballots each.
  static const maxBallotPages = 1000;

  /// Keeps the session loaded from the first call for as long as the
  /// client's provider lives.
  ProviderSubscription<Object?>? _held;

  /// The round's delegate ballot list, and when it was fetched.
  ({DateTime at, List<Uint8List> pages})? _ballots;

  /// The session notifier the calls read.
  VotingSessionNotifier get _session {
    final session = votingSubmissionSessionProvider(key);
    _held ??= _ref.listen(session, (_, _) {});
    return _ref.read(session.notifier);
  }

  DateTime _now() => _ref.read(proxyClockProvider)();

  /// The vote chain's REST prefix under a vote server.
  static const _chainPath = '/shielded-vote/v1';

  /// [key]'s round id as the vote chain's paths name it.
  String get _roundPath => normalizeVotingRoundId(key.roundId);

  /// The round's title, proposals, vote end and the account's voting power.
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
      title: round.title,
      proposals: proposalsFromRound(round),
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
  /// Throws [ProxyDelegationError] with
  /// [ProxyDelegationErrorKind.cannotVerify] when the participation reader
  /// cannot verify the chain against its bundled anchor.
  Future<ApiProxyAvailability> availability() async {
    final config = await _ref.read(votingConfigProvider.future);
    final api = _ref.read(votingApiClientProvider(config.apiServers));
    final answers = rust.ApiProxyChainAnswers(
      protocolCapabilities: (await api.getChainBody(
        '$_chainPath/protocol-capabilities',
      ))!,
      voteRound: (await api.getChainBody('$_chainPath/round/$_roundPath'))!,
      proxyDelegationParams: await api.getChainBody(
        '$_chainPath/proxy-delegation-params',
        allowNotFound: true,
      ),
    );
    final access = await _session.proxyRoundAccess();
    Future<rust.ApiProxyAvailability> evaluate(
      rust.ApiGovNullifierProof proof,
    ) => rust.proxyDelegationAvailability(
      dbPath: access.apiContext.dbPath,
      accountUuid: key.accountUuid,
      roundId: key.roundId,
      chain: answers,
      govNullifiers: proof,
      timing: _timing(access.round),
    );
    try {
      return await evaluate(rust.ApiGovNullifierProof.unavailable);
    } on ProxyDelegationError catch (error) {
      if (error.kind != ProxyDelegationErrorKind.cannotVerify) rethrow;
    }
    final proof = await _govNullifiers(access);
    if (proof == rust.ApiGovNullifierProof.unavailable) {
      throw const ProxyDelegationError(
        kind: ProxyDelegationErrorKind.cannotVerify,
        detail:
            "the account's governance nullifiers could not be proven unspent",
      );
    }
    return evaluate(proof);
  }

  /// The participation reader's check of the account's notes: any proven or
  /// locally confirmed use is spent; a check that could not finish, or
  /// failed, is unavailable.
  Future<rust.ApiGovNullifierProof> _govNullifiers(
    VotingProxyRoundAccess access,
  ) async {
    try {
      final result = await _ref
          .read(votingParticipationClientProvider)
          .check(access.apiContext, _now, () => _ref.mounted);
      if (result.usedCount > 0) return rust.ApiGovNullifierProof.spent;
      return result.complete
          ? rust.ApiGovNullifierProof.unspent
          : rust.ApiGovNullifierProof.unavailable;
    } catch (_) {
      // The reader's errors may name queried keys; never log them.
      return rust.ApiGovNullifierProof.unavailable;
    }
  }

  /// The planner's exact split of [request], after persisting the round's
  /// bundle plan when the account has none yet. Nothing is recorded.
  Future<ProxyAllocationPreview> preview(ProxyAllocationRequest request) async {
    await _session.ensureProxyBundleSetup();
    final access = await _session.proxyRoundAccess();
    return rust.previewProxyAllocation(
      dbPath: access.apiContext.dbPath,
      accountUuid: key.accountUuid,
      request: request,
      timing: _timing(access.round),
    );
  }

  /// Proves [request]'s delegates again right before committing
  /// (contracts-v1 §11.11), then records [request] as the round's one
  /// allocation with that check's verdicts. [confirmed] is the preview the
  /// delegator confirmed. The round's timing is the one ordinary votes use,
  /// and its proposals are the roster: a plan that keeps ballots needs the
  /// ballot intents for every one recorded first. The caller starts the job
  /// that carries it (see `submitProxyBallot`).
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
    final access = await _session.proxyRoundAccess();
    await rust.commitProxyAllocation(
      dbPath: access.apiContext.dbPath,
      accountUuid: key.accountUuid,
      request: request,
      confirmed: confirmed,
      checks: checks,
      timing: _timing(access.round),
      roster: [
        for (final proposal in proposalsFromRound(access.round)) proposal.id,
      ],
    );
    _ballots = null;
  }

  /// The committed allocation, or null before the account delegates.
  Future<ApiProxyAllocationStatus?> status() async {
    final access = await _session.proxyRoundAccess();
    return rust.proxyAllocationStatus(
      dbPath: access.apiContext.dbPath,
      accountUuid: key.accountUuid,
      roundId: key.roundId,
      ballotPages: await _ballotPages(),
      phase: proxyRoundPhaseForStatus(access.round.status),
    );
  }

  /// The delegation job's view of the committed allocation, or null before
  /// the account delegates.
  Future<ApiProxyDelegationProgress?> progress() async {
    final access = await _session.proxyRoundAccess();
    return rust.proxyDelegationProgress(
      dbPath: access.apiContext.dbPath,
      accountUuid: key.accountUuid,
      roundId: key.roundId,
      ballotPages: await _ballotPages(),
      phase: proxyRoundPhaseForStatus(access.round.status),
    );
  }

  /// The round's whole delegate ballot list (contract §8
  /// `DelegateBallots`), page by page, fetched again once older than
  /// [ballotListMaxAge].
  Future<List<Uint8List>> _ballotPages() async {
    final now = _now();
    final cached = _ballots;
    if (cached != null && now.difference(cached.at) < ballotListMaxAge) {
      return cached.pages;
    }
    final config = await _ref.read(votingConfigProvider.future);
    final api = _ref.read(votingApiClientProvider(config.apiServers));
    final pages = List<Uint8List>.unmodifiable(
      await fetchProxyPages<Uint8List>(
        maxPages: maxBallotPages,
        fetch: (startAfter) async {
          final query =
              'start_after=$startAfter&limit=1000'; // l10n-ignore: REST query
          return (await api.getChainBody(
            '$_chainPath/delegate-ballots/$_roundPath?$query',
          ))!;
        },
        nextStartAfter: (pages) => rust.delegateBallotsNextStartAfter(
          roundId: key.roundId,
          pages: pages,
        ),
      ),
    );
    _ballots = (at: now, pages: pages);
    return pages;
  }

  /// [round]'s timing at the client's clock.
  rust.ApiProxyRoundTiming _timing(VotingRoundDetails round) =>
      rust.ApiProxyRoundTiming(
        nowSeconds: proxyUnixSeconds(_now()),
        ceremonyStartSeconds: switch (round.ceremonyStart) {
          final start? => proxyUnixSeconds(start),
          null => null,
        },
        voteEndTimeSeconds: switch (round.voteEndTime) {
          final end? => proxyUnixSeconds(end),
          null => null,
        },
      );
}

/// zcash_voting's round phase for a vote server [status]: `PENDING` and
/// `ACTIVE` are active, `TALLYING` and `FINALIZED` closed. Statuses arrive as
/// enum names or numbers; anything else reads as active, so no delegation
/// is reported "Not counted" before the round closes.
rust.ApiProxyRoundPhase proxyRoundPhaseForStatus(String status) {
  final value = status.trim().toUpperCase();
  const closed = {
    '2',
    '3',
    'SESSION_STATUS_TALLYING',
    'SESSION_STATUS_FINALIZED',
    'TALLYING', // l10n-ignore: protocol status
    'FINALIZED', // l10n-ignore: protocol status
  };
  return closed.contains(value)
      ? rust.ApiProxyRoundPhase.closed
      : rust.ApiProxyRoundPhase.active;
}
