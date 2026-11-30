import 'dart:typed_data';

import 'package:zcash_wallet/src/features/voting/proxy/proxy_delegation_models.dart';

/// A delegate's ballot view of [kind] with [options], one per proposal.
DelegateBallotView proxyBallot(
  DelegateBallotKind kind, [
  List<int> options = const [],
]) => DelegateBallotView(kind: kind, options: Uint32List.fromList(options));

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

/// zcash_voting's outcome of [delegations] in miniature
/// (`ProxyAllocationStatus::outcome`): [expired] once the vote end passed,
/// [refused] while the chain refuses a batch, and [revealsConfirmed] once
/// every DC share sent at once is revealed.
ProxyAllocationOutcome proxyOutcome(
  List<ProxyDelegationView> delegations, {
  bool revealsConfirmed = true,
  bool refused = false,
  bool expired = false,
}) {
  final stages = [for (final view in delegations) view.stage];
  if (stages.isNotEmpty &&
      stages.every((stage) => stage == ProxyDelegationStage.handedOff) &&
      revealsConfirmed) {
    return ProxyAllocationOutcome.complete;
  }
  if (stages.contains(ProxyDelegationStage.notCounted)) {
    return ProxyAllocationOutcome.notCounted;
  }
  if (expired) return ProxyAllocationOutcome.expired;
  if (refused) return ProxyAllocationOutcome.refused;
  if (stages.contains(ProxyDelegationStage.preparing)) {
    return ProxyAllocationOutcome.preparing;
  }
  if (stages.contains(ProxyDelegationStage.submitting)) {
    return ProxyAllocationOutcome.submitting;
  }
  return ProxyAllocationOutcome.handingOff;
}

/// The delegation job's snapshot, keeping nothing, with its outcome as
/// [proxyOutcome] reads it.
ApiProxyAllocation proxyProgress({
  required List<ProxyDelegationView> delegations,
  bool immediateRevealsConfirmed = true,
  bool refusedByChain = false,
  bool expired = false,
}) => ApiProxyAllocation(
  delegations: delegations,
  keptBallots: BigInt.zero,
  immediateRevealsConfirmed: immediateRevealsConfirmed,
  outcome: proxyOutcome(
    delegations,
    revealsConfirmed: immediateRevealsConfirmed,
    refused: refusedByChain,
    expired: expired,
  ),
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
