import '../../features/ledger/services/ledger_device_selection.dart';
import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/storage/linux_keyring_coordinator.dart';
import '../../core/storage/linux_secret_operation_guard.dart';
import '../../features/keystone/services/keystone_batch_signing.dart';
import '../../features/voting/voting_message.dart';
import '../../features/ledger/services/ledger_failure_guidance.dart';
import '../../features/ledger/services/ledger_signing_service.dart';
import '../../features/voting/proxy/proxy_delegation_models.dart';
import '../../features/voting/proxy/proxy_delegation_providers.dart';
import '../../features/voting/voting_flow_models.dart';
import '../../features/voting/voting_resume_plan.dart';
import '../../rust/api/keystone.dart' as rust_keystone;
import '../../rust/third_party/zcash_voting/delegate.dart' as rust_delegate;
import '../../rust/third_party/zcash_voting/wire.dart' as rust_wire;
import '../../services/voting/voting_retry.dart';
import '../../services/voting/voting_rust_exception.dart';
import '../account_provider.dart';
import '../rpc_endpoint_provider.dart';
import 'voting_session_provider.dart';
import 'voting_service_providers.dart';
import 'voting_state.dart';
import 'voting_submission_guard_provider.dart';

enum VotingSubmissionJobStatus {
  idle,
  running,
  waitingForKeystone,
  waitingForLedger,
  complete,
  error,
}

/// How long a job waits before sending a proxy batch the chain refused
/// again.
const _refusedProxyBatchResendDelay = Duration(seconds: 30);

/// Display metadata for requests included in the currently shown Keystone QR.
@immutable
class VotingKeystoneBatchMemo {
  const VotingKeystoneBatchMemo({
    required this.bundleIndex,
    required this.bundleCount,
    required this.displayMemo,
  });

  final int bundleIndex;
  final int bundleCount;
  final String displayMemo;
}

@immutable
class VotingSubmissionJobState {
  const VotingSubmissionJobState({
    this.key,
    this.status = VotingSubmissionJobStatus.idle,
    this.generation = 0,
    this.errorMessage,
    this.retryable = true,
    this.softwareAccountRequired = false,
    this.keystoneUrParts = const [],
    this.keystoneBatchMemos = const [],
    this.keystoneBatchMessageCount = 0,
    this.keystoneBatchTotalCount = 0,
    this.keystoneQrError,
    this.ledgerDisplayMemo,
    this.ledgerBundleIndex,
    this.ledgerBundleCount = 0,
    this.ledgerRequestRebuilt = false,
    this.pendingDraftVotes,
    this.pendingProposalIds = const [],
    this.pendingRecoveryWithoutDraft = false,
  });

  final VotingSessionKey? key;
  final VotingSubmissionJobStatus status;
  final int generation;
  final VotingMessage? errorMessage;

  /// False when retrying would resend a request the signer already refused.
  final bool retryable;
  final bool softwareAccountRequired;
  final List<String> keystoneUrParts;
  final List<VotingKeystoneBatchMemo> keystoneBatchMemos;
  final int keystoneBatchMessageCount;
  final int keystoneBatchTotalCount;
  final String? keystoneQrError;
  final String? ledgerDisplayMemo;
  final int? ledgerBundleIndex;
  final int ledgerBundleCount;
  final bool ledgerRequestRebuilt;
  final List<VotingDraftVote>? pendingDraftVotes;
  final List<int> pendingProposalIds;
  final bool pendingRecoveryWithoutDraft;

  bool get hasVisibleJob =>
      key != null && status != VotingSubmissionJobStatus.idle;

  bool get isInFlight =>
      status == VotingSubmissionJobStatus.running ||
      status == VotingSubmissionJobStatus.waitingForKeystone ||
      status == VotingSubmissionJobStatus.waitingForLedger;

  VotingSubmissionJobState copyWith({
    VotingSessionKey? key,
    VotingSubmissionJobStatus? status,
    int? generation,
    VotingMessage? errorMessage,
    bool clearErrorMessage = false,
    bool? retryable,
    bool? softwareAccountRequired,
    List<String>? keystoneUrParts,
    List<VotingKeystoneBatchMemo>? keystoneBatchMemos,
    int? keystoneBatchMessageCount,
    int? keystoneBatchTotalCount,
    String? keystoneQrError,
    bool clearKeystoneQrError = false,
    String? ledgerDisplayMemo,
    bool clearLedgerDisplayMemo = false,
    int? ledgerBundleIndex,
    bool clearLedgerBundleIndex = false,
    int? ledgerBundleCount,
    bool? ledgerRequestRebuilt,
    List<VotingDraftVote>? pendingDraftVotes,
    bool clearPendingDraftVotes = false,
    List<int>? pendingProposalIds,
    bool? pendingRecoveryWithoutDraft,
  }) {
    return VotingSubmissionJobState(
      key: key ?? this.key,
      status: status ?? this.status,
      generation: generation ?? this.generation,
      errorMessage: clearErrorMessage
          ? null
          : errorMessage ?? this.errorMessage,
      retryable: retryable ?? this.retryable,
      softwareAccountRequired:
          softwareAccountRequired ?? this.softwareAccountRequired,
      keystoneUrParts: keystoneUrParts ?? this.keystoneUrParts,
      keystoneBatchMemos: keystoneBatchMemos ?? this.keystoneBatchMemos,
      keystoneBatchMessageCount:
          keystoneBatchMessageCount ?? this.keystoneBatchMessageCount,
      keystoneBatchTotalCount:
          keystoneBatchTotalCount ?? this.keystoneBatchTotalCount,
      keystoneQrError: clearKeystoneQrError
          ? null
          : keystoneQrError ?? this.keystoneQrError,
      ledgerDisplayMemo: clearLedgerDisplayMemo
          ? null
          : ledgerDisplayMemo ?? this.ledgerDisplayMemo,
      ledgerBundleIndex: clearLedgerBundleIndex
          ? null
          : ledgerBundleIndex ?? this.ledgerBundleIndex,
      ledgerBundleCount: ledgerBundleCount ?? this.ledgerBundleCount,
      ledgerRequestRebuilt: ledgerRequestRebuilt ?? this.ledgerRequestRebuilt,
      pendingDraftVotes: clearPendingDraftVotes
          ? null
          : pendingDraftVotes ?? this.pendingDraftVotes,
      pendingProposalIds: pendingProposalIds ?? this.pendingProposalIds,
      pendingRecoveryWithoutDraft:
          pendingRecoveryWithoutDraft ?? this.pendingRecoveryWithoutDraft,
    );
  }
}

@immutable
class VotingSubmissionJobsState {
  const VotingSubmissionJobsState({
    this.jobKeys = const [],
    this.startErrorsByRoundId = const {},
  });

  final List<VotingSessionKey> jobKeys;
  final Map<String, VotingMessage> startErrorsByRoundId;

  bool get hasJobs => jobKeys.isNotEmpty;

  VotingMessage? startErrorForRound(String roundId) =>
      startErrorsByRoundId[roundId];

  VotingSubmissionJobsState copyWith({
    List<VotingSessionKey>? jobKeys,
    Map<String, VotingMessage>? startErrorsByRoundId,
  }) {
    return VotingSubmissionJobsState(
      jobKeys: jobKeys ?? this.jobKeys,
      startErrorsByRoundId: startErrorsByRoundId ?? this.startErrorsByRoundId,
    );
  }

  VotingSubmissionJobsState addJobKey(VotingSessionKey key) {
    if (jobKeys.contains(key)) {
      return clearStartError(key.roundId);
    }
    return copyWith(
      jobKeys: [...jobKeys, key],
      startErrorsByRoundId: _withoutStartError(key.roundId),
    );
  }

  VotingSubmissionJobsState setStartError(
    String roundId,
    VotingMessage message,
  ) {
    return copyWith(
      startErrorsByRoundId: {...startErrorsByRoundId, roundId: message},
    );
  }

  VotingSubmissionJobsState clearStartError(String roundId) {
    if (!startErrorsByRoundId.containsKey(roundId)) return this;
    return copyWith(startErrorsByRoundId: _withoutStartError(roundId));
  }

  VotingSubmissionJobsState removeJobKey(VotingSessionKey key) {
    if (!jobKeys.contains(key)) return this;
    return copyWith(
      jobKeys: [
        for (final jobKey in jobKeys)
          if (jobKey != key) jobKey,
      ],
    );
  }

  Map<String, VotingMessage> _withoutStartError(String roundId) {
    return {
      for (final entry in startErrorsByRoundId.entries)
        if (entry.key != roundId) entry.key: entry.value,
    };
  }
}

class VotingSubmissionJobsNotifier extends Notifier<VotingSubmissionJobsState> {
  @override
  VotingSubmissionJobsState build() => const VotingSubmissionJobsState();

  Future<VotingSessionKey?> start(String roundId, {String? accountUuid}) async {
    final String? resolvedAccountUuid;
    try {
      resolvedAccountUuid = accountUuid ?? await _activeAccountUuid();
    } catch (error) {
      state = state.setStartError(roundId, votingMessageForError(error));
      return null;
    }
    if (resolvedAccountUuid == null) {
      state = state.setStartError(
        roundId,
        const VotingNotice(VotingNoticeKind.noActiveAccount),
      );
      return null;
    }

    final key = VotingSessionKey(
      roundId: roundId,
      accountUuid: resolvedAccountUuid,
    );
    state = state.addJobKey(key);
    await ref.read(votingSubmissionJobProvider(key).notifier).start();
    return key;
  }

  Future<void> retry(VotingSessionKey key) async {
    state = state.addJobKey(key);
    await ref.read(votingSubmissionJobProvider(key).notifier).retry();
  }

  /// Commits [key]'s drafted delegation and starts the job that carries the
  /// ballot, all for [key]'s account, the one the review confirmed, whichever
  /// account is active meanwhile. A delegation that keeps a share carries
  /// the kept share's [answers] (choices, every other proposal skipped):
  /// the commit records them with the allocation, because zcash_voting
  /// refuses a commit that keeps ballots without them. One that delegates
  /// everything has no [answers], and answers the delegates override are
  /// dropped.
  ///
  /// Availability is checked again right before the commit, so a pause
  /// stops it with nothing recorded, and a refused commit records nothing.
  /// A commit whose own check stops a delegate refreshes the review's check,
  /// which shows why. Returns what stopped it, or null once the job started.
  Future<ProxySubmitRefusal?> submitProxyBallot({
    required VotingSessionKey key,
    required List<VotingDraftVote> answers,
  }) async {
    final roundId = key.roundId;
    final preview = ref.read(proxyAllocationPreviewProvider(key)).value;
    if (preview == null) return const ProxySubmitFailed();
    final request = ref
        .read(proxyAllocationDraftProvider(key))
        .toRequest(roundId);
    // Held until the job starts, as the review may close meanwhile. The
    // guard keeps account deletion and reset out of the commit's writes until
    // the job holds its own.
    final guards = ref.read(votingSubmissionGuardProvider.notifier);
    final guard = guards.acquire(
      accountUuid: key.accountUuid,
      roundId: roundId,
    );
    final held = [
      ref.listen(proxyDelegatorClientProvider(key), (_, _) {}),
      ref.listen(votingSubmissionSessionProvider(key), (_, _) {}),
    ];
    try {
      final delegator = ref.read(proxyDelegatorClientProvider(key));
      try {
        final availability = await delegator.availability(fresh: true);
        if (availability.kind != ProxyAvailabilityKind.available) {
          return ProxySubmitBlocked(availability);
        }
        await delegator.commit(request, confirmed: preview, answers: answers);
      } catch (error) {
        switch (error) {
          case ProxyDelegationError(kind: ProxyDelegationErrorKind.planChanged):
            ref.invalidate(proxyAllocationPreviewProvider(key));
          case ProxyReviewChangedException() ||
              ProxyDelegationError(kind: ProxyDelegationErrorKind.cannotVerify):
            ref.invalidate(proxyDelegateChecksProvider(key));
        }
        return ProxySubmitFailed(error);
      }
      ref.read(proxyAllocationDraftProvider(key).notifier).clear();
      ref.invalidate(proxyAllocationStatusProvider(key));
      ref.invalidate(proxyAvailabilityProvider(key));
      if (answers.isEmpty) {
        try {
          await ref.read(votingDraftProvider(key).notifier).clearAll();
        } catch (error) {
          debugPrint(
            '[zcash] Voting: delegated ballot draft cleanup failed: $error',
          );
        }
      }
      await start(roundId, accountUuid: key.accountUuid);
      return null;
    } finally {
      guards.release(guard);
      for (final subscription in held) {
        subscription.close();
      }
    }
  }

  Future<void> cancelLedgerSigning(VotingSessionKey key) {
    return ref
        .read(votingSubmissionJobProvider(key).notifier)
        .cancelLedgerSigning();
  }

  void dismiss(VotingSessionKey key) {
    final jobProvider = votingSubmissionJobProvider(key);
    if (ref.read(jobProvider).isInFlight) return;
    ref.read(jobProvider.notifier).dismiss();
    ref.invalidate(votingSessionProvider(key.roundId));
    state = state.removeJobKey(key);
  }

  Future<void> handleKeystoneBatchSignResponse(
    VotingSessionKey key,
    List<int> responseCbor,
  ) {
    return ref
        .read(votingSubmissionJobProvider(key).notifier)
        .handleKeystoneBatchSignResponse(responseCbor);
  }

  Future<void> skipRemainingKeystoneBundles(VotingSessionKey key) {
    return ref
        .read(votingSubmissionJobProvider(key).notifier)
        .skipRemainingKeystoneBundles();
  }

  Future<String?> _activeAccountUuid() async {
    final votingAccountUuid = await ref
        .read(votingActiveAccountUuidProvider)
        .call();
    if (votingAccountUuid != null) return votingAccountUuid;
    final immediate = ref.read(accountProvider).value?.activeAccountUuid;
    if (immediate != null) return immediate;
    return (await ref.read(accountProvider.future)).activeAccountUuid;
  }
}

class VotingKeystoneSigningRound {
  const VotingKeystoneSigningRound._({
    required this.batchRequest,
    required this.requests,
  });

  final KeystoneBatchSigningRequest batchRequest;
  final List<rust_delegate.KeystoneSigningRequest> requests;

  static Future<VotingKeystoneSigningRound> prepare(
    VotingSessionKey key,
    List<rust_delegate.KeystoneSigningRequest> requests,
  ) async {
    final baseRequestId = _votingKeystoneRequestId(key, requests);
    final allMessages = _votingKeystoneBatchMessages(requests);
    final roundCounts = await rust_keystone.zcashSignBatchRoundMessageCounts(
      requestId: baseRequestId,
      messages: keystoneBatchMessageInputs(allMessages),
      maxMessages: _votingKeystoneBatchMaxMessages,
    );
    if (roundCounts.isEmpty || roundCounts.first <= 0) {
      throw StateError('Keystone returned an invalid voting batch plan.');
    }
    final messageCount = roundCounts.first;
    if (messageCount > requests.length) {
      throw StateError('Keystone voting batch plan exceeds the request.');
    }
    final roundRequests = requests.sublist(0, messageCount);
    final batchRequest = await buildPreparedKeystoneBatchSigningRequest(
      requestId: baseRequestId,
      messages: _votingKeystoneBatchMessages(roundRequests),
    );
    return VotingKeystoneSigningRound._(
      batchRequest: batchRequest,
      requests: roundRequests,
    );
  }

  Future<List<VotingKeystoneBatchSignature>> decodeSignatures(
    List<int> responseCbor,
  ) async {
    final decoded = await batchRequest.decodeTypedResponse(responseCbor);
    if (decoded.results.length != requests.length) {
      throw StateError(
        'Keystone returned a different number of voting signatures than requested.',
      );
    }

    final batchSignatures = <VotingKeystoneBatchSignature>[];
    for (var index = 0; index < requests.length; index++) {
      final request = requests[index];
      final result = decoded.results[index];
      // Compact responses carry ordered signature lists without message IDs.
      // Rust checks the request ID and count before restoring request order.
      if (result.sigs.length != 1) {
        throw StateError(
          'Keystone returned signatures that do not match this voting request.',
        );
      }
      final signature = result.sigs.single;
      batchSignatures.add(
        VotingKeystoneBatchSignature(
          bundleIndex: request.bundleIndex,
          pool: signature.pool,
          actionIndex: signature.actionIndex,
          signature: signature.sig,
        ),
      );
    }
    return batchSignatures;
  }
}

class VotingSubmissionJobNotifier extends Notifier<VotingSubmissionJobState> {
  VotingSubmissionJobNotifier(this._key);

  final VotingSessionKey _key;
  VotingSubmissionGuard? _guard;
  ProviderSubscription<AsyncValue<VotingSessionState>>? _sessionSubscription;
  VotingSessionKey? _retainedSessionKey;
  Timer? _completionPollTimer;
  Future<void>? _immediateConfirmationCheck;
  Future<void>? _expiryConfirmationCheck;
  VotingKeystoneSigningRound? _keystoneSigningRound;
  int _nextGeneration = 0;

  @override
  VotingSubmissionJobState build() {
    ref.onDispose(() {
      _completionPollTimer?.cancel();
      _completionPollTimer = null;
      _releaseSessionSubscription();
    });
    return VotingSubmissionJobState(key: _key);
  }

  Future<void> start() async {
    final current = state;
    if (current.hasVisibleJob) return;
    _startJob(_key);
  }

  Future<void> retry() async {
    _releaseGuard();
    _keystoneSigningRound = null;
    state = VotingSubmissionJobState(key: _key);
    _startJob(_key);
  }

  Future<void> cancelLedgerSigning() async {
    final current = state;
    if (current.status != VotingSubmissionJobStatus.waitingForLedger) return;
    final key = current.key;
    if (key == null) return;

    // Invalidate first: a device result racing cancellation cannot be
    // persisted or advance this job after the user has cancelled it.
    final generation = ++_nextGeneration;
    _cancelCompletionPoll();
    _releaseGuard();
    _releaseSessionSubscription();
    _keystoneSigningRound = null;
    state = VotingSubmissionJobState(
      key: key,
      status: VotingSubmissionJobStatus.error,
      generation: generation,
      errorMessage: const VotingNotice(VotingNoticeKind.ledgerCancelled),
    );
    try {
      await ref.read(ledgerOperationCancellerProvider)();
    } catch (error) {
      debugPrint('[zcash] Voting: Ledger cancellation failed: $error');
    }
  }

  void dismiss() {
    if (state.isInFlight) return;
    _cancelCompletionPoll();
    _releaseGuard();
    _releaseSessionSubscription();
    _keystoneSigningRound = null;
    state = VotingSubmissionJobState(key: _key, generation: ++_nextGeneration);
  }

  void _startJob(VotingSessionKey key) {
    _cancelCompletionPoll();
    _replaceGuard(accountUuid: key.accountUuid, roundId: key.roundId);
    _retainSession(key);
    _keystoneSigningRound = null;
    final sessionNotifier = ref.read(
      votingSubmissionSessionProvider(key).notifier,
    );
    sessionNotifier.clearVoteSubmissionProgressForJobStart();
    final generation = ++_nextGeneration;
    state = VotingSubmissionJobState(
      key: key,
      status: VotingSubmissionJobStatus.running,
      generation: generation,
    );
    unawaited(_run(key: key, generation: generation));
  }

  Future<void> handleKeystoneBatchSignResponse(List<int> responseCbor) async {
    final job = state;
    final key = job.key;
    final signingRound = _keystoneSigningRound;
    if (key == null ||
        !job.isInFlight ||
        responseCbor.isEmpty ||
        signingRound == null) {
      return;
    }
    final generation = job.generation;
    final sessionNotifier = ref.read(
      votingSubmissionSessionProvider(key).notifier,
    );
    late final List<VotingKeystoneBatchSignature> batchSignatures;
    try {
      batchSignatures = await signingRound.decodeSignatures(responseCbor);
      if (!_isCurrentJob(key: key, generation: generation)) return;
    } catch (error) {
      if (!_isCurrentJob(key: key, generation: generation)) return;
      await sessionNotifier.reportKeystoneScanError(
        const VotingNotice(VotingNoticeKind.keystoneResultMismatch),
      );
      return;
    }

    try {
      await sessionNotifier.handleKeystoneBatchSignatures(batchSignatures);
      if (!_isCurrentJob(key: key, generation: generation)) return;
      final session = _sessionForJob(key);
      if (session == null) return;
      if (session.phase == VotingSessionPhase.error) {
        _failFromSession(key: key, generation: generation, session: session);
        return;
      }
      final requests = session.keystoneSigningRequests;
      if (requests.isNotEmpty) {
        // Validation and persistence failures are recoverable scan errors. Keep
        // the current request ID and QR so the same Keystone response can be
        // scanned again instead of replacing the active signing round.
        if (session.keystoneScanError != null) return;
        await _updateKeystoneQr(
          key: key,
          generation: generation,
          requests: requests,
        );
        return;
      }
      await _submitAfterHardwareSignatures(
        sessionNotifier,
        key: key,
        generation: generation,
      );
    } catch (error) {
      if (!_isCurrentJob(key: key, generation: generation)) return;
      _failJob(
        key: key,
        generation: generation,
        message: _messageFromError(error),
      );
    }
  }

  Future<void> skipRemainingKeystoneBundles() async {
    final job = state;
    final key = job.key;
    if (key == null || !job.isInFlight) return;
    final generation = job.generation;
    try {
      _setRunning(key: key, generation: generation);
      final sessionNotifier = ref.read(
        votingSubmissionSessionProvider(key).notifier,
      );
      await sessionNotifier.skipRemainingKeystoneBundles();
      if (!_isCurrentJob(key: key, generation: generation)) return;
      final session = _sessionForJob(key);
      if (session?.phase == VotingSessionPhase.error) {
        _failFromSession(key: key, generation: generation, session: session!);
        return;
      }
      await _submitAfterHardwareSignatures(
        sessionNotifier,
        key: key,
        generation: generation,
      );
    } catch (error) {
      if (!_isCurrentJob(key: key, generation: generation)) return;
      _failJob(
        key: key,
        generation: generation,
        message: _messageFromError(error),
      );
    }
  }

  Future<void> _run({
    required VotingSessionKey key,
    required int generation,
  }) async {
    try {
      final sessionProvider = votingSubmissionSessionProvider(key);
      final sessionNotifier = ref.read(sessionProvider.notifier);
      final loadedSession = await ref.read(sessionProvider.future);
      if (!_isCurrentJob(key: key, generation: generation)) return;
      final round = loadedSession.round;
      if (round == null) {
        _failJob(
          key: key,
          generation: generation,
          message: const VotingNotice(VotingNoticeKind.roundDetailsUnavailable),
        );
        return;
      }

      final proposals = proposalsFromRound(round);
      final VotingDraftState draft;
      try {
        draft = await ref
            .read(votingDraftProvider(key).notifier)
            .ensureLoaded();
      } catch (_) {
        if (!_isCurrentJob(key: key, generation: generation)) return;
        final activeSession = await _ensureEligibilityForCompletedSession(
          key: key,
          generation: generation,
          sessionNotifier: sessionNotifier,
          session: loadedSession,
        );
        if (activeSession == null) return;
        if (_canCompleteSessionAfterDraftLoadFailure(activeSession)) {
          _completeJob(key: key, generation: generation);
          return;
        }
        rethrow;
      }
      if (!_isCurrentJob(key: key, generation: generation)) return;
      if (_canCompleteSessionWithoutDraft(loadedSession, draft)) {
        _completeJob(key: key, generation: generation);
        return;
      }
      if (round.voteEndTime == null) {
        _failJob(
          key: key,
          generation: generation,
          message: const VotingNotice(VotingNoticeKind.roundEndTimeUnavailable),
        );
        return;
      }

      await sessionNotifier.ensureWalletReadyForVoting();
      if (!_isCurrentJob(key: key, generation: generation)) return;
      final afterWalletSync = _sessionForJob(key);
      if (afterWalletSync?.phase == VotingSessionPhase.error ||
          afterWalletSync?.phase == VotingSessionPhase.waitingForWalletSync) {
        if (afterWalletSync?.phase == VotingSessionPhase.error) {
          _failFromSession(
            key: key,
            generation: generation,
            session: afterWalletSync!,
          );
        }
        return;
      }

      var activeSession = afterWalletSync ?? loadedSession;
      final completedEligibilitySession =
          await _ensureEligibilityForCompletedSession(
            key: key,
            generation: generation,
            sessionNotifier: sessionNotifier,
            session: activeSession,
          );
      if (completedEligibilitySession == null) return;
      activeSession = completedEligibilitySession;
      if (!draft.isEmpty && !activeSession.hasConfirmedVotingEligibility) {
        await sessionNotifier.ensureVotingEligibility();
        if (!_isCurrentJob(key: key, generation: generation)) return;
        final afterEligibilityCheck = _sessionForJob(key);
        if (afterEligibilityCheck?.phase == VotingSessionPhase.error) {
          _failFromSession(
            key: key,
            generation: generation,
            session: afterEligibilityCheck!,
          );
          return;
        }
        activeSession = afterEligibilityCheck ?? activeSession;
      }
      if (_canCompleteSessionWithoutDraft(activeSession, draft)) {
        _completeJob(key: key, generation: generation);
        return;
      }
      final userDraftVotes = _draftForSession(
        draft,
        activeSession,
      ).toDraftVotes(proposals);
      final recoveredDraftVotes =
          userDraftVotes.isEmpty && _roundPlanHasNoOpenProposals(activeSession)
          ? _draftVotesFromRoundPlan(activeSession.roundPlan, proposals)
          : const <VotingDraftVote>[];
      final draftVotes = userDraftVotes.isNotEmpty
          ? userDraftVotes
          : recoveredDraftVotes;
      final intentProposalIds = userDraftVotes.isNotEmpty
          ? _proposalIdsForDraftIntents(activeSession, proposals)
          : const <int>[];
      final canRecoverWithoutDraft = _canRecoverWithoutDraft(activeSession);
      final canPollDelegationWithoutDraft = _canPollDelegationWithoutDraft(
        activeSession,
      );
      if ((draftVotes.isNotEmpty ||
              _hasRemainingVoteOrShareWork(activeSession) ||
              canPollDelegationWithoutDraft) &&
          !activeSession.hasConfirmedVotingEligibility) {
        await sessionNotifier.ensureVotingEligibility();
        if (!_isCurrentJob(key: key, generation: generation)) return;
        final afterEligibilityCheck = _sessionForJob(key);
        if (afterEligibilityCheck?.phase == VotingSessionPhase.error) {
          _failFromSession(
            key: key,
            generation: generation,
            session: afterEligibilityCheck!,
          );
          return;
        }
        activeSession = afterEligibilityCheck ?? activeSession;
      }
      var needsDelegation = _sessionNeedsDelegation(activeSession);
      var needsDelegationSigning = _sessionNeedsDelegationSigning(
        activeSession,
      );
      if (draftVotes.isEmpty &&
          !canRecoverWithoutDraft &&
          !canPollDelegationWithoutDraft &&
          !_hasProxyWork(activeSession)) {
        _failJob(
          key: key,
          generation: generation,
          message: const VotingNotice(VotingNoticeKind.noVoteChosen),
        );
        return;
      }

      // The ballot is recorded before either account type branches, because
      // the plan every branch below reads is derived from it: the SDK plans a
      // bundle's delegation only while that bundle still has a vote to cast,
      // so a round whose intents are not yet durable reports no delegation
      // work and no bundle needing a signature. A Keystone voter took that as
      // "nothing to sign", showed no QR, and reached the cast with a
      // delegation that now needed a device signature nobody had asked for;
      // a fresh hardware round could not be voted at all.
      //
      // `recordBallotIntents` is idempotent and persists the bundle plan
      // first, so this is also what gives a fresh round the rows the
      // delegation flags are computed from.
      if (draftVotes.isNotEmpty &&
          (needsDelegation || needsDelegationSigning)) {
        await sessionNotifier.recordBallotIntents(
          draftVotes: draftVotes,
          allProposalIds: intentProposalIds,
        );
        if (!_isCurrentJob(key: key, generation: generation)) return;
        final afterIntents = _sessionForJob(key);
        if (afterIntents?.phase == VotingSessionPhase.error) {
          _failFromSession(
            key: key,
            generation: generation,
            session: afterIntents!,
          );
          return;
        }
        activeSession = afterIntents ?? activeSession;
        // Widened, never narrowed: recording the ballot can only add work — a
        // bundle with a vote to cast now owes the delegation that carries it —
        // so a round that already owed delegation still owes it, and a plan
        // that reports less than the pre-ballot one did must not be read as
        // the round having been relieved of it.
        needsDelegation =
            needsDelegation || _sessionNeedsDelegation(activeSession);
        needsDelegationSigning =
            needsDelegationSigning ||
            _sessionNeedsDelegationSigning(activeSession);
      }

      if (activeSession.isHardwareAccount && needsDelegationSigning) {
        _storePendingHardwareState(
          key: key,
          generation: generation,
          draftVotes: draftVotes,
          intentProposalIds: intentProposalIds,
          pendingRecoveryWithoutDraft:
              canRecoverWithoutDraft ||
              canPollDelegationWithoutDraft ||
              _hasProxyWork(activeSession),
        );
        if (activeSession.isLedgerAccount) {
          await _prepareAndSignWithLedger(
            sessionNotifier,
            key: key,
            generation: generation,
          );
        } else {
          await _prepareKeystoneSigning(
            sessionNotifier,
            key: key,
            generation: generation,
          );
        }
        return;
      }

      if (activeSession.isHardwareAccount &&
          (draftVotes.isNotEmpty || needsDelegation)) {
        if (needsDelegation) {
          _storePendingHardwareState(
            key: key,
            generation: generation,
            draftVotes: draftVotes,
            intentProposalIds: intentProposalIds,
            pendingRecoveryWithoutDraft:
                canRecoverWithoutDraft ||
                canPollDelegationWithoutDraft ||
                _hasProxyWork(activeSession),
          );
          await _submitAfterHardwareSignatures(
            sessionNotifier,
            key: key,
            generation: generation,
            signerKind: activeSession.hardwareSignerKind,
          );
        } else {
          await _submitVotesAndShares(
            sessionNotifier,
            key: key,
            generation: generation,
            draftVotes: draftVotes,
            intentProposalIds: intentProposalIds,
            initialSession: activeSession,
          );
        }
        return;
      }
      String? softwareMnemonic;
      LinuxSecretOperationGuard? secretGuard;
      // Gated on `needsDelegation`, not `needsDelegationSigning`: the SDK
      // round driver can need the seed to advance an in-flight delegation,
      // which is why 17ca6f0b7 widened this. The guard follows the same
      // condition as the secret it protects.
      if (!activeSession.isHardwareAccount && needsDelegation) {
        secretGuard = LinuxSecretOperationGuard(
          store: ref.read(linuxSecretOperationStoreProvider),
          coordinator: ref.read(linuxKeyringCoordinatorProvider),
          isRequestCurrent: () =>
              _isCurrentJob(key: key, generation: generation),
          readAccounts: () => ref.read(accountProvider).value,
          accountUuid: key.accountUuid,
        );
        final softwareSecret = await ref
            .read(accountProvider.notifier)
            .getSoftwareWalletSecretForAccount(key.accountUuid);
        if (!_isCurrentJob(key: key, generation: generation)) return;
        secretGuard.check();
        softwareMnemonic = softwareSecret?.encodeForStorage();
        if (softwareMnemonic == null || softwareMnemonic.isEmpty) {
          _failJob(
            key: key,
            generation: generation,
            message: const VotingNotice(
              VotingNoticeKind.softwareAccountRequired,
            ),
            softwareAccountRequired: true,
          );
          return;
        }
      }
      if (needsDelegation) {
        if (!_isCurrentJob(key: key, generation: generation)) return;
        // The ballot is already durable: it is recorded above, before either
        // account type branches, because the delegation work this drives is
        // planned from it.
        secretGuard?.check();
        await sessionNotifier.delegatePendingBundles(
          mnemonic: softwareMnemonic,
        );
        if (!_isCurrentJob(key: key, generation: generation)) return;
        final afterDelegation = _sessionForJob(key);
        if (afterDelegation?.phase == VotingSessionPhase.error) {
          _failFromSession(
            key: key,
            generation: generation,
            session: afterDelegation!,
          );
          return;
        }
        if (_awaitUnlandedProxyBatch(
          key: key,
          generation: generation,
          session: afterDelegation,
        )) {
          return;
        }
        if (_completeJobIfSubmissionDone(
          key: key,
          generation: generation,
          session: afterDelegation,
          requireNoUnconfirmedShares: true,
        )) {
          return;
        }
      }
      final afterDelegation = _sessionForJob(key);
      await _submitVotesAndShares(
        sessionNotifier,
        key: key,
        generation: generation,
        draftVotes: draftVotes,
        intentProposalIds: intentProposalIds,
        initialSession: afterDelegation ?? activeSession,
      );
    } catch (error) {
      if (!_isCurrentJob(key: key, generation: generation)) return;
      _failJob(
        key: key,
        generation: generation,
        message: _messageFromError(error),
      );
    }
  }

  /// Sends an unlanded proxy batch again: after a delegation run, a batch is
  /// left unlanded once the chain refused it. The ballot runs again after
  /// [_refusedProxyBatchResendDelay], until the batch lands or voting ends,
  /// when the job ends as an expired one does. Returns false, doing nothing,
  /// when [session]'s plan has no unlanded batch, as without a proxy
  /// allocation.
  bool _awaitUnlandedProxyBatch({
    required VotingSessionKey key,
    required int generation,
    required VotingSessionState? session,
  }) {
    if (!(session?.roundPlan?.hasUnlandedProxyBatch ?? false)) return false;
    // The progress rows show the refusal, which the plan does not.
    ref.invalidate(proxySubmissionProgressProvider(key));
    final voteEnd = session!.round?.voteEndTime;
    bool closed() => voteEnd != null && !DateTime.now().isBefore(voteEnd);
    if (closed()) {
      _startExpiryConfirmationCheck(key: key, generation: generation);
      return true;
    }
    _cancelCompletionPoll();
    _completionPollTimer = Timer(_refusedProxyBatchResendDelay, () {
      _completionPollTimer = null;
      if (!_isCurrentJob(key: key, generation: generation) ||
          state.status != VotingSubmissionJobStatus.running) {
        return;
      }
      if (closed()) {
        _startExpiryConfirmationCheck(key: key, generation: generation);
      } else {
        unawaited(_run(key: key, generation: generation));
      }
    });
    return true;
  }

  Future<void> _prepareKeystoneSigning(
    VotingSessionNotifier sessionNotifier, {
    required VotingSessionKey key,
    required int generation,
  }) async {
    await sessionNotifier.prepareKeystoneSigning();
    if (!_isCurrentJob(key: key, generation: generation)) return;
    final session = _sessionForJob(key);
    if (session == null) return;
    if (session.phase == VotingSessionPhase.error) {
      _failFromSession(key: key, generation: generation, session: session);
      return;
    }
    final requests = session.keystoneSigningRequests;
    if (requests.isNotEmpty) {
      await _updateKeystoneQr(
        key: key,
        generation: generation,
        requests: requests,
      );
      return;
    }
    await _submitAfterHardwareSignatures(
      sessionNotifier,
      key: key,
      generation: generation,
    );
  }

  Future<void> _prepareAndSignWithLedger(
    VotingSessionNotifier sessionNotifier, {
    required VotingSessionKey key,
    required int generation,
  }) => LedgerConnectionScope().run(() async {
    await sessionNotifier.prepareLedgerSigning();
    if (!_isCurrentJob(key: key, generation: generation)) return;

    int? rebuiltBundle;
    while (true) {
      final session = _sessionForJob(key);
      if (session == null) return;
      if (session.phase == VotingSessionPhase.error) {
        _failFromSession(key: key, generation: generation, session: session);
        return;
      }
      final request = session.ledgerSigningRequest;
      if (request == null) break;

      state = state.copyWith(
        status: VotingSubmissionJobStatus.waitingForLedger,
        ledgerDisplayMemo: request.displayMemo,
        ledgerRequestRebuilt: request.bundleIndex == rebuiltBundle,
        ledgerBundleIndex: request.bundleIndex,
        ledgerBundleCount: request.bundleCount,
        keystoneUrParts: const [],
        keystoneBatchMemos: const [],
        keystoneBatchMessageCount: 0,
        keystoneBatchTotalCount: 0,
        clearKeystoneQrError: true,
        clearErrorMessage: true,
      );

      final List<LedgerVotingSignature> signatures;
      try {
        signatures = await ref.read(ledgerVotingPcztSignerProvider)(
          key.accountUuid,
          request.redactedPcztBytes,
        );
      } catch (error) {
        if (!_isCurrentJob(key: key, generation: generation)) return;
        if (error is LedgerIronwoodDataRejected &&
            rebuiltBundle != request.bundleIndex) {
          try {
            final repaired = await sessionNotifier
                .recoverRejectedLedgerDelegation(
                  bundleIndex: request.bundleIndex,
                  rejectedSighash: request.pcztSighash,
                  isCurrentJob: () =>
                      _isCurrentJob(key: key, generation: generation),
                );
            if (repaired) {
              rebuiltBundle = request.bundleIndex;
              continue;
            }
          } catch (repairError) {
            if (!_isCurrentJob(key: key, generation: generation)) return;
            final cause = votingRustExceptionOf(repairError) ?? repairError;
            _failJob(
              key: key,
              generation: generation,
              message: _messageFromError(cause),
              retryable: isRetryableVotingError(cause),
            );
            return;
          }
          if (!_isCurrentJob(key: key, generation: generation)) return;
        }
        _failJob(
          key: key,
          generation: generation,
          message: VotingLedgerFailure(
            error,
            networkName: ref.read(rpcEndpointProvider).networkName,
          ),
          retryable: LedgerRequestFailure.fromError(error).retryable,
        );
        return;
      }
      if (!_isCurrentJob(key: key, generation: generation)) return;
      await sessionNotifier.handleLedgerSignatures(signatures);
      if (!_isCurrentJob(key: key, generation: generation)) return;
    }

    await _submitAfterHardwareSignatures(
      sessionNotifier,
      key: key,
      generation: generation,
      signerKind: HardwareSignerKind.ledger,
    );
  });

  Future<void> _updateKeystoneQr({
    required VotingSessionKey key,
    required int generation,
    required List<rust_delegate.KeystoneSigningRequest> requests,
  }) async {
    if (!_isCurrentJob(key: key, generation: generation)) return;
    if (requests.isEmpty) {
      throw const VotingMessageException(
        VotingNotice(VotingNoticeKind.keystoneNoSigningRequest),
      );
    }
    _keystoneSigningRound = null;
    state = state.copyWith(
      status: VotingSubmissionJobStatus.waitingForKeystone,
      clearLedgerDisplayMemo: true,
      clearLedgerBundleIndex: true,
      ledgerBundleCount: 0,
      keystoneUrParts: const [],
      keystoneBatchMemos: const [],
      keystoneBatchMessageCount: 0,
      keystoneBatchTotalCount: requests.length,
      clearKeystoneQrError: true,
    );
    try {
      final round = await VotingKeystoneSigningRound.prepare(key, requests);
      if (!_isCurrentJob(key: key, generation: generation)) return;
      _keystoneSigningRound = round;
      final roundRequests = round.requests;
      state = state.copyWith(
        status: VotingSubmissionJobStatus.waitingForKeystone,
        keystoneUrParts: round.batchRequest.urParts,
        keystoneBatchMemos: [
          for (final request in roundRequests)
            VotingKeystoneBatchMemo(
              bundleIndex: request.bundleIndex,
              bundleCount: request.bundleCount,
              displayMemo: request.displayMemo,
            ),
        ],
        keystoneBatchMessageCount: roundRequests.length,
        keystoneBatchTotalCount: requests.length,
        clearKeystoneQrError: true,
      );
    } catch (error) {
      if (!_isCurrentJob(key: key, generation: generation)) return;
      _failJob(
        key: key,
        generation: generation,
        message: VotingKeystoneQrFailure(_messageFromError(error)),
      );
    }
  }

  Future<void> _submitAfterHardwareSignatures(
    VotingSessionNotifier sessionNotifier, {
    required VotingSessionKey key,
    required int generation,
    HardwareSignerKind? signerKind,
  }) async {
    if (!_isCurrentJob(key: key, generation: generation)) return;
    final draftVotes = state.pendingDraftVotes;
    if (draftVotes == null ||
        (draftVotes.isEmpty && !state.pendingRecoveryWithoutDraft)) {
      _failJob(
        key: key,
        generation: generation,
        message: const VotingNotice(VotingNoticeKind.noVoteChosen),
      );
      return;
    }
    _setRunning(key: key, generation: generation);
    final beforeDelegation = _sessionForJob(key);
    if (_sessionNeedsDelegation(beforeDelegation)) {
      if (signerKind == HardwareSignerKind.ledger) {
        await sessionNotifier.delegatePendingBundlesWithLedgerSignatures();
      } else {
        await sessionNotifier.delegatePendingBundlesWithKeystoneSignatures();
      }
      if (!_isCurrentJob(key: key, generation: generation)) return;
      final afterDelegation = _sessionForJob(key);
      if (afterDelegation?.phase == VotingSessionPhase.error) {
        _failFromSession(
          key: key,
          generation: generation,
          session: afterDelegation!,
        );
        return;
      }
      if (_awaitUnlandedProxyBatch(
        key: key,
        generation: generation,
        session: afterDelegation,
      )) {
        return;
      }
      if (_completeJobIfSubmissionDone(
        key: key,
        generation: generation,
        session: afterDelegation,
        requireNoUnconfirmedShares: true,
      )) {
        return;
      }
      await _submitVotesAndShares(
        sessionNotifier,
        key: key,
        generation: generation,
        draftVotes: draftVotes,
        intentProposalIds: state.pendingProposalIds,
        initialSession: afterDelegation ?? beforeDelegation,
      );
      return;
    }
    await _submitVotesAndShares(
      sessionNotifier,
      key: key,
      generation: generation,
      draftVotes: draftVotes,
      intentProposalIds: state.pendingProposalIds,
      initialSession: beforeDelegation,
    );
  }

  Future<void> _submitVotesAndShares(
    VotingSessionNotifier sessionNotifier, {
    required VotingSessionKey key,
    required int generation,
    required List<VotingDraftVote> draftVotes,
    required List<int> intentProposalIds,
    VotingSessionState? initialSession,
  }) async {
    if (!_isCurrentJob(key: key, generation: generation)) return;
    var votePollingSession = _sessionForJob(key) ?? initialSession;
    final canContinueWithoutDraft =
        votePollingSession != null &&
        (_canRecoverWithoutDraft(votePollingSession) ||
            _canPollDelegationWithoutDraft(votePollingSession) ||
            _hasCompletedSubmissionArtifacts(votePollingSession) ||
            _hasProxyWork(votePollingSession));
    if (draftVotes.isEmpty &&
        (votePollingSession == null || !canContinueWithoutDraft)) {
      _failJob(
        key: key,
        generation: generation,
        message: const VotingNotice(VotingNoticeKind.noVoteChosen),
      );
      return;
    }
    final hasVoteOrShareWork =
        draftVotes.isNotEmpty ||
        (votePollingSession != null &&
            _hasRemainingVoteOrShareWork(votePollingSession));
    if (hasVoteOrShareWork &&
        !(votePollingSession?.hasConfirmedVotingEligibility ?? false)) {
      await sessionNotifier.ensureVotingEligibility();
      if (!_isCurrentJob(key: key, generation: generation)) return;
      final afterEligibilityCheck = _sessionForJob(key);
      if (afterEligibilityCheck?.phase == VotingSessionPhase.error) {
        _failFromSession(
          key: key,
          generation: generation,
          session: afterEligibilityCheck!,
        );
        return;
      }
      votePollingSession = afterEligibilityCheck ?? votePollingSession;
    }
    if (draftVotes.isNotEmpty || _sessionNeedsVotePolling(votePollingSession)) {
      await sessionNotifier.castVotes(
        draftVotes: draftVotes,
        allProposalIds: intentProposalIds,
      );
    }
    if (!_isCurrentJob(key: key, generation: generation)) return;
    var done = _sessionForJob(key);
    if (done?.phase == VotingSessionPhase.error) {
      _failFromSession(key: key, generation: generation, session: done!);
      return;
    }
    if (done != null) {
      final completedEligibilitySession =
          await _ensureEligibilityForCompletedSession(
            key: key,
            generation: generation,
            sessionNotifier: sessionNotifier,
            session: done,
          );
      if (completedEligibilitySession == null) return;
      done = completedEligibilitySession;
    }
    if (_canCompleteSubmission(done)) {
      _completeJob(key: key, generation: generation);
      return;
    }
    if (done != null && _hasRemainingVoteOrShareWork(done)) {
      // Shares with no definite placement are still recovery work, but the SDK
      // drives it now: starting the run returns immediately and this poll sees
      // placement progress on its next tick. Awaiting instead would block the
      // job for as long as the round has shares to track.
      await sessionNotifier.startShareTracking();
    } else {
      // Once all shares are placed, finalization depends only on the
      // designated immediate share, which answers without waiting for the
      // tracking cadence.
      await sessionNotifier.refreshImmediateShareConfirmation();
    }
    if (!_isCurrentJob(key: key, generation: generation)) return;
    done = _sessionForJob(key);
    if (done?.phase == VotingSessionPhase.error) {
      _failFromSession(key: key, generation: generation, session: done!);
      return;
    }
    if (done != null) {
      final completedEligibilitySession =
          await _ensureEligibilityForCompletedSession(
            key: key,
            generation: generation,
            sessionNotifier: sessionNotifier,
            session: done,
          );
      if (completedEligibilitySession == null) return;
      done = completedEligibilitySession;
    }
    if (!_canCompleteSubmission(done)) {
      if (_hasExpiredUnconfirmedImmediateShare(done)) {
        _startExpiryConfirmationCheck(key: key, generation: generation);
        return;
      }
      _scheduleCompletionPoll(key: key, generation: generation);
      return;
    }
    _completeJob(key: key, generation: generation);
  }

  void _storePendingHardwareState({
    required VotingSessionKey key,
    required int generation,
    required List<VotingDraftVote> draftVotes,
    required List<int> intentProposalIds,
    required bool pendingRecoveryWithoutDraft,
  }) {
    if (!_isCurrentJob(key: key, generation: generation)) return;
    state = state.copyWith(
      pendingDraftVotes: draftVotes,
      pendingProposalIds: intentProposalIds,
      pendingRecoveryWithoutDraft: pendingRecoveryWithoutDraft,
    );
  }

  void _setRunning({required VotingSessionKey key, required int generation}) {
    if (!_isCurrentJob(key: key, generation: generation)) return;
    _keystoneSigningRound = null;
    state = state.copyWith(
      status: VotingSubmissionJobStatus.running,
      clearLedgerDisplayMemo: true,
      clearLedgerBundleIndex: true,
      ledgerBundleCount: 0,
      keystoneUrParts: const [],
      keystoneBatchMemos: const [],
      keystoneBatchMessageCount: 0,
      keystoneBatchTotalCount: 0,
      clearKeystoneQrError: true,
      clearErrorMessage: true,
    );
  }

  void _completeJob({required VotingSessionKey key, required int generation}) {
    if (!_isCurrentJob(key: key, generation: generation)) return;
    _cancelCompletionPoll();
    // Register live helper-share tracking before releasing the submission
    // guard. Account delete/reset drain through the registry; they must not
    // observe an unguarded in-flight pass.
    _pinLiveShareTracking(key);
    _releaseGuard();
    _releaseSessionSubscription();
    ref.invalidate(votingSessionProvider(key.roundId));
    // Share tracking may have moved the round's committed delegation on
    // since any read of it, so the round's status reads it again.
    if (_sessionForJob(key)?.roundPlan?.hasProxyAllocation ?? false) {
      ref.invalidate(proxyAllocationStatusProvider(key));
    }
    _keystoneSigningRound = null;
    state = state.copyWith(
      status: VotingSubmissionJobStatus.complete,
      clearErrorMessage: true,
      softwareAccountRequired: false,
      keystoneUrParts: const [],
      keystoneBatchMemos: const [],
      keystoneBatchMessageCount: 0,
      keystoneBatchTotalCount: 0,
      clearKeystoneQrError: true,
      clearPendingDraftVotes: true,
      pendingProposalIds: const [],
      pendingRecoveryWithoutDraft: false,
    );
  }

  void _failFromSession({
    required VotingSessionKey key,
    required int generation,
    required VotingSessionState session,
  }) {
    _failJob(
      key: key,
      generation: generation,
      message:
          _statusErrorMessage(session) ??
          const VotingNotice(VotingNoticeKind.statusGeneric),
    );
  }

  void _failJob({
    required VotingSessionKey key,
    required int generation,
    required VotingMessage message,
    bool retryable = true,
    bool softwareAccountRequired = false,
  }) {
    if (!_isCurrentJob(key: key, generation: generation)) return;
    _cancelCompletionPoll();
    _releaseGuard();
    _releaseSessionSubscription();
    _keystoneSigningRound = null;
    state = state.copyWith(
      status: VotingSubmissionJobStatus.error,
      errorMessage: message,
      retryable: retryable,
      softwareAccountRequired: softwareAccountRequired,
      keystoneUrParts: const [],
      keystoneBatchMemos: const [],
      keystoneBatchMessageCount: 0,
      keystoneBatchTotalCount: 0,
      clearKeystoneQrError: true,
      clearPendingDraftVotes: true,
      pendingProposalIds: const [],
      pendingRecoveryWithoutDraft: false,
    );
  }

  VotingSessionState? _sessionForJob(VotingSessionKey key) {
    final session = ref.read(votingSubmissionSessionProvider(key)).value;
    if (session?.accountUuid != key.accountUuid) return null;
    return session;
  }

  bool _isCurrentJob({required VotingSessionKey key, required int generation}) {
    if (!ref.mounted) return false;
    final current = state;
    return current.generation == generation && current.key == key;
  }

  void _replaceGuard({required String accountUuid, required String roundId}) {
    _releaseGuard();
    _guard = ref
        .read(votingSubmissionGuardProvider.notifier)
        .acquire(accountUuid: accountUuid, roundId: roundId);
  }

  void _retainSession(VotingSessionKey key) {
    if (_retainedSessionKey == key && _sessionSubscription != null) return;
    _releaseSessionSubscription();
    _retainedSessionKey = key;
    // Keep the session provider alive while the background job owns submission.
    _sessionSubscription = ref.listen<AsyncValue<VotingSessionState>>(
      votingSubmissionSessionProvider(key),
      (_, _) {},
      fireImmediately: true,
    );
  }

  void _releaseSessionSubscription() {
    _sessionSubscription?.close();
    _sessionSubscription = null;
    _retainedSessionKey = null;
  }

  void _releaseGuard() {
    final guard = _guard;
    if (guard == null) return;
    _guard = null;
    ref.read(votingSubmissionGuardProvider.notifier).release(guard);
  }

  void _pinLiveShareTracking(VotingSessionKey key) {
    final hasUnconfirmedShares =
        _sessionForJob(key)?.roundPlan?.hasUnconfirmedShares ?? false;
    if (!hasUnconfirmedShares) return;
    final sessionNotifier = ref.read(
      votingSubmissionSessionProvider(key).notifier,
    );
    sessionNotifier.pinAutomaticShareTracking();
    // Helper reveal is background work. Awaiting it in the job keeps the
    // status screen on "Finalizing submission" for accepted-but-unrevealed
    // shares. The registry, not the job guard, is the drain barrier.
    unawaited(
      sessionNotifier.startShareTracking().catchError((
        Object error,
        StackTrace stack,
      ) {
        debugPrint(
          '[zcash] Voting: background share tracking failed: $error\n$stack',
        );
      }),
    );
  }

  void _scheduleCompletionPoll({
    required VotingSessionKey key,
    required int generation,
  }) {
    _completionPollTimer?.cancel();
    _completionPollTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!_isCurrentJob(key: key, generation: generation) ||
          !state.isInFlight) {
        timer.cancel();
        if (identical(_completionPollTimer, timer)) _completionPollTimer = null;
        return;
      }
      final session = _sessionForJob(key);
      if (session?.phase == VotingSessionPhase.error) {
        _failFromSession(key: key, generation: generation, session: session!);
        return;
      }
      if (_canCompleteSubmission(session)) {
        _completeJob(key: key, generation: generation);
        return;
      }
      if (_hasExpiredUnconfirmedImmediateShare(session)) {
        _startExpiryConfirmationCheck(key: key, generation: generation);
        return;
      }
      _startImmediateConfirmationCheck(key: key, generation: generation);
    });
  }

  void _startImmediateConfirmationCheck({
    required VotingSessionKey key,
    required int generation,
  }) {
    if (_immediateConfirmationCheck != null) return;
    late final Future<void> check;
    check =
        _refreshImmediateShareForCompletion(
          key: key,
          generation: generation,
        ).whenComplete(() {
          if (identical(_immediateConfirmationCheck, check)) {
            _immediateConfirmationCheck = null;
          }
        });
    _immediateConfirmationCheck = check;
    unawaited(check);
  }

  Future<void> _refreshImmediateShareForCompletion({
    required VotingSessionKey key,
    required int generation,
  }) async {
    try {
      await ref
          .read(votingSubmissionSessionProvider(key).notifier)
          .refreshImmediateShareConfirmation();
    } catch (error, stackTrace) {
      debugPrint(
        '[zcash] Voting: immediate-share confirmation check failed: '
        '$error\n$stackTrace',
      );
    }
    if (!_isCurrentJob(key: key, generation: generation)) return;
    final session = _sessionForJob(key);
    if (_canCompleteSubmission(session)) {
      _completeJob(key: key, generation: generation);
    }
  }

  void _startExpiryConfirmationCheck({
    required VotingSessionKey key,
    required int generation,
  }) {
    if (_expiryConfirmationCheck != null ||
        _immediateConfirmationCheck != null) {
      return;
    }
    _cancelCompletionPoll();
    late final Future<void> check;
    check =
        _refreshImmediateShareBeforeExpiryFailure(
          key: key,
          generation: generation,
        ).whenComplete(() {
          if (identical(_expiryConfirmationCheck, check)) {
            _expiryConfirmationCheck = null;
          }
        });
    _expiryConfirmationCheck = check;
    unawaited(check);
  }

  /// The final checks once `vote_end` passed with the immediate share
  /// unconfirmed or the round's proxy work unsettled: the immediate share,
  /// or for a round the delegates took whole the DC shares sent at once, are
  /// confirmed if the helpers revealed them, then the job completes, or
  /// fails as not counted when a delegation was not handed off by the vote
  /// end, or as expired.
  Future<void> _refreshImmediateShareBeforeExpiryFailure({
    required VotingSessionKey key,
    required int generation,
  }) async {
    var confirmed = false;
    try {
      confirmed = await ref
          .read(votingSubmissionSessionProvider(key).notifier)
          .refreshImmediateShareConfirmation();
    } catch (error, stackTrace) {
      debugPrint(
        '[zcash] Voting: final immediate-share confirmation failed: '
        '$error\n$stackTrace',
      );
    }
    if (!_isCurrentJob(key: key, generation: generation)) return;
    final session = _sessionForJob(key);
    if ((confirmed && !_hasProxyWork(session)) ||
        _canCompleteSubmission(session)) {
      _completeJob(key: key, generation: generation);
      return;
    }
    if (_hasProxyWork(session)) {
      _failJob(
        key: key,
        generation: generation,
        message: const VotingNotice(VotingNoticeKind.proxyNotCounted),
      );
      return;
    }
    _failForExpiredImmediateShare(key: key, generation: generation);
  }

  void _cancelCompletionPoll() {
    _completionPollTimer?.cancel();
    _completionPollTimer = null;
  }

  /// Whether the ballot is done: eligibility confirmed, every vote and
  /// share submitted, the round's immediate share confirmed, and, when the
  /// round has a proxy allocation, its proxy work settled too.
  bool _canCompleteSubmission(VotingSessionState? session) {
    if (session == null) return false;
    return session.hasConfirmedVotingEligibility &&
        _hasCompletedSubmissionArtifacts(session) &&
        hasConfirmedImmediateShare(session.roundPlan) &&
        !_hasProxyWork(session);
  }

  /// Whether [session]'s round still owes proxy delegation work: a batch to
  /// land, or a landed DC's shares to hand off. Only a proxy allocation owes
  /// any, so for a direct vote this is false.
  bool _hasProxyWork(VotingSessionState? session) =>
      session?.roundPlan?.hasProxyWork ?? false;

  /// Whether `vote_end` passed with the round's immediate share unconfirmed
  /// or its proxy work unsettled.
  bool _hasExpiredUnconfirmedImmediateShare(
    VotingSessionState? session, {
    DateTime? now,
  }) {
    if (session == null ||
        (hasConfirmedImmediateShare(session.roundPlan) &&
            !_hasProxyWork(session))) {
      return false;
    }
    final voteEnd = session.round?.voteEndTime;
    return voteEnd != null && !(now ?? DateTime.now()).isBefore(voteEnd);
  }

  void _failForExpiredImmediateShare({
    required VotingSessionKey key,
    required int generation,
  }) {
    _failJob(
      key: key,
      generation: generation,
      message: const VotingNotice(VotingNoticeKind.immediateShareExpired),
    );
  }

  Future<VotingSessionState?> _ensureEligibilityForCompletedSession({
    required VotingSessionKey key,
    required int generation,
    required VotingSessionNotifier sessionNotifier,
    required VotingSessionState session,
  }) async {
    if (session.hasConfirmedVotingEligibility ||
        !_hasCompletedSubmissionArtifacts(session)) {
      return session;
    }
    await sessionNotifier.ensureVotingEligibility();
    if (!_isCurrentJob(key: key, generation: generation)) return null;
    final afterEligibilityCheck = _sessionForJob(key);
    if (afterEligibilityCheck?.phase == VotingSessionPhase.error) {
      _failFromSession(
        key: key,
        generation: generation,
        session: afterEligibilityCheck!,
      );
      return null;
    }
    return afterEligibilityCheck ?? session;
  }

  /// Whether the ballot's votes and shares are all submitted. A round with
  /// nothing left to vote has no ballot to submit, so only its remaining
  /// work counts.
  bool _hasCompletedSubmissionArtifacts(VotingSessionState? session) {
    if (session == null) return false;
    return (hasCompletedVoteForDisplay(session.roundPlan) ||
            roundPlanNothingLeftToVote(session.roundPlan)) &&
        !_hasRemainingVoteOrShareWork(session);
  }

  bool _completeJobIfSubmissionDone({
    required VotingSessionKey key,
    required int generation,
    required VotingSessionState? session,
    bool requireNoUnconfirmedShares = false,
  }) {
    if (requireNoUnconfirmedShares &&
        (session?.roundPlan?.hasUnconfirmedShares ?? false)) {
      return false;
    }
    if (!_canCompleteSubmission(session)) return false;
    _completeJob(key: key, generation: generation);
    return true;
  }

  bool _canCompleteSessionWithoutDraft(
    VotingSessionState session,
    VotingDraftState draft,
  ) {
    if (!_canCompleteSubmission(session)) return false;
    if (draft.isEmpty) return true;
    final roundPlan = session.roundPlan;
    if (roundPlan == null) return false;
    final openProposalIds = roundPlan.openProposals.toSet();
    return draft.choices.keys.every(
      (proposalId) => !openProposalIds.contains(proposalId),
    );
  }

  bool _canCompleteSessionAfterDraftLoadFailure(VotingSessionState session) {
    return _canCompleteSubmission(session) &&
        _roundPlanHasNoOpenProposals(session);
  }

  VotingDraftState _draftForSession(
    VotingDraftState draft,
    VotingSessionState session,
  ) {
    final roundPlan = session.roundPlan;
    if (roundPlan == null) return draft;
    final openProposalIds = roundPlan.openProposals.toSet();
    return VotingDraftState(
      choices: {
        for (final entry in draft.choices.entries)
          if (openProposalIds.contains(entry.key)) entry.key: entry.value,
      },
    );
  }

  List<int> _proposalIdsForDraftIntents(
    VotingSessionState session,
    List<VotingProposalView> proposals,
  ) {
    final proposalIds = proposals.map((proposal) => proposal.id).toList();
    final roundPlan = session.roundPlan;
    if (roundPlan == null) return proposalIds;
    final openProposalIds = roundPlan.openProposals.toSet();
    return [
      for (final proposalId in proposalIds)
        if (openProposalIds.contains(proposalId)) proposalId,
    ];
  }

  VotingMessage _messageFromError(Object error) => votingMessageForError(error);

  VotingMessage? _statusErrorMessage(VotingSessionState state) {
    final error = state.error;
    if (error != null) return normalizedVotingMessage(error.message);
    if (state.phase != VotingSessionPhase.error) return null;
    return const VotingNotice(VotingNoticeKind.statusGeneric);
  }

  bool _canRecoverWithoutDraft(VotingSessionState session) {
    final roundPlan = session.roundPlan;
    return roundPlan != null &&
        _roundPlanHasNoOpenProposals(session) &&
        roundPlan.hasRecoverableVoteOrShareWork;
  }

  bool _roundPlanHasNoOpenProposals(VotingSessionState session) {
    final roundPlan = session.roundPlan;
    return roundPlan != null && roundPlan.openProposals.isEmpty;
  }

  bool _hasRemainingVoteOrShareWork(VotingSessionState session) {
    return session.roundPlan?.hasRemainingVoteOrShareWork ?? false;
  }

  /// Whether delegation work can continue without ballot choices.
  ///
  /// A delegation already on the wire is driven to its chain outcome
  /// regardless of the draft. A bundle that has not been sent yet is not: the
  /// round's ballot comes first, so a round with any unsigned bundle left
  /// still asks for a vote.
  ///
  /// The in-flight flag is read on its own rather than through
  /// `needsDelegationSigning`, which the SDK also sets for an in-flight
  /// delegation because advancing one re-signs it.
  bool _canPollDelegationWithoutDraft(VotingSessionState session) {
    final roundPlan = session.roundPlan;
    if (roundPlan == null || !roundPlan.hasInFlightDelegation) return false;
    // A submission the chain-submission lifecycle owns — submitting, tracking,
    // or recovering — already carries its signature, so it is not signing work
    // standing between this round and a poll. The planner says so itself: a
    // bundle in that state is planned as an advance, never as a delegation to
    // produce, so it is absent here. This used to be filtered out by phase in
    // Dart, which is what left a rejected delegation unable to be retried
    // without re-picking every vote when the filter and the planner disagreed.
    return delegationBundleIndexesNeedingSigning(roundPlan).isEmpty;
  }

  /// Whether this session still owes delegation work.
  ///
  /// A bundle the plan lists any delegation step for — including one already
  /// on the wire, which is advanced to its chain outcome regardless of the
  /// draft — or a round whose bundles have not been set up yet.
  ///
  /// [_canPollDelegationWithoutDraft] is deliberately not consulted here: it
  /// requires an in-flight delegation, which already makes
  /// [_planNeedsDelegation] true, so it could only ever agree. It answers a
  /// different question — whether work may proceed with no ballot choices —
  /// and is asked where that is what the caller needs to know.
  ///
  /// A proxy batch not landed yet is delegation work too: the delegation
  /// run proves, signs and sends it, and a refused one again after it.
  bool _sessionNeedsDelegation(VotingSessionState? session) {
    final roundPlan = session?.roundPlan;
    return _planNeedsDelegation(roundPlan) ||
        roundPlanNeedsDraftSetup(roundPlan) ||
        (roundPlan?.hasUnlandedProxyBatch ?? false);
  }

  bool _sessionNeedsDelegationSigning(VotingSessionState session) {
    final roundPlan = session.roundPlan;
    return roundPlan != null &&
        (roundPlan.needsDelegationSigning ||
            roundPlanNeedsDraftSetup(roundPlan));
  }

  bool _sessionNeedsVotePolling(VotingSessionState? session) {
    if (session == null) return false;
    return _planNeedsVotePolling(session.roundPlan);
  }

  bool _planNeedsDelegation(rust_wire.RoundPlanView? roundPlan) {
    if (roundPlan == null) return false;
    // Both flags are the planner's own summary, so this is reading its answer
    // rather than restating its rules. `delegationBundlesNeedingWork` covers
    // the same three step kinds and is the per-bundle form, but a round-level
    // question is better asked at the round level: the bundle list is for code
    // that acts on a particular bundle.
    return roundPlan.needsDelegationSigning || roundPlan.hasInFlightDelegation;
  }

  /// Whether vote work remains for the casts to drive. A landed DC's shares
  /// are share tracking's, so a round with a proxy allocation casts only for
  /// a vote's own steps.
  bool _planNeedsVotePolling(rust_wire.RoundPlanView? roundPlan) {
    if (roundPlan?.hasProxyAllocation ?? false) {
      return roundPlan!.needsVotePolling &&
          roundPlan.nextSteps.any(isVoteNextStep);
    }
    return roundPlan?.needsVotePolling ?? false;
  }

  List<VotingDraftVote> _draftVotesFromRoundPlan(
    rust_wire.RoundPlanView? roundPlan,
    List<VotingProposalView> proposals,
  ) {
    if (roundPlan == null) return const [];
    final choicesByProposal = <int, int>{};
    for (final step in roundPlan.nextSteps) {
      if (step.kind != rust_wire.NextStepKind.castVote) continue;
      choicesByProposal.putIfAbsent(step.proposalId, () => step.choice);
    }
    if (choicesByProposal.isEmpty) return const [];
    return [
      for (final proposal in proposals)
        if (choicesByProposal[proposal.id] != null)
          VotingDraftVote(
            proposalId: proposal.id,
            choice: choicesByProposal[proposal.id]!,
            numOptions: proposal.options.length,
          ),
    ];
  }
}

const _votingKeystoneBatchMaxMessages = 40;

String _votingKeystoneMessageId(int bundleIndex) =>
    'voting-bundle-$bundleIndex';

String _votingKeystoneRequestId(
  VotingSessionKey key,
  List<rust_delegate.KeystoneSigningRequest> requests,
) {
  final material = <int>[
    ...utf8.encode('vizor-voting-batch-v1'),
    0,
    ...utf8.encode(key.accountUuid),
    0,
    ...utf8.encode(key.roundId),
  ];
  for (final request in requests) {
    material
      ..add(0)
      ..addAll(utf8.encode(request.bundleIndex.toString()))
      ..add(0)
      ..addAll(request.pcztSighash);
  }
  return 'vizor-vote-${sha256.convert(material)}';
}

List<KeystonePreparedBatchMessage> _votingKeystoneBatchMessages(
  List<rust_delegate.KeystoneSigningRequest> requests,
) => [
  for (final request in requests)
    KeystonePreparedBatchMessage(
      id: _votingKeystoneMessageId(request.bundleIndex),
      redactedPczt: request.redactedPcztBytes,
      expectedSignatureCount: 1,
    ),
];

final votingSubmissionJobsProvider =
    NotifierProvider<VotingSubmissionJobsNotifier, VotingSubmissionJobsState>(
      VotingSubmissionJobsNotifier.new,
    );

final votingSubmissionJobProvider =
    NotifierProvider.family<
      VotingSubmissionJobNotifier,
      VotingSubmissionJobState,
      VotingSessionKey
    >(VotingSubmissionJobNotifier.new);

final votingSubmissionJobSessionProvider = Provider.autoDispose
    .family<AsyncValue<VotingSessionState>, VotingSessionKey>((ref, key) {
      return ref.watch(votingSubmissionSessionProvider(key));
    });
