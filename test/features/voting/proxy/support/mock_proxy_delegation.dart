import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:zcash_wallet/src/features/voting/proxy/proxy_delegation_providers.dart';
import 'package:zcash_wallet/src/features/voting/proxy/proxy_delegation_models.dart';
import 'package:zcash_wallet/src/features/voting/proxy/proxy_delegator_client.dart';
import 'package:zcash_wallet/src/features/voting/proxy/proxy_registry_client.dart';
import 'package:zcash_wallet/src/features/voting/voting_flow_models.dart';
import 'proxy_values.dart';

/// Mutable inputs for [MockProxyDelegation]. Tests change fields between
/// steps to move the mock through every state.
class ProxyMockScenario {
  /// Creates a scenario.
  ProxyMockScenario({
    required this.round,
    required this.delegates,
    this.availability = const ProxyAvailability(
      kind: ProxyAvailabilityKind.available,
      usedElsewhere: false,
    ),
    this.availabilityCannotVerify = false,
    this.listUnavailable = false,
    Set<int>? listed,
    Map<int, DelegateCheck>? checks,
    this.status,
  }) : listed = listed ?? {for (final entry in delegates) entry.index},
       checks = checks ?? {};

  /// The shared test round: the delegates and questions below.
  factory ProxyMockScenario.development({required DateTime now}) {
    final delegates = [
      for (final (i, seed) in _developmentDelegates.indexed)
        _developmentEntry(i + 1, seed),
    ];
    return ProxyMockScenario(
      round: ProxyRoundContext(
        voteEndTime: now.add(const Duration(days: 3)),
        eligibleBallots: BigInt.from(400),
      ),
      delegates: delegates,
      listed: {
        for (final (i, seed) in _developmentDelegates.indexed)
          if (seed.listed) i + 1,
      },
    );
  }

  /// Round facts; the mock answers every round id with these.
  ProxyRoundContext round;

  /// The round's title, as its session shows it.
  final String title = 'Mock proxy delegation round';

  /// The round's proposals in id order, as its session shows them.
  final List<VotingProposalView> proposals = _developmentProposals;

  /// Every registered delegate the mock knows. Browse shows the ones in
  /// [listed], in order; search and paste find any of them.
  List<ProxyDelegateListing> delegates;

  /// The indices Vizor's wallet list has a row for.
  Set<int> listed;

  /// Result of [MockProxyDelegation.availability].
  ProxyAvailability availability;

  /// Makes availability fail as a trust-anchor verification failure.
  bool availabilityCannotVerify;

  /// Browse has no verified wallet list.
  bool listUnavailable;

  /// Pre-proving check per delegate index; missing means ok.
  Map<int, DelegateCheck> checks;

  /// The committed allocation, or null before delegating.
  ProxyAllocationStatus? status;

  /// Makes the pre-proving check fail as it does when no proof host serves
  /// evidence the reader verifies.
  bool checkCannotVerify = false;
}

/// The delegator screens' test double for both of their clients: the
/// delegator calls and the registry.
class MockProxyDelegation implements ProxyDelegatorClient, ProxyRegistryClient {
  /// Creates a mock over [scenario].
  MockProxyDelegation(this.scenario);

  /// Inputs; tests may change them between steps.
  final ProxyMockScenario scenario;

  /// Requests the screens committed, for assertions.
  final List<ProxyAllocationRequest> commits = [];

  /// Number of availability and check calls, for assertions.
  int availabilityCalls = 0;

  /// See [availabilityCalls].
  int checkCalls = 0;

  @override
  Future<ProxyRoundContext> roundContext() async => scenario.round;

  @override
  Future<ProxyAvailability> availability() async {
    availabilityCalls++;
    if (scenario.availabilityCannotVerify) {
      throw const ProxyDelegationError(
        kind: ProxyDelegationErrorKind.cannotVerify,
      );
    }
    return scenario.availability;
  }

  @override
  Future<ProxyDelegateBrowse> browse() async {
    if (scenario.listUnavailable) {
      return const ProxyDelegateBrowse(listed: [], listUnavailable: true);
    }
    return ProxyDelegateBrowse(
      listed: [
        for (final entry in scenario.delegates)
          if (scenario.listed.contains(entry.index)) entry,
      ],
      listUnavailable: false,
    );
  }

  /// Exact handle search over the live entries: the handle,
  /// case-insensitive and with or without `@`.
  @override
  Future<List<ProxyDelegateListing>> search(String query) async {
    var needle = query.trim().toLowerCase();
    if (needle.startsWith('@')) needle = needle.substring(1);
    return [
      for (final entry in scenario.delegates)
        if (entry.handle == needle &&
            entry.status != DelegateEntryStatus.retired)
          entry,
    ];
  }

  /// Paste or scan: the first word of [text] that is a mock `sv1…`
  /// address.
  @override
  Future<DelegateLookup> lookup(String text) async {
    final address = text
        .split(RegExp(r'\s+'))
        .where((word) => word.startsWith('sv1'))
        .firstOrNull;
    final entry = scenario.delegates
        .where((entry) => entry.address == address)
        .firstOrNull;
    return DelegateLookup(
      kind: address == null
          ? DelegateLookupKind.unrecognized
          : entry == null
          ? DelegateLookupKind.notFound
          : DelegateLookupKind.found,
      listing: entry,
    );
  }

  @override
  Future<ProxyAllocationPreview> preview(
    ProxyAllocationRequest request,
  ) async => planMockProxyAllocation(
    request,
    eligibleBallots: scenario.round.eligibleBallots,
  );

  @override
  Future<List<ConfirmedDelegate>> check(
    String roundId,
    List<ProxyDelegateChoice> choices,
  ) async {
    checkCalls++;
    if (scenario.checkCannotVerify) {
      throw const ProxyDelegationError(
        kind: ProxyDelegationErrorKind.cannotVerify,
      );
    }
    return [
      for (final choice in choices)
        ConfirmedDelegate(
          check: scenario.checks[choice.delegateIndex] ?? DelegateCheck.ok,
          listing: scenario.delegates
              .where((entry) => entry.index == choice.delegateIndex)
              .firstOrNull,
        ),
    ];
  }

  /// Checks the delegates again, as the real repository does, and commits
  /// only when every verdict is ok.
  @override
  Future<void> commit(
    ProxyAllocationRequest request, {
    required ProxyAllocationPreview confirmed,
  }) async {
    final checked = await check(request.roundId, request.choices);
    if (checked.any((delegate) => delegate.check != DelegateCheck.ok)) {
      throw const ProxyReviewChangedException();
    }
    final preview = await this.preview(request);
    commits.add(request);
    final status = ProxyAllocationStatus(
      delegations: [
        for (final (i, choice) in request.choices.indexed)
          ProxyDelegationView(
            delegateIndex: choice.delegateIndex,
            handle: choice.handle,
            ballots: preview.delegations[i].ballots,
            stage: ProxyDelegationStage.preparing,
            ballot: proxyBallot(DelegateBallotKind.noBallotYet),
          ),
      ],
      keptBallots: preview.keptBallots,
    );
    scenario.status = status;
  }

  @override
  Future<ProxyAllocationStatus?> status() async => scenario.status;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Overrides the screens' delegator calls, for every round and account,
/// and their registry with [mock].
List<Override> mockProxyClients(MockProxyDelegation mock) => [
  proxyDelegatorClientProvider.overrideWith((_, _) => mock),
  proxyRegistryClientProvider.overrideWithValue(mock),
];

/// Stand-in for zcash_voting's planner (plan section 4.4, Rounding):
/// Hamilton largest remainder over the delegates and the kept share; then
/// at least one ballot per delegate, funded by the kept share or the largest
/// delegate. Packing is
/// not modelled: one bundle, one delegation commitment per delegate.
ProxyAllocationPreview planMockProxyAllocation(
  ProxyAllocationRequest request, {
  required BigInt eligibleBallots,
}) {
  final choices = request.choices;
  if (choices.isEmpty || choices.length > kProxyMaxDelegates) {
    throw ProxyDelegationError(
      kind: ProxyDelegationErrorKind.other,
      detail: 'needs 1 to $kProxyMaxDelegates delegates, got ${choices.length}',
    );
  }
  final assigned = choices.fold(0, (sum, choice) => sum + choice.percentBps);
  if (choices.any((choice) => choice.percentBps <= 0) ||
      assigned > kProxyFullBps) {
    throw const ProxyDelegationError(
      kind: ProxyDelegationErrorKind.other,
      detail: 'invalid split',
    );
  }
  if (eligibleBallots < BigInt.from(choices.length)) {
    throw const ProxyDelegationError(
      kind: ProxyDelegationErrorKind.notEnoughVotingPower,
    );
  }
  final weights = [
    for (final choice in choices) choice.percentBps,
    kProxyFullBps - assigned,
  ];
  final full = BigInt.from(kProxyFullBps);
  final ballots = [
    for (final weight in weights) eligibleBallots * BigInt.from(weight) ~/ full,
  ];
  final remainders = [
    for (final weight in weights)
      (eligibleBallots * BigInt.from(weight)).remainder(full),
  ];
  var leftover = eligibleBallots - ballots.fold(BigInt.zero, (a, b) => a + b);
  final order = List.generate(weights.length, (i) => i)
    ..sort((a, b) {
      final byRemainder = remainders[b].compareTo(remainders[a]);
      return byRemainder != 0 ? byRemainder : a.compareTo(b);
    });
  for (final i in order) {
    if (leftover <= BigInt.zero) break;
    ballots[i] += BigInt.one;
    leftover -= BigInt.one;
  }
  final keepIndex = weights.length - 1;
  for (var i = 0; i < choices.length; i++) {
    if (ballots[i] > BigInt.zero) continue;
    if (ballots[keepIndex] > BigInt.zero) {
      ballots[keepIndex] -= BigInt.one;
    } else {
      var donor = 0;
      for (var j = 1; j < choices.length; j++) {
        if (ballots[j] > ballots[donor]) donor = j;
      }
      ballots[donor] -= BigInt.one;
    }
    ballots[i] = BigInt.one;
  }
  return ProxyAllocationPreview(
    delegations: [
      for (final (i, choice) in choices.indexed)
        ProxyPreviewDelegation(
          delegateIndex: choice.delegateIndex,
          ballots: ballots[i],
        ),
    ],
    keptBallots: ballots[keepIndex],
    dcCount: choices.length,
    bundleCount: 1,
    singleShare: false,
  );
}

/// A deterministic mock `sv1` address for [seed] and its fingerprint, the
/// address's first 16 data characters. The checksum is not real.
({String address, String fingerprint}) mockProxyDelegateAddress(String seed) {
  const alphabet = 'qpzry9x8gf2tvdw0s3jn54khce6mua7l';
  final bytes = [
    ...sha256.convert(utf8.encode('mock-address:$seed')).bytes,
    ...sha256.convert(utf8.encode('mock-address-tail:$seed')).bytes,
  ];
  final chars = [for (final byte in bytes) alphabet[byte % 32]].join();
  final fingerprint = [
    for (var i = 0; i < 16; i += 4) chars.substring(i, i + 4),
  ].join('-');
  return (address: 'sv1${chars.substring(0, 38)}', fingerprint: fingerprint);
}

typedef _DevelopmentDelegate = ({
  String handle,
  String? name,
  bool listed,
  bool retired,
});

const List<_DevelopmentDelegate> _developmentDelegates = [
  (
    handle: 'alice_votes',
    name: 'Alice Moreau',
    listed: true,
    retired: false,
  ),
  (
    handle: 'bjorn_dev',
    name: 'Bjorn Lindqvist',
    listed: true,
    retired: false,
  ),
  (
    handle: 'chidi_node',
    name: 'Chidi Okafor',
    listed: true,
    retired: false,
  ),
  (
    handle: 'dana_research',
    name: 'Dana Reyes',
    listed: true,
    retired: false,
  ),
  (
    handle: 'emeka',
    name: 'Emeka Nwosu',
    listed: true,
    retired: false,
  ),
  (
    handle: 'freya_z',
    name: 'Freya Holm',
    listed: true,
    retired: false,
  ),
  (
    handle: 'gustavo',
    name: 'Gustavo Prado',
    listed: true,
    retired: false,
  ),
  (
    handle: 'hana_k',
    name: 'Hana Kobayashi',
    listed: true,
    retired: false,
  ),
  (
    handle: 'ines_p',
    name: 'Ines Pereira',
    listed: true,
    retired: false,
  ),
  (
    handle: 'jonas_vote',
    name: 'Jonas Weber',
    listed: true,
    retired: false,
  ),
  (
    handle: 'kofi_m',
    name: null,
    listed: false,
    retired: false,
  ),
  (
    handle: 'lena_old',
    name: 'Lena Fischer',
    listed: true,
    retired: true,
  ),
];

/// Builds the test entry at [index] from [seed].
ProxyDelegateListing _developmentEntry(int index, _DevelopmentDelegate seed) {
  final address = mockProxyDelegateAddress(seed.handle);
  return ProxyDelegateListing(
    index: index,
    address: address.address,
    fingerprint: address.fingerprint,
    reviewed: seed.listed && !seed.retired,
    handle: seed.handle,
    displayName: seed.listed ? seed.name : null,
    status: seed.retired
        ? DelegateEntryStatus.retired
        : DelegateEntryStatus.active,
  );
}

const _developmentProposals = [
  VotingProposalView(
    id: 1,
    title: 'Raise the default fee for shielded transactions',
    description: '',
    options: [
      VotingOptionView(index: 0, label: 'Yes'),
      VotingOptionView(index: 1, label: 'No'),
    ],
  ),
  VotingProposalView(
    id: 2,
    title: 'Fund the wallet usability grant',
    description: '',
    options: [
      VotingOptionView(index: 0, label: 'Fund in full'),
      VotingOptionView(index: 1, label: 'Fund half'),
      VotingOptionView(index: 2, label: "Don't fund"),
    ],
  ),
  VotingProposalView(
    id: 3,
    title: 'Adopt the new governance calendar',
    description: '',
    options: [
      VotingOptionView(index: 0, label: 'Yes'),
      VotingOptionView(index: 1, label: 'No'),
    ],
  ),
];
