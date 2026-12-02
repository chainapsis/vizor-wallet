import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/features/voting/proxy/proxy_delegation_models.dart';
import 'package:zcash_wallet/src/features/voting/proxy/proxy_delegation_providers.dart';
import 'package:zcash_wallet/src/features/voting/proxy/proxy_delegator_client.dart';
import 'package:zcash_wallet/src/features/voting/proxy/proxy_registry_client.dart';
import 'package:zcash_wallet/src/features/voting/voting_flow_models.dart';
import 'package:zcash_wallet/src/providers/voting/voting_config_provider.dart';
import 'package:zcash_wallet/src/providers/voting/voting_participation_provider.dart';
import 'package:zcash_wallet/src/providers/voting/voting_service_providers.dart';
import 'package:zcash_wallet/src/providers/voting/voting_session_provider.dart';
import 'package:zcash_wallet/src/providers/voting/voting_share_tracking_registry_provider.dart';
import 'package:zcash_wallet/src/providers/voting/voting_state.dart';
import 'package:zcash_wallet/src/rust/api/voting.dart' as rust_api;
import 'package:zcash_wallet/src/rust/api/voting_session.dart'
    show ApiBallotIntent;
import 'package:zcash_wallet/src/rust/third_party/zcash_voting/config.dart';
import 'package:zcash_wallet/src/rust/third_party/zcash_voting/wire.dart'
    as rust_wire;
import 'package:zcash_wallet/src/services/voting/voting_api_client.dart';
import 'package:zcash_wallet/src/services/voting/voting_participation_client.dart';

import 'support/proxy_rust_fake.dart';
import 'support/proxy_values.dart';

const _key = VotingSessionKey(
  roundId: '0101010101010101010101010101010101010101010101010101010101010101',
  accountUuid: 'account-1',
);

/// The vote chain's answers, every read recorded in order.
class _Chain implements VotingApiClient {
  final reads = <String>[];

  @override
  Future<Uint8List?> getChainBody(
    List<String> pathSegments, {
    Map<String, String>? query,
    bool allowNotFound = false,
  }) async {
    reads.add(pathSegments.first);
    return Uint8List.fromList(utf8.encode('{}'));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The round session the proxy calls run on: the round offers delegation
/// while [offered], availability answers as [availabilityFor] says, and a
/// commit is recorded.
class _RoundSession implements VotingRoundSession {
  bool offered = true;

  /// Availability's answer for what the gov nullifiers proof says, null
  /// when it proves nothing; throwing is allowed.
  rust_wire.ProxyAvailability Function(bool? spent) availabilityFor = (_) =>
      const rust_wire.ProxyAvailability(
        kind: rust_wire.ProxyAvailabilityKind.available,
        usedElsewhere: false,
      );

  /// The proof each availability call was given.
  final availabilityCalls = <bool?>[];

  /// The committed evidence and kept answers.
  ({String evidence, List<ApiBallotIntent> keptAnswers})? committed;

  @override
  Future<bool> proxyOffered() async => offered;

  @override
  Future<rust_wire.ProxyAvailability> proxyAvailability({
    required List<int> protocolCapabilities,
    Uint8List? proxyDelegationParams,
    bool? govNullifierSpent,
  }) async {
    availabilityCalls.add(govNullifierSpent);
    return availabilityFor(govNullifierSpent);
  }

  @override
  Future<void> proxyCommit({
    required ProxyAllocationRequest request,
    required ProxyAllocationPreview confirmed,
    required String evidence,
    required List<ApiBallotIntent> keptAnswers,
  }) async => committed = (evidence: evidence, keptAnswers: keptAnswers);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The session's authenticated round, one proposal and a vote end, which
/// runs the proxy calls on [_rustSession].
class _Session extends VotingSubmissionSessionNotifier {
  _Session(this._onSetup, this._rustSession) : super(_key);

  /// Called for each delegation setup run.
  final void Function() _onSetup;

  final _RoundSession _rustSession;

  /// How many times the round was read for its access.
  int accessReads = 0;

  /// Whether each round session bound the round hotkey.
  final hotkeyBound = <bool>[];

  @override
  Future<void> ensureProxyBundleSetup() async => _onSetup();

  @override
  Future<VotingSessionState> build() async => VotingSessionState(
    roundId: _key.roundId,
    accountUuid: _key.accountUuid,
    round: _access.round,
  );

  @override
  Future<VotingProxyRoundAccess> proxyRoundAccess() async {
    accessReads++;
    return _access;
  }

  @override
  Future<T> withProxyRoundSession<T>(
    Future<T> Function(
      VotingRoundSession session,
      VotingProxyRoundAccess access,
    )
    body, {
    bool withHotkey = false,
  }) {
    hotkeyBound.add(withHotkey);
    return body(_rustSession, _access);
  }

  static final _access = VotingProxyRoundAccess(
    apiContext: _Context(),
    round: VotingRoundDetails(
      roundId: _key.roundId,
      title: 'Fake round',
      status: 'SESSION_STATUS_ACTIVE',
      snapshotHeight: 100,
      eaPk: Uint8List(32),
      ncRoot: Uint8List(32),
      nullifierImtRoot: Uint8List(32),
      rawJson: const {
        'vote_end_time': 1791000000,
        'proposals': [
          {
            'id': 1,
            'title': 'First question',
            'options': [
              {'index': 0, 'label': 'Yes'},
            ],
          },
        ],
      },
    ),
  );
}

class _Context implements rust_api.ApiVotingRoundContext {
  @override
  String get dbPath => '/fake/wallet.db';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The participation reader, whose check finds [used] notes.
class _Participation implements VotingParticipationClient {
  int used = 0;
  int checks = 0;

  /// Whether each check read cached unspent notes again.
  final requeried = <bool>[];

  @override
  Future<VotingParticipationResult> check(
    rust_api.ApiVotingRoundContext context,
    DateTime Function() clock,
    bool Function() isCurrent, {
    bool requeryUnspent = false,
  }) async {
    checks++;
    requeried.add(requeryUnspent);
    return VotingParticipationResult(
      fingerprint: 'notes',
      usedCount: used,
      noteCount: 2,
      remainingEligible: used == 0,
      localState: false,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The registry's pre-proving check, giving [verdicts] with fixed evidence.
class _Registry implements ProxyRegistryClient {
  List<DelegateCheck> verdicts = const [DelegateCheck.ok];

  @override
  Future<ProxyRegistryCheck> checkWithEvidence(
    String roundId,
    List<ProxyDelegateChoice> choices,
  ) async => (
    delegates: [for (final check in verdicts) ConfirmedDelegate(check: check)],
    evidence: 'evidence',
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Config extends VotingConfigNotifier {
  @override
  Future<ResolvedVotingConfig> build() async => const ResolvedVotingConfig(
    sourceFingerprint: 'source',
    trustedKeyFingerprint: 'keys',
    dynamicConfigFingerprint: 'dynamic',
    voteServers: [ServiceEndpoint(url: 'https://vote.example', label: '')],
    pirEndpoints: [],
    pirLayout: PirLayout(
      pirDepth: 19,
      tier0Layers: 12,
      tier1Layers: 7,
      polyLen: 4096,
    ),
    supportedVersions: SupportedVersions(
      pir: ['v0'],
      voteProtocol: 'v0',
      tally: 'v0',
      voteServer: 'v1',
    ),
    authenticatedRounds: [],
    skippedRoundIds: [],
    conditions: [],
  );
}

void main() {
  useProxyRustFake();
  late ProxyRustFake bridge;
  late _Chain chain;
  late _Participation participation;
  late _Registry registry;
  late ProxyDelegatorClient client;
  late VotingShareTrackingRegistry shareTracking;
  late _RoundSession rustSession;
  late _Session session;
  late int setups;
  late ProviderContainer container;
  setUp(() {
    setups = 0;
    bridge = proxyRust;
    chain = _Chain();
    participation = _Participation();
    registry = _Registry();
    rustSession = _RoundSession();
    session = _Session(() => setups++, rustSession);
    container = ProviderContainer(
      overrides: [
        votingSubmissionSessionProvider(_key).overrideWith(() => session),
        votingWalletDbPathProvider.overrideWithValue(
          () async => '/fake/wallet.db',
        ),
        votingConfigProvider.overrideWith(_Config.new),
        votingApiClientProvider.overrideWith((_, _) => chain),
        votingParticipationClientProvider.overrideWithValue(participation),
        proxyRegistryClientProvider.overrideWithValue(registry),
      ],
    );
    addTearDown(container.dispose);
    client = container.read(proxyDelegatorClientProvider(_key));
    shareTracking = container.read(votingShareTrackingRegistryProvider);
  });

  test('availability fetches the chain only for a round that offers '
      'delegation, and proves the gov nullifiers only once it asks for '
      'them', () async {
    rustSession.offered = false;
    expect(
      (await client.availability()).kind,
      ProxyAvailabilityKind.unsupported,
    );
    expect(chain.reads, isEmpty);
    expect(rustSession.availabilityCalls, isEmpty);

    rustSession.offered = true;
    rustSession.availabilityFor = (spent) => switch (spent) {
      null => throw const rust_wire.ProxyDelegationError(
        kind: rust_wire.ProxyDelegationErrorKind.cannotVerify,
      ),
      _ => rust_wire.ProxyAvailability(
        kind: rust_wire.ProxyAvailabilityKind.available,
        usedElsewhere: spent,
      ),
    };
    expect((await client.availability()).kind, ProxyAvailabilityKind.available);
    expect(chain.reads, ['protocol-capabilities', 'proxy-delegation-params']);
    expect(rustSession.availabilityCalls, [null, false]);

    participation.used = 1;
    expect((await client.availability(fresh: true)).usedElsewhere, isTrue);
    expect(participation.requeried, [false, true]);

    rustSession.availabilityFor = (_) => const rust_wire.ProxyAvailability(
      kind: rust_wire.ProxyAvailabilityKind.unsupported,
      usedElsewhere: false,
    );
    await client.availability();
    expect(participation.checks, 2, reason: 'an earlier gate answered');
  });

  test('availability proves nothing while the account is being deleted, '
      'and reads no notes', () async {
    rustSession.availabilityFor = (spent) => spent == null
        ? throw const rust_wire.ProxyDelegationError(
            kind: rust_wire.ProxyDelegationErrorKind.cannotVerify,
          )
        : const rust_wire.ProxyAvailability(
            kind: rust_wire.ProxyAvailabilityKind.available,
            usedElsewhere: false,
          );
    await shareTracking.quiesceAndDrain(accountUuid: _key.accountUuid);

    await expectLater(
      client.availability(),
      throwsA(
        isA<rust_wire.ProxyDelegationError>().having(
          (error) => error.kind,
          'kind',
          rust_wire.ProxyDelegationErrorKind.cannotVerify,
        ),
      ),
    );
    expect(participation.checks, 0);
  });

  test('commit proves the delegates again and commits only with every '
      'verdict ok', () async {
    final request = ProxyAllocationRequest(
      roundId: _key.roundId,
      choices: const [
        ProxyDelegateChoice(
          delegateIndex: 3,
          percentBps: 5000,
          handle: 'delegate3',
          address: 'sv1delegate3',
        ),
      ],
    );
    final confirmed = ProxyAllocationPreview(
      delegations: [
        ProxyPreviewDelegation(delegateIndex: 3, ballots: BigInt.from(100)),
      ],
      keptBallots: BigInt.from(100),
      dcCount: 1,
      bundleCount: 1,
      singleShare: false,
    );
    for (final verdict in [DelegateCheck.suspended, DelegateCheck.mismatch]) {
      registry.verdicts = [verdict];
      await expectLater(
        client.commit(request, confirmed: confirmed),
        throwsA(isA<ProxyReviewChangedException>()),
        reason: verdict.name,
      );
      expect(rustSession.committed, isNull);
    }

    expect(setups, 0, reason: 'a refused check sets nothing up');

    registry.verdicts = const [DelegateCheck.ok];
    await client.commit(
      request,
      confirmed: confirmed,
      answers: const [VotingDraftVote(proposalId: 1, choice: 0, numOptions: 1)],
    );
    expect(setups, 1, reason: 'the commit sets up delegation first');
    expect(
      rustSession.committed!.evidence,
      'evidence',
      reason: 'the commit verifies the evidence its check read',
    );
    expect(rustSession.committed!.keptAnswers, [
      const ApiBallotIntent(proposalId: 1, skipped: false, choice: 0),
    ]);
    expect(session.hotkeyBound, [true], reason: 'the slots need the hotkey');
  });

  test('status fetches the ballot list only once local state holds an '
      'allocation', () async {
    expect(await client.status(), isNull);
    expect(chain.reads, isEmpty);
    expect(bridge.statusReads, [false]);

    bridge.allocation = proxyProgress(delegations: const []);
    expect(await client.status(), isNotNull);
    expect(chain.reads, ['delegate-ballots']);
    expect(bridge.statusReads, [false, false, true]);
    expect(session.accessReads, 2, reason: 'one round read per status');
  });

  test('progress reads the round the session loaded, with no round '
      'request', () async {
    container.listen(votingSubmissionSessionProvider(_key), (_, _) {});
    await container.read(votingSubmissionSessionProvider(_key).future);
    bridge.allocation = proxyProgress(delegations: const []);
    expect(await client.progress(), isNotNull);
    expect(bridge.statusReads, [false]);
    expect(session.accessReads, 0);
  });

  test('a round reads as active or closed from its status', () {
    final closed = {
      'SESSION_STATUS_ACTIVE': false,
      'SESSION_STATUS_PENDING': false,
      '1': false,
      'SESSION_STATUS_TALLYING': true,
      'SESSION_STATUS_FINALIZED': true,
      '2': true,
      '3': true,
      'something new': false,
    };
    for (final MapEntry(:key, :value) in closed.entries) {
      expect(proxyRoundClosed(key), value, reason: key);
    }
  });
}
