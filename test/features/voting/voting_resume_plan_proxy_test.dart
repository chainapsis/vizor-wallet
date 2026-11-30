import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/features/voting/voting_resume_plan.dart';
import 'package:zcash_wallet/src/rust/third_party/zcash_voting/wire.dart'
    as rust_wire;

import 'round_plan_test_utils.dart';

const _roundId =
    'cdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd';

/// A step of [kind] on bundle [bundle], for DC slot [dcSlot] when given.
rust_wire.NextStepView _step(
  rust_wire.NextStepKind kind, {
  int bundle = 0,
  int proposal = 0,
  int? dcSlot,
}) => rust_wire.NextStepView(
  kind: kind,
  bundleIndex: bundle,
  proposalId: proposal,
  choice: 0,
  shareIndex: 0,
  dcSlot: dcSlot,
);

/// A plan listing [steps], with bundle 0 confirmed.
rust_wire.RoundPlanView _plan(List<rust_wire.NextStepView> steps) =>
    apiRoundPlan(
      roundId: _roundId,
      pendingRecovery: false,
      nextSteps: steps,
      openProposals: Uint32List(0),
      allDecided: true,
      recoveredVoteWork: const [],
      delegationStatuses: [
        rust_wire.DelegationStatusView(
          bundleIndex: 0,
          phase: rust_wire.WorkflowPhaseView.confirmed,
          terminal: false,
        ),
      ],
    );

void main() {
  test('a DC share delivery is proxy work, not a vote, and its confirmation '
      'is background tracking\'s', () {
    final dcShare = _step(rust_wire.NextStepKind.submitShares, dcSlot: 2);
    final dcConfirm = _step(rust_wire.NextStepKind.confirmShare, dcSlot: 2);
    final voteShare = _step(rust_wire.NextStepKind.submitShares, proposal: 1);
    final cast = _step(rust_wire.NextStepKind.castVote, proposal: 1);

    expect(isVoteNextStep(dcShare), isFalse);
    expect(isVoteNextStep(voteShare), isTrue);
    expect(isVoteNextStep(cast), isTrue);
    expect(isProxyNextStep(dcShare), isTrue);
    expect(isProxyNextStep(dcConfirm), isFalse);
    expect(isProxyNextStep(voteShare), isFalse);
    expect(
      isProxyNextStep(_step(rust_wire.NextStepKind.proxyDelegate)),
      isTrue,
    );
    expect(
      isProxyNextStep(_step(rust_wire.NextStepKind.advanceProxyBatch)),
      isTrue,
    );

    final plan = _plan([dcShare, voteShare.copyWithBundle(1)]);
    expect(voteCarryingBundleIndexes(plan), [1]);
  });
}

extension on rust_wire.NextStepView {
  /// This step on bundle [bundle].
  rust_wire.NextStepView copyWithBundle(int bundle) => rust_wire.NextStepView(
    kind: kind,
    bundleIndex: bundle,
    proposalId: proposalId,
    choice: choice,
    shareIndex: shareIndex,
    dcSlot: dcSlot,
  );
}
