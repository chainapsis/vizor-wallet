import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/security/software_wallet_secret.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_signing_service.dart';
import 'package:zcash_wallet/src/features/voting/voting_message.dart';
import 'package:zcash_wallet/src/features/voting/voting_flow_models.dart';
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

const _roundId =
    'abababababababababababababababababababababababababababababababab';
const _key = VotingSessionKey(roundId: _roundId, accountUuid: 'account-1');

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

/// The session state of a one-question round ending at [voteEnd], with
/// [plan], signed by [signer] (a software account when null).
VotingSessionState _sessionState(
  rust_wire.RoundPlanView plan, {
  required DateTime voteEnd,
  HardwareSignerKind? signer,
}) => VotingSessionState(
  roundId: _roundId,
  accountUuid: _key.accountUuid,
  roundPlan: plan,
  isHardwareAccount: signer != null,
  hardwareSignerKind: signer,
  eligibleWeightZatoshi: BigInt.from(100000000),
  round: VotingRoundDetails(
    roundId: _roundId,
    title: 'Proxy round',
    status: 'SESSION_STATUS_ACTIVE',
    snapshotHeight: 100,
    eaPk: Uint8List(32),
    ncRoot: Uint8List(32),
    nullifierImtRoot: Uint8List(32),
    rawJson: {
      'vote_end_time': voteEnd.millisecondsSinceEpoch ~/ 1000,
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

/// Where the fake SDK's one proxy batch stands.
enum _Batch { planned, proved, dispatched, landed }

/// The SDK as a delegation meets it: bundle 0 carries one proxy batch whose
/// first attempt signs the registration, and the kept share's cast for
/// proposal 1 sits on [keptBundle]. On bundle 0 the cast waits for the
/// batch to land; bundle 1 has no batch, and its first cast signs its own
/// delegation. With no kept bundle the delegates took everything. Every
/// round run is whole-round, like the SDK's: it proves the batch, sends it
/// only with a signer, sees it land or refused, then casts once intents are
/// durable. A hardware run signs only with the signatures stored for each
/// bundle.
class _Sdk {
  _Sdk({this.keptBundle = 0, this.refusals = 0, this.reveals = true});

  /// The kept share's bundle, or null when the delegates took everything.
  final int? keptBundle;

  /// Runs in which the chain refuses the sent batch before it lands.
  int refusals;

  /// Whether the helpers reveal the kept share's immediate share.
  final bool reveals;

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

  /// Bundles the plan lists as needing a signature now: the batch's
  /// bundle before its first attempt, and the kept bundle's first cast, so
  /// one signing covers both before any proving.
  Set<int> get planSigning => {
    if (batch == _Batch.planned || batch == _Batch.proved) 0,
    if (_castSigns && !cast) 1,
  };

  /// One round run, with or without the account's signer.
  void run({required bool signer, bool hardware = false}) {
    bool signs(int bundle) => signer && (!hardware || signed.contains(bundle));
    if (batch == _Batch.planned) {
      batch = _Batch.proved;
      log.add('prove');
    }
    if (batch == _Batch.proved) {
      if (!signs(0)) return;
      batch = _Batch.dispatched;
      log.add('broadcast');
    }
    if (batch == _Batch.dispatched) {
      if (refusals > 0) {
        refusals--;
        log.add('refused');
        return;
      }
      batch = _Batch.landed;
      log.add('land');
    }
    if (keptBundle != null && intents && !cast) {
      if (_castSigns && !signs(1)) return;
      cast = true;
      log.add('cast');
    }
  }

  /// Asks the helpers for the immediate share, which the SDK refuses as
  /// invalid input while no such share exists.
  bool confirmImmediateShare() {
    if (!cast) {
      log.add('confirm unknown share');
      throw StateError('Invalid input: helper share not found');
    }
    if (!reveals) return false;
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
      proxySigningBundles: batch == _Batch.planned || batch == _Batch.proved
          ? const {0}
          : const {},
      castSigningBundles: _castSigns && !cast ? const {1} : const {},
      hasProxyAllocation: true,
      nothingLeftToVote: kept == null,
    );
  }
}

/// A submission session over [_Sdk]: a software account's with no
/// [hardware] signer, or a hardware one's, where a Keystone signs every
/// requested bundle in one scan and a Ledger approves one bundle at a time.
/// The round ends at [voteEnd].
class _SdkSession extends VotingSubmissionSessionNotifier {
  _SdkSession(super.key, this.sdk, {this.hardware, DateTime? voteEnd})
    : voteEnd = voteEnd ?? DateTime.now().add(const Duration(days: 1));

  final _Sdk sdk;

  /// The account's hardware signer, or null for a software account.
  final HardwareSignerKind? hardware;

  /// The round's vote end.
  final DateTime voteEnd;

  /// The mnemonic each software delegation run was given.
  final delegations = <String?>[];

  @override
  Future<VotingSessionState> build() async =>
      _sessionState(sdk.plan(), voteEnd: voteEnd, signer: hardware);

  /// Publishes the SDK's current plan, as the real session does after each
  /// run.
  void _publish() {
    final current = state.value;
    if (current != null) {
      state = AsyncData(current.copyWith(roundPlan: sdk.plan()));
    }
  }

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

  /// The bundles a signing round asks for: the plan's, less those already
  /// signed.
  List<int> _unsigned() =>
      (sdk.planSigning..removeAll(sdk.signed)).toList()..sort();

  @override
  Future<void> ensureWalletReadyForVoting() async {}

  @override
  Future<void> ensureVotingEligibility() async {}

  @override
  Future<void> startShareTracking() async {}

  @override
  Future<void> delegatePendingBundles({String? mnemonic}) async {
    delegations.add(mnemonic);
    sdk.run(signer: mnemonic != null);
    _publish();
  }

  @override
  Future<void> prepareKeystoneSigning() async {
    final bundles = _unsigned();
    if (bundles.isEmpty) return;
    sdk.signed.addAll(bundles);
    sdk.log.add('keystone scan $bundles');
  }

  @override
  Future<void> prepareLedgerSigning() async {
    _publishLedgerRequests(_unsigned());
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
    _publish();
  }

  @override
  Future<void> delegatePendingBundlesWithLedgerSignatures() async {
    sdk.run(signer: true, hardware: true);
    _publish();
  }

  @override
  Future<void> recordBallotIntents({
    required List<VotingDraftVote> draftVotes,
    List<int>? allProposalIds,
  }) async {
    sdk.intents = true;
    _publish();
  }

  /// Records the intents and runs the round without a signer, as the real
  /// casts do.
  @override
  Future<void> castVotes({
    required List<VotingDraftVote> draftVotes,
    List<int>? allProposalIds,
  }) async {
    sdk.intents = true;
    sdk.run(signer: false);
    _publish();
  }

  @override
  Future<bool> refreshImmediateShareConfirmation() async {
    final confirmed = sdk.confirmImmediateShare();
    _publish();
    return confirmed;
  }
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

/// A container whose job for [_key] submits [draft] through [session].
ProviderContainer _sessionContainer(
  _SdkSession session, {
  Map<int, int> draft = const {1: 0},
  List<Override> extra = const [],
}) {
  final container = ProviderContainer(
    overrides: [
      votingActiveAccountUuidProvider.overrideWithValue(
        () async => _key.accountUuid,
      ),
      accountProvider.overrideWith(_SoftwareAccount.new),
      votingSubmissionSessionProvider(_key).overrideWith(() => session),
      votingDraftPersistenceProvider.overrideWithValue(
        MemoryVotingDrafts(VotingDraftState(choices: draft)),
      ),
      ledgerVotingPcztSignerProvider.overrideWithValue(
        (_, _) async => const [
          LedgerVotingSignature(pool: 1, actionIndex: 0, signature: [0]),
        ],
      ),
      ...extra,
    ],
  );
  addTearDown(container.dispose);
  return container;
}

/// Starts the vote job for [_key].
Future<void> _start(ProviderContainer container) => container
    .read(votingSubmissionJobsProvider.notifier)
    .start(_roundId, accountUuid: _key.accountUuid);

/// Starts the vote job for [_key] and waits for it to complete or fail.
Future<VotingSubmissionJobState> _submit(ProviderContainer container) async {
  await _start(container);
  for (var i = 0; i < 400; i++) {
    final state = container.read(votingSubmissionJobProvider(_key));
    if (state.status == VotingSubmissionJobStatus.complete ||
        state.status == VotingSubmissionJobStatus.error) {
      return state;
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  fail('Timed out waiting for the job');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('a delegation through the vote driver', () {
    test('sends the batch with the seed, then casts and confirms the kept '
        'share', () async {
      final sdk = _Sdk();
      final session = _SdkSession(_key, sdk);

      final done = await _submit(_sessionContainer(session));

      expect(done.status, VotingSubmissionJobStatus.complete);
      expect(sdk.log, ['prove', 'broadcast', 'land', 'cast', 'confirm']);
      expect(session.delegations, [
        'test mnemonic',
      ], reason: 'the batch signs its registration with the account seed');
    });

    test('that took everything completes once the batch lands', () async {
      final sdk = _Sdk(keptBundle: null);
      final session = _SdkSession(_key, sdk);

      final done = await _submit(_sessionContainer(session, draft: const {}));

      expect(done.status, VotingSubmissionJobStatus.complete);
      expect(sdk.log, ['prove', 'broadcast', 'land']);
      expect(session.delegations, ['test mnemonic']);
    });

    test('sends a refused batch through the vote driver again 30 s later, '
        'until it lands', () {
      fakeAsync((async) {
        final sdk = _Sdk(refusals: 1);
        final session = _SdkSession(_key, sdk);
        final container = _sessionContainer(session);
        VotingSubmissionJobState job() =>
            container.read(votingSubmissionJobProvider(_key));

        _start(container);
        async.flushMicrotasks();
        expect(sdk.log, ['prove', 'broadcast', 'refused']);
        expect(job().status, VotingSubmissionJobStatus.running);
        expect(job().errorMessage, isNull);

        async.elapse(const Duration(seconds: 29));
        expect(session.delegations, hasLength(1));

        async.elapse(const Duration(seconds: 1));
        expect(session.delegations, hasLength(2));
        expect(sdk.log, [
          'prove',
          'broadcast',
          'refused',
          'land',
          'cast',
          'confirm',
        ]);
        expect(job().status, VotingSubmissionJobStatus.complete);
      });
    });

    test(
      'ends as not counted when voting ends with the batch refused',
      () async {
        final sdk = _Sdk(refusals: 1);
        final session = _SdkSession(
          _key,
          sdk,
          voteEnd: DateTime.now().subtract(const Duration(seconds: 1)),
        );

        final done = await _submit(_sessionContainer(session));

        expect(done.status, VotingSubmissionJobStatus.error);
        expect(
          done.errorMessage,
          const VotingNotice(VotingNoticeKind.proxyNotCounted),
        );
        expect(session.delegations, hasLength(1));
      },
    );

    // Bug 5: once the round closed, completion was read from the
    // delegation's status, which ignores the kept share.
    test('a round that closes with the batch landed and the kept share '
        'unrevealed ends as expired, not complete', () async {
      final sdk = _Sdk(reveals: false);
      final session = _SdkSession(
        _key,
        sdk,
        voteEnd: DateTime.now().subtract(const Duration(seconds: 1)),
      );

      final done = await _submit(_sessionContainer(session));

      expect(sdk.log, containsAllInOrder(['land', 'cast']));
      expect(done.status, VotingSubmissionJobStatus.error);
      expect(
        done.errorMessage,
        const VotingNotice(VotingNoticeKind.immediateShareExpired),
      );
    });

    test('Continue voting after a relaunch sends the batch the submit '
        'committed, then casts the recorded answers', () async {
      // The app was killed after the commit, before the batch went out. The
      // submit recorded the kept share's answers, and the draft is gone.
      final sdk = _Sdk()
        ..batch = _Batch.proved
        ..intents = true;
      final session = _SdkSession(_key, sdk);
      final container = _sessionContainer(session, draft: const {});
      await container.read(votingSubmissionSessionProvider(_key).future);
      expect(sdk.log, isEmpty, reason: 'nothing restarts on its own');

      final done = await _submit(container);

      expect(done.status, VotingSubmissionJobStatus.complete);
      expect(sdk.log, ['broadcast', 'land', 'cast', 'confirm']);
      expect(session.delegations, ['test mnemonic']);
    });
  });

  group('a hardware delegation whose kept bundle signs at its first cast', () {
    test('signs both bundles in one Keystone scan before proving', () async {
      final sdk = _Sdk(keptBundle: 1);
      final session = _SdkSession(
        _key,
        sdk,
        hardware: HardwareSignerKind.keystone,
      );

      final done = await _submit(_sessionContainer(session));

      expect(done.status, VotingSubmissionJobStatus.complete);
      expect(sdk.log, [
        'keystone scan [0, 1]',
        'prove',
        'broadcast',
        'land',
        'cast',
        'confirm',
      ]);
    });

    test('approves both bundles on the Ledger before proving', () async {
      final sdk = _Sdk(keptBundle: 1);
      final session = _SdkSession(
        _key,
        sdk,
        hardware: HardwareSignerKind.ledger,
      );

      final done = await _submit(_sessionContainer(session));

      expect(done.status, VotingSubmissionJobStatus.complete);
      expect(sdk.log, [
        'ledger approval 0',
        'ledger approval 1',
        'prove',
        'broadcast',
        'land',
        'cast',
        'confirm',
      ]);
    });
  });
}
