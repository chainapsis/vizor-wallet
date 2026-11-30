import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/security/software_wallet_secret.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_signing_service.dart';
import 'package:zcash_wallet/src/features/voting/proxy/proxy_delegation_models.dart';
import 'package:zcash_wallet/src/features/voting/proxy/proxy_delegation_providers.dart';
import 'package:zcash_wallet/src/features/voting/voting_message.dart';
import 'package:zcash_wallet/src/features/voting/voting_flow_models.dart';
import 'package:zcash_wallet/src/features/voting/voting_resume_plan.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/voting/voting_service_providers.dart';
import 'package:zcash_wallet/src/providers/voting/voting_session_provider.dart';
import 'package:zcash_wallet/src/providers/voting/voting_state.dart';
import 'package:zcash_wallet/src/providers/voting/voting_submission_job_provider.dart';
import 'package:zcash_wallet/src/rust/third_party/zcash_voting/delegate.dart'
    as rust_delegate;
import 'package:zcash_wallet/src/rust/third_party/zcash_voting/share_policy.dart'
    as rust_share_policy;
import 'package:zcash_wallet/src/rust/third_party/zcash_voting/wire.dart'
    as rust_wire;

import '../../features/voting/proxy/support/proxy_test_harness.dart'
    show MemoryVotingDrafts;
import '../../features/voting/round_plan_test_utils.dart';
import '../../features/voting/proxy/support/proxy_values.dart';

const _roundId =
    'abababababababababababababababababababababababababababababababab';
const _key = VotingSessionKey(roundId: _roundId, accountUuid: 'account-1');

/// The round's vote end, in unix seconds.
const _voteEndSeconds = 1792000000;
final _voteEnd = DateTime.fromMillisecondsSinceEpoch(_voteEndSeconds * 1000);

/// A plan owing proxy work on bundle 0: [steps], with bundle 0's
/// registration confirmed so no proof of it is due, and the delegates
/// holding all of it unless [nothingLeft] is false. With [revealConfirmed]
/// set, slot 0's share 0 went out at once and stands for the round's
/// immediate share.
rust_wire.RoundPlanView _proxyPlan(
  List<rust_wire.NextStepView> steps, {
  Set<int> signing = const {},
  bool nothingLeft = true,
  bool? revealConfirmed,
}) => apiRoundPlan(
  roundId: _roundId,
  pendingRecovery: steps.isNotEmpty,
  nextSteps: steps,
  openProposals: Uint32List(0),
  allDecided: !nothingLeft,
  hasUnconfirmedShares: false,
  recoveredVoteWork: const [],
  delegationStatuses: const [
    rust_wire.DelegationStatusView(
      bundleIndex: 0,
      phase: rust_wire.WorkflowPhaseView.confirmed,
      terminal: false,
    ),
  ],
  proxySigningBundles: signing,
  fullyDelegatedBundles: nothingLeft ? const [0] : const [],
  nothingLeftToVote: nothingLeft,
  // The committed allocation's batch.
  proxyBatches: const [
    rust_wire.ProxyBatchStatusView(
      bundleIndex: 0,
      stage: rust_wire.ProxyBatchStageView.landed,
    ),
  ],
  immediateShareKey: revealConfirmed == null
      ? null
      : const rust_share_policy.ImmediateShareKey(
          bundleIndex: 0,
          proposalId: 0,
          shareIndex: 0,
        ),
  immediateShareConfirmed: revealConfirmed ?? false,
  immediateDcShares: [
    if (revealConfirmed == false)
      const rust_wire.ShareKeyView(
        bundleIndex: 0,
        proposalId: 0,
        shareIndex: 0,
        dcSlot: 0,
      ),
  ],
);

/// A DC share delivery step for slot 0 of bundle 0.
const _dcShare = rust_wire.NextStepView(
  kind: rust_wire.NextStepKind.submitShares,
  bundleIndex: 0,
  proposalId: 0,
  choice: 0,
  shareIndex: 3,
  dcSlot: 0,
);

/// Bundle 0's batch submission.
const _advanceBatch = rust_wire.NextStepView(
  kind: rust_wire.NextStepKind.advanceProxyBatch,
  bundleIndex: 0,
  proposalId: 0,
  choice: 0,
  shareIndex: 0,
);

/// The Ledger request a hardware account is shown for [bundle].
rust_delegate.KeystoneSigningRequest _ledgerRequest(int bundle) =>
    rust_delegate.KeystoneSigningRequest(
      pcztBytes: Uint8List(1),
      redactedPcztBytes: Uint8List(1),
      pcztSighash: Uint8List(32),
      rk: Uint8List(32),
      actionIndex: 0,
      displayMemo: 'Proxy round',
      eligibleWeightZatoshi: BigInt.from(100000000),
      delegatedWeightZatoshi: BigInt.from(50000000),
      bundleCount: 2,
      bundleIndex: bundle,
    );

/// The session state of a one-question round ending at [_voteEnd], with
/// [plan], signed by [signer] (a software account when null).
VotingSessionState _sessionState(
  rust_wire.RoundPlanView plan, {
  HardwareSignerKind? signer,
  bool eligible = true,
}) => VotingSessionState(
  roundId: _roundId,
  accountUuid: _key.accountUuid,
  roundPlan: plan,
  isHardwareAccount: signer != null,
  hardwareSignerKind: signer,
  eligibleWeightZatoshi: eligible ? BigInt.from(100000000) : null,
  round: VotingRoundDetails(
    roundId: _roundId,
    title: 'Proxy round',
    status: 'SESSION_STATUS_ACTIVE',
    snapshotHeight: 100,
    eaPk: Uint8List(32),
    ncRoot: Uint8List(32),
    nullifierImtRoot: Uint8List(32),
    rawJson: const {
      'vote_end_time': _voteEndSeconds,
      'proposals': [
        {
          'id': 1,
          'title': 'Question 1',
          'options': [
            {'index': 0, 'label': 'Yes'},
            {'index': 1, 'label': 'No'},
          ],
        },
      ],
    },
  ),
);

/// What every fake session shares: [build] over [currentPlan], [publish],
/// and wallet checks and share tracking that do nothing.
abstract class _FakeSession extends VotingSubmissionSessionNotifier {
  _FakeSession(super.key);

  /// The plan the fake SDK reports now.
  rust_wire.RoundPlanView currentPlan();

  /// The account's hardware signer; null for a software account.
  HardwareSignerKind? get signer;

  @override
  Future<VotingSessionState> build() async =>
      _sessionState(currentPlan(), signer: signer);

  /// Publishes [currentPlan], as the real session does after each run.
  void publish() {
    final current = state.value;
    if (current != null) {
      state = AsyncData(current.copyWith(roundPlan: currentPlan()));
    }
  }

  @override
  Future<void> ensureWalletReadyForVoting() async {}

  @override
  Future<void> ensureVotingEligibility() async {}

  @override
  Future<void> recordBallotIntents({
    required List<VotingDraftVote> draftVotes,
    List<int>? allProposalIds,
  }) async {}

  @override
  Future<void> startShareTracking() async {}
}

/// Delegate 3's delegation at [stage].
ProxyDelegationView _view(ProxyDelegationStage stage) => proxyView(
  delegateIndex: 3,
  handle: 'delegate3',
  ballots: BigInt.from(75),
  stage: stage,
  ballot: proxyBallot(DelegateBallotKind.noBallotYet),
);

/// A progress snapshot with delegate 3 at [stage], before the vote end.
ApiProxyAllocation _progress(
  ProxyDelegationStage stage, {
  bool refusedByChain = false,
}) =>
    proxyProgress(delegations: [_view(stage)], refusedByChain: refusedByChain);

/// [progress] as zcash_voting reads it at [now]: expired from the vote end.
ApiProxyAllocation? _at(ApiProxyAllocation? progress, DateTime now) =>
    progress == null || now.isBefore(_voteEnd)
    ? progress
    : proxyProgress(delegations: progress.delegations, expired: true);

/// What the fake session and progress reader do, and what they saw.
class _Script {
  _Script({
    required this.plan,
    List<ApiProxyAllocation?> progress = const [],
    this.hardware = false,
  }) : progress = [...progress];

  /// The round plan the session reports.
  rust_wire.RoundPlanView plan;

  /// Progress answers, in order; the last repeats.
  final List<ApiProxyAllocation?> progress;

  /// Whether the account signs with a Keystone.
  final bool hardware;

  /// Thrown by the next casts, when set.
  Object? castError;

  /// The stored ballot choices, by proposal.
  Map<int, int> draft = const {};

  /// How far each clock read moves [now]; zero keeps it still.
  Duration clockStep = Duration.zero;

  /// Reads [now], then moves it by [clockStep].
  DateTime readClock() {
    final read = now;
    now = now.add(clockStep);
    return read;
  }

  /// How often the vote flow cast or recorded a ballot.
  int ballotCalls = 0;

  /// Outcomes of successive drives; an empty list drives cleanly.
  final outcomes = <VotingProxyDriveOutcome>[];

  /// The signer each drive was given.
  final drives = <({String? mnemonic, HardwareSignerKind? hardwareSigner})>[];

  /// How often hardware signing was prepared.
  int signingPrepared = 0;

  /// Errors successive drives throw before driving, in order.
  final driveErrors = <Object>[];

  /// How many progress reads fail before one answers.
  int failedProgressReads = 0;

  /// How often the job checked the immediate share with the helpers.
  int finalChecks = 0;

  /// The plan the session reports once a check ran, when set.
  rust_wire.RoundPlanView? planAfterCheck;

  /// The plan the session reports once a drive ran, when set.
  rust_wire.RoundPlanView? planAfterDrive;

  /// The clock the job reads.
  DateTime now = _voteEnd.subtract(const Duration(days: 1));

  /// The next progress answer.
  ApiProxyAllocation? nextProgress() {
    if (failedProgressReads > 0) {
      failedProgressReads--;
      throw const SocketException('vote server down');
    }
    return progress.isEmpty
        ? null
        : progress.length == 1
        ? progress.single
        : progress.removeAt(0);
  }
}

/// A submission session that drives proxy work by the script.
class _ProxySession extends _FakeSession {
  _ProxySession(super.key, this.script);

  final _Script script;

  @override
  rust_wire.RoundPlanView currentPlan() => script.plan;

  @override
  HardwareSignerKind? get signer =>
      script.hardware ? HardwareSignerKind.keystone : null;

  @override
  Future<VotingProxyDriveOutcome> driveProxyDelegation({
    String? mnemonic,
    HardwareSignerKind? hardwareSigner,
    void Function()? onStepFinished,
  }) async {
    script.drives.add((mnemonic: mnemonic, hardwareSigner: hardwareSigner));
    if (script.driveErrors.isNotEmpty) throw script.driveErrors.removeAt(0);
    if (script.planAfterDrive case final plan?) script.plan = plan;
    publish();
    return script.outcomes.isEmpty
        ? const VotingProxyDriveOutcome()
        : script.outcomes.removeAt(0);
  }

  @override
  Future<void> prepareKeystoneSigning({
    Iterable<int> alsoSign = const [],
  }) async => script.signingPrepared++;

  @override
  Future<void> castVotes({
    required List<VotingDraftVote> draftVotes,
    List<int>? allProposalIds,
  }) async {
    script.ballotCalls++;
    if (script.castError case final error?) throw error;
  }

  @override
  Future<void> recordBallotIntents({
    required List<VotingDraftVote> draftVotes,
    List<int>? allProposalIds,
  }) async => script.ballotCalls++;

  /// Reloads the plan, as the real check does after asking the helpers.
  @override
  Future<bool> refreshImmediateShareConfirmation() async {
    script.finalChecks++;
    if (script.planAfterCheck case final plan?) script.plan = plan;
    publish();
    return hasConfirmedImmediateShare(script.plan);
  }
}

/// Where the fake SDK's one proxy batch stands.
enum _Batch { planned, proved, dispatched, landed }

/// The SDK as a delegation meets it: bundle 0 carries one proxy batch whose
/// first attempt signs the registration, and the kept share's cast for
/// proposal 1 sits on [keptBundle]. On bundle 0 the cast waits for the
/// batch to land; bundle 1 has no batch, and its first cast signs its own
/// delegation. With no kept bundle the delegates took everything. Every
/// round run is whole-round, like the SDK's: it proves the batch, sends it
/// only with a signer, tracks it, then casts once intents are durable. A
/// hardware run signs only with the signatures stored for each bundle.
class _Sdk {
  _Sdk({this.keptBundle = 0, this.pendingPasses = 0});

  /// The kept share's bundle, or null when the delegates took everything.
  final int? keptBundle;

  /// Passes over a dispatched batch that still track it.
  int pendingPasses;

  _Batch batch = _Batch.planned;

  /// Whether the ballot's intents are durable.
  bool intents = false;

  /// Whether the kept share's vote and its shares exist.
  bool cast = false;

  /// Whether the designated immediate share is confirmed.
  bool confirmed = false;

  /// Bundles whose device signature is stored.
  final signed = <int>{};

  /// What happened, in order.
  final log = <String>[];

  /// Whether the kept cast signs its bundle's delegation.
  bool get _castSigns => keptBundle == 1;

  /// Bundles the plan lists as needing a signature now.
  Set<int> get planSigning => {
    if (batch == _Batch.proved) 0,
    if (_castSigns && intents && !cast) 1,
  };

  /// One round run, with or without the account's signer, and why it
  /// stopped short.
  rust_wire.RoundQuiescenceKind? run({
    required bool signer,
    bool hardware = false,
  }) {
    bool signs(int bundle) => signer && (!hardware || signed.contains(bundle));
    if (batch == _Batch.planned) {
      batch = _Batch.proved;
      log.add('prove');
    }
    if (batch == _Batch.proved) {
      if (!signs(0)) {
        return rust_wire.RoundQuiescenceKind.needsDelegationSignatures;
      }
      batch = _Batch.dispatched;
      log.add('broadcast');
    }
    if (batch == _Batch.dispatched) {
      if (pendingPasses > 0) {
        pendingPasses--;
        return null;
      }
      batch = _Batch.landed;
      log.add('land');
    }
    if (keptBundle != null && intents && !cast) {
      if (_castSigns && !signs(1)) {
        return rust_wire.RoundQuiescenceKind.needsDelegationSignatures;
      }
      cast = true;
      log.add('cast');
    }
    return null;
  }

  /// Confirms the immediate share, which the SDK refuses as invalid input
  /// while no such share exists.
  bool confirmImmediateShare() {
    if (!cast) {
      log.add('confirm unknown share');
      throw StateError(
        'Invalid input: helper share not found: round=$_roundId, '
        'bundle=$keptBundle, proposal=1, share=0',
      );
    }
    confirmed = true;
    log.add('confirm');
    return true;
  }

  /// The plan the SDK reports now.
  rust_wire.RoundPlanView plan() {
    final landed = batch == _Batch.landed;
    final kept = keptBundle;
    rust_wire.NextStepView step(rust_wire.NextStepKind kind, int bundle) =>
        rust_wire.NextStepView(
          kind: kind,
          bundleIndex: bundle,
          proposalId: kind == rust_wire.NextStepKind.proxyDelegate ? 0 : 1,
          choice: 0,
          shareIndex: 0,
        );
    final steps = [
      if (batch == _Batch.planned)
        step(rust_wire.NextStepKind.proxyDelegate, 0),
      if (batch == _Batch.proved || batch == _Batch.dispatched) _advanceBatch,
      if (kept != null && (landed || _castSigns) && intents && !cast)
        step(rust_wire.NextStepKind.castVote, kept),
      if (kept != null && cast && !confirmed)
        step(rust_wire.NextStepKind.confirmShare, kept),
    ];
    rust_wire.DelegationStatusView status(int bundle, bool done) =>
        rust_wire.DelegationStatusView(
          bundleIndex: bundle,
          phase: done
              ? rust_wire.WorkflowPhaseView.confirmed
              : rust_wire.WorkflowPhaseView.prepared,
          terminal: false,
        );
    return apiRoundPlan(
      roundId: _roundId,
      pendingRecovery: steps.isNotEmpty,
      nextSteps: steps,
      openProposals: intents || kept == null
          ? Uint32List(0)
          : Uint32List.fromList(const [1]),
      allDecided: _castSigns ? intents : cast,
      needsDraftSetup: false,
      hasUnconfirmedShares: cast && !confirmed,
      completedVoteArtifact: cast,
      // The SDK derives the designation from the choices before any cast.
      immediateShareKey: kept == null
          ? null
          : rust_share_policy.ImmediateShareKey(
              bundleIndex: kept,
              proposalId: 1,
              shareIndex: 0,
            ),
      immediateShareConfirmed: confirmed,
      delegationStatuses: [status(0, landed), if (_castSigns) status(1, cast)],
      proxySigningBundles: batch == _Batch.proved ? const {0} : const {},
      castSigningBundles: _castSigns && intents && !cast ? const {1} : const {},
      fullyDelegatedBundles: kept == 0 ? const [] : const [0],
      nothingLeftToVote: kept == null,
      keptBundlesSigningFirstCast: _castSigns && !cast ? const [1] : const [],
    );
  }

  /// The delegation's progress as zcash_voting reports it.
  ApiProxyAllocation progress() => _progress(switch (batch) {
    _Batch.planned || _Batch.proved => ProxyDelegationStage.preparing,
    _Batch.dispatched => ProxyDelegationStage.submitting,
    _Batch.landed => ProxyDelegationStage.handedOff,
  });
}

/// A submission session over [_Sdk]: a software account's with no
/// [hardware] signer, or a hardware one's, where a Keystone signs every
/// requested bundle in one scan and a Ledger approves one bundle at a time.
class _SdkSession extends _FakeSession {
  _SdkSession(super.key, this.sdk, {this.hardware});

  final _Sdk sdk;

  /// The account's hardware signer, or null for a software account.
  final HardwareSignerKind? hardware;

  /// The signer each proxy drive was given.
  final drives = <({String? mnemonic, HardwareSignerKind? hardwareSigner})>[];

  bool _awaiting = false;

  @override
  rust_wire.RoundPlanView currentPlan() => sdk.plan();

  @override
  HardwareSignerKind? get signer => hardware;

  @override
  bool get castsAwaitSignatures => _awaiting;

  /// Publishes the SDK's current plan with Ledger requests for [bundles].
  void _publishLedgerRequests(List<int> bundles) {
    final current = state.value;
    if (current == null) return;
    state = AsyncData(
      current.copyWith(
        roundPlan: sdk.plan(),
        ledgerSigningRequests: [
          for (final bundle in bundles) _ledgerRequest(bundle),
        ],
      ),
    );
  }

  /// The bundles a signing round asks for: the plan's and [alsoSign], less
  /// those already signed.
  List<int> _unsigned(Iterable<int> alsoSign) =>
      ({...sdk.planSigning, ...alsoSign}..removeAll(sdk.signed)).toList()
        ..sort();

  @override
  Future<VotingProxyDriveOutcome> driveProxyDelegation({
    String? mnemonic,
    HardwareSignerKind? hardwareSigner,
    void Function()? onStepFinished,
  }) async {
    drives.add((mnemonic: mnemonic, hardwareSigner: hardwareSigner));
    final stopped = hardware == null
        ? sdk.run(signer: mnemonic != null)
        : sdk.run(signer: hardwareSigner != null, hardware: true);
    publish();
    return VotingProxyDriveOutcome(quiescence: stopped);
  }

  @override
  Future<void> delegatePendingBundles({String? mnemonic}) async {
    sdk.run(signer: mnemonic != null);
    publish();
  }

  @override
  Future<void> prepareKeystoneSigning({
    Iterable<int> alsoSign = const [],
  }) async {
    final bundles = _unsigned(alsoSign);
    if (bundles.isEmpty) return;
    sdk.signed.addAll(bundles);
    sdk.log.add('keystone scan $bundles');
  }

  @override
  Future<void> prepareLedgerSigning({Iterable<int> alsoSign = const []}) async {
    _publishLedgerRequests(_unsigned(alsoSign));
  }

  @override
  Future<void> handleLedgerSignatures(
    List<LedgerVotingSignature> signatures,
  ) async {
    final requests = state.value!.ledgerSigningRequests;
    final bundle = requests.first.bundleIndex;
    sdk.signed.add(bundle);
    sdk.log.add('ledger approval $bundle');
    _publishLedgerRequests([
      for (final request in requests.skip(1)) request.bundleIndex,
    ]);
  }

  @override
  Future<void> delegatePendingBundlesWithKeystoneSignatures() async {
    sdk.run(signer: true, hardware: true);
    publish();
  }

  @override
  Future<void> delegatePendingBundlesWithLedgerSignatures() async {
    sdk.run(signer: true, hardware: true);
    publish();
  }

  @override
  Future<void> recordBallotIntents({
    required List<VotingDraftVote> draftVotes,
    List<int>? allProposalIds,
  }) async {
    sdk.intents = true;
    publish();
  }

  /// Records the intents and runs the round without a signer, as the real
  /// casts do.
  @override
  Future<void> castVotes({
    required List<VotingDraftVote> draftVotes,
    List<int>? allProposalIds,
  }) async {
    sdk.intents = true;
    _awaiting = sdk.run(signer: false) != null;
    publish();
  }

  @override
  Future<bool> refreshImmediateShareConfirmation() async {
    final confirmed = sdk.confirmImmediateShare();
    publish();
    return confirmed;
  }
}

/// A software account's session whose kept share's cast signs its bundle's
/// delegation, as a bundle with no proxy batch does: a signerless cast
/// stops for the signature, and a run with the seed casts unless
/// [signerCasts] is false. The plan reports the signature only once a cast
/// stopped for it.
class _SigningCastSession extends _FakeSession {
  _SigningCastSession(super.key, {this.signerCasts = true});

  /// Whether a run with the signer casts.
  final bool signerCasts;

  /// Whether the plan reports the cast's signature yet.
  bool signingKnown = false;

  /// Whether the kept share is cast.
  bool cast = false;

  bool _awaiting = false;

  /// What happened, in order.
  final log = <String>[];

  @override
  bool get castsAwaitSignatures => _awaiting;

  @override
  HardwareSignerKind? get signer => null;

  @override
  rust_wire.RoundPlanView currentPlan() => apiRoundPlan(
    roundId: _roundId,
    pendingRecovery: !cast,
    nextSteps: [
      if (!cast)
        const rust_wire.NextStepView(
          kind: rust_wire.NextStepKind.castVote,
          bundleIndex: 0,
          proposalId: 1,
          choice: 0,
          shareIndex: 0,
        ),
    ],
    openProposals: Uint32List(0),
    allDecided: true,
    hasUnconfirmedShares: false,
    completedVoteArtifact: cast,
    delegationStatuses: [
      rust_wire.DelegationStatusView(
        bundleIndex: 0,
        phase: cast
            ? rust_wire.WorkflowPhaseView.confirmed
            : rust_wire.WorkflowPhaseView.prepared,
        terminal: false,
      ),
    ],
    castSigningBundles: signingKnown && !cast ? const {0} : const {},
  );

  @override
  Future<void> castVotes({
    required List<VotingDraftVote> draftVotes,
    List<int>? allProposalIds,
  }) async {
    _awaiting = !cast;
    if (_awaiting) {
      signingKnown = true;
      log.add('cast stopped for signature');
    }
    publish();
  }

  @override
  Future<void> delegatePendingBundles({String? mnemonic}) async {
    if (mnemonic == null) return;
    if (signerCasts) {
      cast = true;
      log.add('cast with seed');
    }
    publish();
  }

  @override
  Future<bool> refreshImmediateShareConfirmation() async => true;
}

/// An account list whose one software account holds a mnemonic.
class _SoftwareAccount extends AccountNotifier {
  @override
  FutureOr<AccountState> build() => const AccountState(
    accounts: [
      AccountInfo(
        uuid: 'account-1',
        name: 'Account 1',
        order: 0,
        isSeedAnchor: true,
      ),
    ],
    activeAccountUuid: 'account-1',
  );

  @override
  Future<SoftwareWalletSecret?> getSoftwareWalletSecretForAccount(
    String uuid,
  ) async => const SoftwareWalletSecret(mnemonic: 'test mnemonic');
}

/// Proxy cycles that work at once, and wait an hour.
const _fastCycles = ProxyJobCycleDelays(
  working: Duration(milliseconds: 1),
  waiting: Duration(hours: 1),
);

/// A container whose job for [_key] submits [draft] through [session],
/// reading delegation progress from [progress], pacing cycles by [delays]
/// and judging `vote_end` by [clock].
ProviderContainer _sessionContainer(
  VotingSubmissionSessionNotifier session, {
  Map<int, int> draft = const {1: 0},
  ProxyJobProgressReader? progress,
  ProxyJobCycleDelays delays = _fastCycles,
  DateTime Function()? clock,
  List<Override> extra = const [],
}) {
  final container = ProviderContainer(
    overrides: [
      votingActiveAccountUuidProvider.overrideWithValue(
        () async => _key.accountUuid,
      ),
      accountProvider.overrideWith(_SoftwareAccount.new),
      votingSubmissionSessionProvider(_key).overrideWith(() => session),
      proxyJobProgressReaderProvider.overrideWithValue(
        progress ?? (_, _, _) async => null,
      ),
      proxyJobCycleDelaysProvider.overrideWithValue(delays),
      proxyClockProvider.overrideWithValue(
        clock ?? () => _voteEnd.subtract(const Duration(days: 1)),
      ),
      votingDraftPersistenceProvider.overrideWithValue(
        MemoryVotingDrafts(VotingDraftState(choices: draft)),
      ),
      ...extra,
    ],
  );
  addTearDown(container.dispose);
  return container;
}

/// A container whose job for [_key] runs on [script], pacing cycles by
/// [delays], with [extra] overrides.
ProviderContainer _container(
  _Script script, {
  ProxyJobCycleDelays delays = _fastCycles,
  List<Override> extra = const [],
}) => _sessionContainer(
  _ProxySession(_key, script),
  draft: script.draft,
  progress: (_, _, now) async => _at(script.nextProgress(), now),
  delays: delays,
  clock: script.readClock,
  extra: extra,
);

/// Starts the vote job for [_key].
Future<void> _start(ProviderContainer container) => container
    .read(votingSubmissionJobsProvider.notifier)
    .start(_roundId, accountUuid: _key.accountUuid);

/// Waits until the job state satisfies [done], polling [attempts] times.
Future<VotingSubmissionJobState> _waitFor(
  ProviderContainer container,
  bool Function(VotingSubmissionJobState state) done, {
  int attempts = 1000,
}) async {
  late VotingSubmissionJobState state;
  await _eventually(
    () => done(state = container.read(votingSubmissionJobProvider(_key))),
    attempts: attempts,
    reason: 'the job',
  );
  return state;
}

/// Waits until [done] holds, polling [attempts] times.
Future<void> _eventually(
  bool Function() done, {
  int attempts = 400,
  String reason = 'condition',
}) async {
  for (var i = 0; i < attempts; i++) {
    if (done()) return;
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  fail('Timed out waiting for $reason');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('a round the delegates took whole', () {
    test('waits without casting while a landed DC\'s shares are owed, and '
        'completes once share tracking delivered them', () async {
      final script = _Script(
        plan: _proxyPlan([_dcShare]),
        progress: [_progress(ProxyDelegationStage.included)],
      );
      final container = _container(script);

      await _start(container);
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      expect(
        container.read(votingSubmissionJobProvider(_key)).status,
        VotingSubmissionJobStatus.running,
        reason: 'no ballot is asked for while the DC shares are owed',
      );
      expect(script.drives, isEmpty, reason: 'share tracking delivers them');

      script.plan = _proxyPlan([]);
      final done = await _waitFor(
        container,
        (state) => state.status != VotingSubmissionJobStatus.running,
      );
      expect(done.status, VotingSubmissionJobStatus.complete);
      expect(script.ballotCalls, 0);
    });

    test('completion waits for the confirmed reveal of an in-window DC\'s '
        'share 0, as main waits for its immediate share', () async {
      final script = _Script(
        plan: _proxyPlan([], revealConfirmed: false),
        progress: [_progress(ProxyDelegationStage.handedOff)],
      );
      final container = _container(script);

      await _start(container);
      await _eventually(() => script.finalChecks > 0, reason: 'a check');
      expect(
        container.read(votingSubmissionJobProvider(_key)).status,
        VotingSubmissionJobStatus.running,
      );

      script.planAfterCheck = _proxyPlan([], revealConfirmed: true);
      await _waitFor(
        container,
        (state) => state.status == VotingSubmissionJobStatus.complete,
      );
    });

    test('a refused batch keeps the job running and resending it at the '
        'waiting cadence until it lands', () async {
      final script = _Script(
        plan: _proxyPlan([_advanceBatch]),
        progress: [
          _progress(ProxyDelegationStage.submitting, refusedByChain: true),
        ],
      );
      // A refusal ends the run as a pending submission.
      script.outcomes.addAll(const [
        VotingProxyDriveOutcome(
          chainPending: VotingChainPendingOutcome(_advanceBatch, null),
        ),
        VotingProxyDriveOutcome(
          chainPending: VotingChainPendingOutcome(_advanceBatch, null),
        ),
      ]);
      final container = _container(
        script,
        delays: const ProxyJobCycleDelays(
          working: Duration(hours: 1),
          waiting: Duration(milliseconds: 20),
        ),
      );

      await _start(container);
      await _eventually(() => script.drives.length >= 2, reason: 'a resend');
      final refused = container.read(votingSubmissionJobProvider(_key));
      expect(refused.status, VotingSubmissionJobStatus.running);
      expect(refused.errorMessage, isNull);

      script.progress
        ..clear()
        ..add(_progress(ProxyDelegationStage.handedOff));
      script.plan = _proxyPlan([]);
      await _waitFor(
        container,
        (state) => state.status == VotingSubmissionJobStatus.complete,
      );
    });

    test('a pass no vote-chain replica can answer yet fails the job with '
        'Retry, as a direct vote\'s does', () async {
      final script = _Script(
        plan: _proxyPlan([_advanceBatch]),
        progress: [_progress(ProxyDelegationStage.submitting)],
      );
      script.outcomes.add(
        const VotingProxyDriveOutcome(
          chainPending: VotingChainPendingOutcome(_advanceBatch, null),
        ),
      );
      final container = _container(script);

      await _start(container);
      final failed = await _waitFor(
        container,
        (state) => state.status == VotingSubmissionJobStatus.error,
      );
      expect(
        failed.errorMessage,
        const VotingNotice(VotingNoticeKind.chainRecoveryPending),
      );
      expect(failed.retryable, isTrue);
    });

    test('a kept cast that stalls in the drive fails the job with Retry, '
        'before the ballot runs again', () async {
      final script = _Script(
        plan: _proxyPlan([_advanceBatch], nothingLeft: false),
        progress: [_progress(ProxyDelegationStage.handedOff)],
      )..planAfterDrive = _proxyPlan([], nothingLeft: false);
      script.outcomes.add(
        const VotingProxyDriveOutcome(
          chainPending: VotingChainPendingOutcome(
            rust_wire.NextStepView(
              kind: rust_wire.NextStepKind.castVote,
              bundleIndex: 0,
              proposalId: 1,
              choice: 0,
              shareIndex: 0,
            ),
            null,
          ),
        ),
      );
      final container = _container(script);

      await _start(container);
      final failed = await _waitFor(
        container,
        (state) => state.status == VotingSubmissionJobStatus.error,
      );
      expect(
        failed.errorMessage,
        const VotingNotice(VotingNoticeKind.chainRecoveryPending),
      );
      expect(failed.retryable, isTrue);
      expect(script.ballotCalls, 0);
    });

    test('a refused batch read just before vote_end ends as expired once the '
        'round closed, not with another resend', () async {
      final script = _Script(
        plan: _proxyPlan([_advanceBatch]),
        progress: [
          _progress(ProxyDelegationStage.submitting, refusedByChain: true),
        ],
      )..now = _voteEnd.add(const Duration(seconds: 1));
      // The reader's snapshot predates the deadline.
      final container = _sessionContainer(
        _ProxySession(_key, script),
        progress: (_, _, _) async => script.nextProgress(),
        clock: script.readClock,
      );

      await _start(container);
      final ended = await _waitFor(
        container,
        (state) => state.status == VotingSubmissionJobStatus.error,
      );
      expect(
        ended.errorMessage,
        const VotingNotice(VotingNoticeKind.immediateShareExpired),
      );
      expect(ended.retryable, isTrue);
    });

    test('a round that closed before hand-off ends the job as not '
        'counted', () async {
      final script = _Script(
        plan: _proxyPlan([_advanceBatch]),
        progress: [_progress(ProxyDelegationStage.notCounted)],
      );
      final container = _container(script);

      await _start(container);
      final ended = await _waitFor(
        container,
        (state) => state.status == VotingSubmissionJobStatus.error,
      );
      expect(
        ended.errorMessage,
        const VotingNotice(VotingNoticeKind.proxyNotCounted),
      );
      expect(ended.retryable, isTrue, reason: 'as after an expiry on main');
    });

    test('vote_end fails an unfinished job like an unconfirmed immediate '
        'share', () async {
      final script = _Script(
        plan: _proxyPlan([_dcShare]),
        progress: [_progress(ProxyDelegationStage.included)],
      )..now = _voteEnd.add(const Duration(seconds: 1));
      final container = _container(script);

      await _start(container);
      final ended = await _waitFor(
        container,
        (state) => state.status == VotingSubmissionJobStatus.error,
      );
      expect(
        ended.errorMessage,
        const VotingNotice(VotingNoticeKind.immediateShareExpired),
      );
    });

    test('the final check after vote_end confirms an at-once share 0 '
        'tracking left unconfirmed, and the job completes', () async {
      final script =
          _Script(
              plan: _proxyPlan([], revealConfirmed: false),
              progress: [_progress(ProxyDelegationStage.handedOff)],
            )
            ..now = _voteEnd.add(const Duration(seconds: 1))
            ..planAfterCheck = _proxyPlan([], revealConfirmed: true);
      final container = _container(script);

      await _start(container);
      await _waitFor(
        container,
        (state) => state.status == VotingSubmissionJobStatus.complete,
      );
      expect(script.finalChecks, 1);
    });

    test('a Keystone account signs through the vote flow\'s signing, then '
        'drives with its stored signatures', () async {
      final script = _Script(
        plan: _proxyPlan([_advanceBatch], signing: {0}),
        progress: [_progress(ProxyDelegationStage.handedOff)],
        hardware: true,
      );
      final container = _container(script);

      await _start(container);
      await _waitFor(
        container,
        (state) => state.status == VotingSubmissionJobStatus.complete,
      );
      expect(script.signingPrepared, 1);
      expect(script.drives.first.hardwareSigner, HardwareSignerKind.keystone);
      expect(script.drives.first.mnemonic, isNull);
    });
  });

  group('a failed step', () {
    VotingRoundStepFailure failure(rust_wire.RoundStepFailureKindView kind) =>
        VotingRoundStepFailure(
          _dcShare,
          rust_wire.RoundStepFailureView(
            kind: kind,
            message: 'step failed: ${kind.name}',
            shareDeliveries: const [],
          ),
        );

    test('that a later cycle cannot overcome fails the job', () async {
      final script = _Script(
        plan: _proxyPlan([_advanceBatch]),
        progress: [_progress(ProxyDelegationStage.submitting)],
      );
      script.outcomes.add(
        VotingProxyDriveOutcome(
          failures: [failure(rust_wire.RoundStepFailureKindView.proofFailed)],
        ),
      );
      final container = _container(script);

      await _start(container);
      final failed = await _waitFor(
        container,
        (state) => state.status == VotingSubmissionJobStatus.error,
      );
      expect(failed.retryable, isTrue);
    });

    test('that got no answer, or a progress read that failed, fails the '
        'job with Retry, as a direct vote\'s does', () async {
      for (final fail in <void Function(_Script)>[
        (script) => script.driveErrors.add(
          TimeoutException('Network HTTP request timed out'),
        ),
        (script) => script.failedProgressReads = 1,
      ]) {
        final script = _Script(
          plan: _proxyPlan([_advanceBatch]),
          progress: [_progress(ProxyDelegationStage.handedOff)],
        );
        fail(script);
        final container = _container(script);

        await _start(container);
        final failed = await _waitFor(
          container,
          (state) => state.status == VotingSubmissionJobStatus.error,
        );
        expect(failed.retryable, isTrue);
      }
    });
  });

  test('the job refreshes the round\'s status each time its progress '
      'moves, and once more when it completes', () async {
    final script = _Script(
      plan: _proxyPlan([_advanceBatch]),
      progress: [_progress(ProxyDelegationStage.submitting)],
    );
    var statusReads = 0;
    final container = _container(
      script,
      extra: [
        proxyAllocationStatusProvider.overrideWith((_, _) async {
          statusReads++;
          return null;
        }),
      ],
    );
    container.listen(proxyAllocationStatusProvider(_key), (_, _) {});

    await _start(container);
    await _eventually(() => statusReads == 2, reason: 'the first read');
    final drives = script.drives.length;
    await _eventually(
      () => script.drives.length >= drives + 3,
      reason: 'three more drives',
    );
    expect(statusReads, 2, reason: 'an unchanged read refreshes nothing');

    // Share tracking finishes the delegation where the job reads nothing.
    script.plan = _proxyPlan([]);
    await _waitFor(
      container,
      (state) => state.status == VotingSubmissionJobStatus.complete,
    );
    await _eventually(() => statusReads == 3, reason: 'the completion');
  });

  test('a job that never read progress still refreshes the round\'s '
      'status of its committed delegation when it completes', () async {
    final script = _Script(plan: _proxyPlan([]));
    var statusReads = 0;
    final container = _container(
      script,
      extra: [
        proxyAllocationStatusProvider.overrideWith((_, _) async {
          statusReads++;
          return null;
        }),
      ],
    );
    container.listen(proxyAllocationStatusProvider(_key), (_, _) {});
    await _eventually(() => statusReads == 1, reason: 'the first read');

    await _start(container);
    final done = await _waitFor(
      container,
      (state) => state.status == VotingSubmissionJobStatus.complete,
    );
    expect(done.proxyProgress, isNull);
    await _eventually(() => statusReads == 2, reason: 'the completion');
  });

  test('a ballot job for a round without an allocation never reads proxy '
      'progress', () async {
    var reads = 0;
    final container = ProviderContainer(
      overrides: [
        votingSubmissionSessionProvider(_key).overrideWith(
          () => _ProxySession(
            _key,
            _Script(plan: _proxyPlan([], nothingLeft: false)),
          ),
        ),
        proxyJobProgressReaderProvider.overrideWithValue((_, _, _) async {
          reads++;
          return null;
        }),
        votingDraftPersistenceProvider.overrideWithValue(
          MemoryVotingDrafts(const VotingDraftState()),
        ),
      ],
    );
    addTearDown(container.dispose);

    await container.read(votingSubmissionJobProvider(_key).notifier).start();
    final ended = await _waitFor(
      container,
      (state) => state.status == VotingSubmissionJobStatus.error,
    );

    expect(
      ended.errorMessage,
      const VotingNotice(VotingNoticeKind.noVoteChosen),
    );
    expect(reads, 0);
    expect(ended.proxyProgress, isNull);
  });

  group('a ballot whose delegation has not landed yet', () {
    /// Submits [draft] through [session] and waits for the job to settle,
    /// failing on any error it showed on the way.
    Future<VotingSubmissionJobState> submit(
      _SdkSession session, {
      Map<int, int> draft = const {1: 0},
    }) async {
      final errors = <VotingMessage?>[];
      final container = _sessionContainer(
        session,
        draft: draft,
        progress: (_, _, _) async => session.sdk.progress(),
      );
      container.listen<VotingSubmissionJobState>(
        votingSubmissionJobProvider(_key),
        (_, next) {
          if (next.status == VotingSubmissionJobStatus.error) {
            errors.add(next.errorMessage);
          }
        },
      );
      await container
          .read(votingSubmissionJobsProvider.notifier)
          .start(_roundId, accountUuid: _key.accountUuid);
      final settled = await _waitFor(
        container,
        (state) =>
            state.status == VotingSubmissionJobStatus.complete ||
            state.status == VotingSubmissionJobStatus.error,
        attempts: 400,
      );
      expect(errors, isEmpty, reason: 'a held cast is not a failure');
      return settled;
    }

    test('sends the batch with the signer, waits for it to land, then casts '
        'and confirms the kept share', () async {
      final sdk = _Sdk(pendingPasses: 2);
      final session = _SdkSession(_key, sdk);

      final done = await submit(session);

      expect(done.status, VotingSubmissionJobStatus.complete);
      expect(sdk.log, ['prove', 'broadcast', 'land', 'cast', 'confirm']);
      expect(
        session.drives.first.mnemonic,
        isNotNull,
        reason: 'the batch signs its registration with the account seed',
      );
    });

    test('that took everything sends the batch with the signer before the '
        'vote job completes', () async {
      final sdk = _Sdk(keptBundle: null, pendingPasses: 1);
      final session = _SdkSession(_key, sdk);

      final done = await submit(session, draft: const {});

      expect(done.status, VotingSubmissionJobStatus.complete);
      expect(sdk.log, ['prove', 'broadcast', 'land']);
      expect(session.drives.first.mnemonic, isNotNull);
    });
  });

  group('casts that stop for a signature', () {
    /// Submits the kept share through [session] and waits for the job to
    /// settle.
    Future<VotingSubmissionJobState> submit(_SigningCastSession session) async {
      final container = _sessionContainer(session);
      await container
          .read(votingSubmissionJobsProvider.notifier)
          .start(_roundId, accountUuid: _key.accountUuid);
      return _waitFor(
        container,
        (state) =>
            state.status == VotingSubmissionJobStatus.complete ||
            state.status == VotingSubmissionJobStatus.error,
      );
    }

    test('go back through the seed and are cast', () async {
      final session = _SigningCastSession(_key);

      final done = await submit(session);

      expect(done.status, VotingSubmissionJobStatus.complete);
      expect(session.log, ['cast stopped for signature', 'cast with seed']);
    });

    test('again after signing fail the job with a clear message', () async {
      final session = _SigningCastSession(_key, signerCasts: false);

      final done = await submit(session);

      expect(done.status, VotingSubmissionJobStatus.error);
      expect(
        done.errorMessage,
        const VotingNotice(VotingNoticeKind.castsNeedSignature),
      );
      expect(session.log, [
        'cast stopped for signature',
        'cast stopped for signature',
      ]);
    });
  });

  group('a hardware Submit whose kept bundle signs at its first cast', () {
    /// Submits the kept answer through [session] and waits for the job to
    /// settle.
    Future<VotingSubmissionJobState> submit(_SdkSession session) async {
      final container = _sessionContainer(
        session,
        progress: (_, _, _) async => session.sdk.progress(),
        extra: [
          ledgerVotingPcztSignerProvider.overrideWithValue(
            (_, _) async => const [
              LedgerVotingSignature(pool: 1, actionIndex: 0, signature: [0]),
            ],
          ),
        ],
      );
      await container
          .read(votingSubmissionJobsProvider.notifier)
          .start(_roundId, accountUuid: _key.accountUuid);
      return _waitFor(
        container,
        (state) =>
            state.status == VotingSubmissionJobStatus.complete ||
            state.status == VotingSubmissionJobStatus.error,
        attempts: 400,
      );
    }

    test('signs it in the Keystone scan for the batch', () async {
      final sdk = _Sdk(keptBundle: 1);
      final session = _SdkSession(
        _key,
        sdk,
        hardware: HardwareSignerKind.keystone,
      );

      final done = await submit(session);

      expect(done.status, VotingSubmissionJobStatus.complete);
      expect(sdk.log, [
        'prove',
        'keystone scan [0, 1]',
        'broadcast',
        'land',
        'cast',
        'confirm',
      ]);
    });

    test('approves it on the Ledger before the batch is sent', () async {
      final sdk = _Sdk(keptBundle: 1);
      final session = _SdkSession(
        _key,
        sdk,
        hardware: HardwareSignerKind.ledger,
      );

      final done = await submit(session);

      expect(done.status, VotingSubmissionJobStatus.complete);
      expect(sdk.log, [
        'prove',
        'ledger approval 0',
        'ledger approval 1',
        'broadcast',
        'land',
        'cast',
        'confirm',
      ]);
    });
  });

  test('Continue voting after a relaunch sends the batch the submit '
      'committed, then casts the recorded answers', () async {
    // The app was killed after the commit, before the batch went out. The
    // submit recorded the kept share's answers, and the draft is gone. The
    // round offers Continue voting, which starts the vote job.
    final sdk = _Sdk(pendingPasses: 1)
      ..batch = _Batch.proved
      ..intents = true;
    final session = _SdkSession(_key, sdk);
    final container = _sessionContainer(
      session,
      draft: const {},
      progress: (_, _, _) async => sdk.progress(),
    );

    await _start(container);
    final done = await _waitFor(
      container,
      (state) =>
          state.status == VotingSubmissionJobStatus.complete ||
          state.status == VotingSubmissionJobStatus.error,
    );

    expect(done.status, VotingSubmissionJobStatus.complete);
    expect(sdk.log, ['broadcast', 'land', 'cast', 'confirm']);
    expect(
      session.drives.first.mnemonic,
      isNotNull,
      reason: 'the batch signs its registration with the account seed',
    );
  });
}
