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
import 'package:zcash_wallet/src/providers/voting/voting_state.dart';
import 'package:zcash_wallet/src/rust/api/proxy_delegator.dart' as rust;
import 'package:zcash_wallet/src/rust/api/voting.dart' as rust_api;
import 'package:zcash_wallet/src/rust/third_party/zcash_voting/config.dart';
import 'package:zcash_wallet/src/rust/third_party/zcash_voting/wire.dart'
    as rust_wire;
import 'package:zcash_wallet/src/services/voting/voting_api_client.dart';
import 'package:zcash_wallet/src/services/voting/voting_participation_client.dart';

import 'support/proxy_delegator_fakes.dart';
import 'support/proxy_rust_fake.dart';

const _key = VotingSessionKey(
  roundId: '0101010101010101010101010101010101010101010101010101010101010101',
  accountUuid: 'account-1',
);

/// The vote chain's answers, every read recorded in order.
class _Chain implements VotingApiClient {
  final reads = <String>[];

  Uint8List _read(String name) {
    reads.add(name);
    return Uint8List.fromList(utf8.encode('{}'));
  }

  @override
  Future<Uint8List> getProtocolCapabilitiesBody() async =>
      _read('protocol-capabilities');

  @override
  Future<Uint8List> getRoundBody(String roundId) async => _read('round');

  @override
  Future<Uint8List?> getProxyDelegationParamsBody() async =>
      _read('proxy-delegation-params');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The session's authenticated round: one proposal and a vote end.
class _Session extends VotingSubmissionSessionNotifier {
  _Session() : super(_key);

  @override
  Future<VotingSessionState> build() async =>
      VotingSessionState(roundId: _key.roundId, accountUuid: _key.accountUuid);

  @override
  Future<VotingProxyRoundAccess> proxyRoundAccess() async =>
      VotingProxyRoundAccess(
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

  @override
  Future<VotingParticipationResult> check(
    rust_api.ApiVotingRoundContext context,
    DateTime Function() clock,
    bool Function() isCurrent,
  ) async {
    checks++;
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

/// The registry's pre-proving check, giving [verdicts].
class _Registry implements ProxyRegistryClient {
  List<DelegateCheck> verdicts = const [DelegateCheck.ok];

  @override
  Future<List<ApiConfirmedDelegate>> check(
    String roundId,
    List<ProxyDelegateChoice> choices,
  ) async => [for (final check in verdicts) ApiConfirmedDelegate(check: check)];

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
  late FakeProxyDelegatorRust bridge;
  late _Chain chain;
  late _Participation participation;
  late _Registry registry;
  late ProxyDelegatorClient client;
  setUp(() {
    bridge = proxyRust.delegator = FakeProxyDelegatorRust();
    chain = _Chain();
    participation = _Participation();
    registry = _Registry();
    final container = ProviderContainer(
      overrides: [
        votingSubmissionSessionProvider(_key).overrideWith(_Session.new),
        votingConfigProvider.overrideWith(_Config.new),
        votingApiClientProvider.overrideWith((_, _) => chain),
        votingParticipationClientProvider.overrideWithValue(participation),
        proxyRegistryClientProvider.overrideWithValue(registry),
      ],
    );
    addTearDown(container.dispose);
    client = container.read(proxyDelegatorClientProvider(_key));
  });

  test('availability reads the chain in zcash_voting\'s order and proves '
      'the gov nullifiers only once it asks for them', () async {
    bridge.availabilityFor = (proof) => switch (proof) {
      rust.ApiGovNullifierProof.unavailable =>
        throw const rust_wire.ProxyDelegationError(
          kind: rust_wire.ProxyDelegationErrorKind.cannotVerify,
        ),
      _ => rust.ApiProxyAvailability(
        kind: rust.ApiProxyAvailabilityKind.available,
        usedElsewhere: proof == rust.ApiGovNullifierProof.spent,
      ),
    };
    expect(
      (await client.availability()).kind,
      ApiProxyAvailabilityKind.available,
    );
    expect(chain.reads, [
      'protocol-capabilities',
      'round',
      'proxy-delegation-params',
    ]);
    expect(bridge.availabilityCalls.map((call) => call.proof), [
      rust.ApiGovNullifierProof.unavailable,
      rust.ApiGovNullifierProof.unspent,
    ]);

    participation.used = 1;
    expect((await client.availability()).usedElsewhere, isTrue);
    expect(participation.checks, 2);

    bridge.availabilityFor = (_) => const rust.ApiProxyAvailability(
      kind: rust.ApiProxyAvailabilityKind.unsupported,
      usedElsewhere: false,
    );
    await client.availability();
    expect(participation.checks, 2, reason: 'an earlier gate answered');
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
      expect(bridge.committed, isNull);
    }

    registry.verdicts = const [DelegateCheck.ok];
    await client.commit(request, confirmed: confirmed);
    expect(bridge.committed!.checks, [DelegateCheck.ok]);
    expect(bridge.committed!.roster, [1], reason: "the round's proposals");
  });

  test('a round reads as active or closed from its status', () {
    final phases = {
      'SESSION_STATUS_ACTIVE': rust.ApiProxyRoundPhase.active,
      'SESSION_STATUS_PENDING': rust.ApiProxyRoundPhase.active,
      '1': rust.ApiProxyRoundPhase.active,
      'SESSION_STATUS_TALLYING': rust.ApiProxyRoundPhase.closed,
      'SESSION_STATUS_FINALIZED': rust.ApiProxyRoundPhase.closed,
      '2': rust.ApiProxyRoundPhase.closed,
      '3': rust.ApiProxyRoundPhase.closed,
      'something new': rust.ApiProxyRoundPhase.active,
    };
    for (final MapEntry(:key, :value) in phases.entries) {
      expect(proxyRoundPhaseForStatus(key), value, reason: key);
    }
  });
}
