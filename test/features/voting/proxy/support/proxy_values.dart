import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/features/voting/proxy/proxy_delegation_models.dart';

/// A delegate's ballot view of [kind] with [options], one per proposal.
DelegateBallotView proxyBallot(
  DelegateBallotKind kind, [
  List<int> options = const [],
]) => DelegateBallotView(kind: kind, options: Uint32List.fromList(options));

/// Matches a ballot view of [kind] with [options].
Matcher isProxyBallot(
  DelegateBallotKind kind, [
  List<int> options = const [],
]) => isA<DelegateBallotView>()
    .having((ballot) => ballot.kind, 'kind', kind)
    .having((ballot) => ballot.options, 'options', options);

/// A committed delegation's view, with no ballot yet unless said.
ProxyDelegationView proxyView({
  required int delegateIndex,
  required String handle,
  required BigInt ballots,
  required ProxyDelegationStage stage,
  DelegateBallotView? ballot,
}) => ProxyDelegationView(
  delegateIndex: delegateIndex,
  handle: handle,
  ballots: ballots,
  stage: stage,
  ballot: ballot ?? proxyBallot(DelegateBallotKind.noBallotYet),
);

/// The delegation job's snapshot, keeping nothing and with every flag off
/// unless set.
ApiProxyAllocation proxyProgress({
  required List<ProxyDelegationView> delegations,
  bool plannedImmediate = false,
  bool immediateRevealConfirmed = false,
  bool refusedByChain = false,
}) => ApiProxyAllocation(
  delegations: delegations,
  keptBallots: BigInt.zero,
  plannedImmediate: plannedImmediate,
  immediateRevealConfirmed: immediateRevealConfirmed,
  refusedByChain: refusedByChain,
);

/// An active listing with the address `sv1<handle>`.
ProxyDelegateListing proxyListingOf({
  required int index,
  required String handle,
  required bool reviewed,
  String? displayName,
}) => ProxyDelegateListing(
  index: index,
  handle: handle,
  address: 'sv1$handle',
  fingerprint: 'qqqs-yqcy-q5rq-wzqf',
  reviewed: reviewed,
  displayName: displayName,
  status: DelegateEntryStatus.active,
);
