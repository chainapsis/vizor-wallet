import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:zcash_wallet/src/features/voting/voting_progress_presentation.dart';
import 'package:zcash_wallet/src/providers/voting/voting_state.dart';
import 'package:zcash_wallet/src/features/voting/voting_resume_plan.dart';
import 'package:zcash_wallet/src/rust/third_party/zcash_voting/wire.dart'
    as rust_wire;

import 'round_plan_test_utils.dart';
import '../../support/test_l10n.dart';

/// A session mid-ballot.
///
/// [voteStepBundles] scripts the bundles the plan still owes a cast for, which
/// is how the plan names a bundle the run has not reached yet. It is separate
/// from [bundleCount] on purpose: an eligible bundle that never votes — a
/// terminal delegation — is in the round's bundle count and in no vote step.
VotingSessionState _ballotState({
  required Map<VotingVoteKey, VotingSessionProgress> voteProgress,
  int completed = 0,
  int total = 0,
  int? bundleCount,
  List<int> voteStepBundles = const [],
}) {
  return VotingSessionState(
    roundId: 'round',
    phase: VotingSessionPhase.castingVotes,
    voteProgress: voteProgress,
    voteSubmissionCompletedCount: completed,
    voteSubmissionTotalCount: total,
    roundPlan: bundleCount == null
        ? null
        : apiRoundPlan(
            roundId: 'round',
            pendingRecovery: true,
            nextSteps: [
              for (final bundleIndex in voteStepBundles)
                rust_wire.NextStepView(
                  kind: rust_wire.NextStepKind.castVote,
                  bundleIndex: bundleIndex,
                  proposalId: 7,
                  choice: 1,
                  shareIndex: 0,
                ),
            ],
            openProposals: Uint32List(0),
            allDecided: false,
            needsDraftSetup: false,
            bundleCount: bundleCount,
          ),
  );
}

Map<VotingVoteKey, VotingSessionProgress> _proving({
  required int total,
  required int proven,
  double inFlight = 0,
}) {
  return {
    for (var proposalId = 1; proposalId <= total; proposalId++)
      VotingVoteKey(
        bundleIndex: 0,
        proposalId: proposalId,
      ): proposalId <= proven
          ? const VotingSessionProgress(
              phase: VotingProgressPhase.buildingSharePayloads,
              bundleIndex: 0,
              proofProgress: 1,
            )
          : VotingSessionProgress(
              phase: VotingProgressPhase.proofProgress,
              bundleIndex: 0,
              proposalId: proposalId,
              proofProgress: proposalId == proven + 1 ? inFlight : 0,
            ),
  };
}

void main() {
  group('votingBallotProgress', () {
    test('earlier receipts leave resumed delegation and casting visible', () {
      VotingBallotProgress resume(
        rust_wire.NextStepKind kind, [
        double? proof,
      ]) {
        return votingBallotProgress(
          VotingSessionState(
            roundId: 'round',
            phase: proof == null
                ? VotingSessionPhase.delegating
                : VotingSessionPhase.castingVotes,
            roundPlan: apiRoundPlan(
              roundId: 'round',
              pendingRecovery: true,
              bundleCount: 2,
              nextSteps: [
                rust_wire.NextStepView(
                  kind: kind,
                  bundleIndex: 1,
                  proposalId: 1,
                  choice: 1,
                  shareIndex: 0,
                ),
              ],
              openProposals: Uint32List(0),
              allDecided: true,
              shareDelivery: rust_wire.ShareDeliverySummary(
                status: rust_wire.ShareDeliveryStatus.partiallyReplicated,
                totalShares: BigInt.from(16),
                acceptedShares: BigInt.from(8),
                fullyReplicatedShares: BigInt.from(4),
                confirmedShares: BigInt.zero,
              ),
            ),
            voteSubmissionTotalCount: 1,
            voteProgress: {
              if (proof != null && proof < 1) ...{
                const VotingVoteKey(
                  bundleIndex: 0,
                  proposalId: 1,
                ): const VotingSessionProgress(
                  phase: VotingProgressPhase.confirmed,
                  bundleIndex: 0,
                  proposalId: 1,
                ),
                const VotingVoteKey(
                  bundleIndex: 1,
                  proposalId: 1,
                ): VotingSessionProgress(
                  phase: VotingProgressPhase.proofProgress,
                  bundleIndex: 1,
                  proposalId: 1,
                  proofProgress: proof,
                ),
              },
            },
          ),
        );
      }

      expect(
        resume(rust_wire.NextStepKind.delegate).stage,
        VotingBallotStage.preparing,
      );
      final early = resume(rust_wire.NextStepKind.castVote, 0.2);
      final late = resume(rust_wire.NextStepKind.advanceVoteBatch, 0.8);
      expect(early.stage, VotingBallotStage.proving);
      expect(late.stage, VotingBallotStage.proving);
      expect(late.fraction, greaterThan(early.fraction!));
      expect(late.fraction, lessThan(0.5));
      final delivery = resume(rust_wire.NextStepKind.submitShares, 1);
      expect(delivery.stage, VotingBallotStage.delivering);
      expect(delivery.fraction, 0.625);
    });

    test('live and resumed ballots use the same saved delivery fraction', () {
      VotingBallotProgress ballot(int delivered, {bool resumed = false}) {
        final plan = apiRoundPlan(
          roundId: 'round',
          pendingRecovery: true,
          nextSteps: const [],
          openProposals: Uint32List(0),
          allDecided: true,
          shareDelivery: rust_wire.ShareDeliverySummary(
            status: delivered == 16
                ? rust_wire.ShareDeliveryStatus.delivered
                : rust_wire.ShareDeliveryStatus.partiallyReplicated,
            totalShares: BigInt.from(16),
            acceptedShares: BigInt.from(16),
            fullyReplicatedShares: BigInt.from(delivered),
            confirmedShares: BigInt.zero,
          ),
        );
        return votingBallotProgress(
          VotingSessionState(
            roundId: 'round',
            phase: VotingSessionPhase.submittingShares,
            roundPlan: plan,
            voteSubmissionCompletedCount: resumed ? 0 : 1,
            voteSubmissionTotalCount: resumed ? 0 : 1,
          ),
        );
      }

      expect(ballot(0).fraction, 0.5);
      final resumed = ballot(8, resumed: true);
      expect(resumed.stage, VotingBallotStage.delivering);
      expect(resumed.detail(testL10n), 'Delivering your responses');
      expect(resumed.fraction, 0.75);
      expect(ballot(8).fraction, resumed.fraction);
      expect(ballot(15).stage, VotingBallotStage.delivering);
      expect(ballot(15).fraction, lessThan(1));
      expect(ballot(16).stage, VotingBallotStage.complete);
      expect(ballot(16).fraction, 1);
    });

    test('advances with each proof inside one atomic batch', () {
      // The batch is a single planner step covering every question, so the
      // round tally reports nothing finished for its whole duration. The
      // counter has to come from the per-proposal proof events instead, or it
      // reads "1 of 37" from the first proof to the last.
      final early = votingBallotProgress(
        _ballotState(voteProgress: _proving(total: 37, proven: 0), total: 37),
      );
      expect(early.stage, VotingBallotStage.proving);
      expect(early.provenProposals, 0);
      expect(early.totalProposals, 37);

      final midway = votingBallotProgress(
        _ballotState(voteProgress: _proving(total: 37, proven: 12), total: 37),
      );
      expect(midway.stage, VotingBallotStage.proving);
      expect(midway.provenProposals, 12);
      expect(midway.detail(testL10n), 'Casting votes');
      expect(midway.fraction, greaterThan(early.fraction!));
    });

    test('a question is finished only when every bundle carrying it is', () {
      // One question, two bundles: the first bundle finishing is not the
      // question finishing. Counting it that way marked a one-question round
      // complete — the count is allowed to override the SDK tally — and the UI
      // advanced to finalizing while the sibling was still delivering.
      final halfDone = votingBallotProgress(
        _ballotState(
          voteProgress: {
            const VotingVoteKey(
              bundleIndex: 0,
              proposalId: 7,
            ): VotingSessionProgress(
              phase: VotingProgressPhase.completed,
              bundleIndex: 0,
              proposalId: 7,
              proofProgress: 1,
            ),
            const VotingVoteKey(
              bundleIndex: 1,
              proposalId: 7,
            ): VotingSessionProgress(
              phase: VotingProgressPhase.submitting,
              bundleIndex: 1,
              proposalId: 7,
            ),
          },
          total: 1,
        ),
      );
      expect(halfDone.completedProposals, 0);
      expect(halfDone.stage, isNot(VotingBallotStage.complete));

      final bothDone = votingBallotProgress(
        _ballotState(
          voteProgress: {
            const VotingVoteKey(
              bundleIndex: 0,
              proposalId: 7,
            ): VotingSessionProgress(
              phase: VotingProgressPhase.completed,
              bundleIndex: 0,
              proposalId: 7,
              proofProgress: 1,
            ),
            const VotingVoteKey(
              bundleIndex: 1,
              proposalId: 7,
            ): VotingSessionProgress(
              phase: VotingProgressPhase.completed,
              bundleIndex: 1,
              proposalId: 7,
              proofProgress: 1,
            ),
          },
          total: 1,
        ),
      );
      expect(bothDone.completedProposals, 1);
      expect(bothDone.stage, VotingBallotStage.complete);
    });

    test('a sibling bundle the run has not reached yet is unfinished', () {
      // Entries appear only as the driver reports on them, so a bundle selected
      // second is absent rather than pending. Judging the question on the
      // entries present would call it finished on the first bundle again — and
      // the ratcheted UI would advance to finalizing for good.
      final firstBundleOnly = votingBallotProgress(
        _ballotState(
          bundleCount: 2,
          voteStepBundles: const [0, 1],
          voteProgress: {
            const VotingVoteKey(
              bundleIndex: 0,
              proposalId: 7,
            ): const VotingSessionProgress(
              phase: VotingProgressPhase.completed,
              bundleIndex: 0,
              proposalId: 7,
              proofProgress: 1,
            ),
          },
          total: 1,
        ),
      );
      expect(firstBundleOnly.completedProposals, 0);
      expect(firstBundleOnly.stage, isNot(VotingBallotStage.complete));

      final bothBundles = votingBallotProgress(
        _ballotState(
          bundleCount: 2,
          voteStepBundles: const [0, 1],
          voteProgress: {
            const VotingVoteKey(
              bundleIndex: 0,
              proposalId: 7,
            ): const VotingSessionProgress(
              phase: VotingProgressPhase.completed,
              bundleIndex: 0,
              proposalId: 7,
              proofProgress: 1,
            ),
            const VotingVoteKey(
              bundleIndex: 1,
              proposalId: 7,
            ): const VotingSessionProgress(
              phase: VotingProgressPhase.completed,
              bundleIndex: 1,
              proposalId: 7,
              proofProgress: 1,
            ),
          },
          total: 1,
        ),
      );
      expect(bothBundles.completedProposals, 1);
      expect(bothBundles.stage, VotingBallotStage.complete);
    });

    test('an eligible bundle that never votes is not one to wait for', () {
      // Two eligible bundles, but the plan casts in one: the other's
      // delegation ended without confirming, so the planner plans no vote step
      // for it and no question can ever be delivered there. Dividing by the
      // round's bundle count instead of the bundles that carry the ballot made
      // every question permanently unfinished, so the delivered count sat at
      // zero for the whole delivery and only the SDK tally — which moves once,
      // at the end — ever advanced it.
      final delivered = votingBallotProgress(
        _ballotState(
          bundleCount: 2,
          voteStepBundles: const [0],
          voteProgress: {
            const VotingVoteKey(
              bundleIndex: 0,
              proposalId: 7,
            ): const VotingSessionProgress(
              phase: VotingProgressPhase.completed,
              bundleIndex: 0,
              proposalId: 7,
              proofProgress: 1,
            ),
          },
          total: 1,
        ),
      );
      expect(delivered.completedProposals, 1);
      expect(delivered.stage, VotingBallotStage.complete);
    });

    test('counts a delivered question for the ring, not for the line', () {
      // Two questions in one bundle, one share batch landed. The count feeds
      // the ring and the round's own completion rule; the line stays the same
      // sentence throughout, because a count of a stage this short spent its
      // life mid-jump.
      final state = _ballotState(
        bundleCount: 1,
        voteStepBundles: const [0],
        voteProgress: {
          const VotingVoteKey(
            bundleIndex: 0,
            proposalId: 7,
          ): const VotingSessionProgress(
            phase: VotingProgressPhase.completed,
            bundleIndex: 0,
            proposalId: 7,
            proofProgress: 1,
          ),
          const VotingVoteKey(
            bundleIndex: 0,
            proposalId: 8,
          ): const VotingSessionProgress(
            phase: VotingProgressPhase.confirmed,
            bundleIndex: 0,
            proposalId: 8,
            proofProgress: 1,
          ),
        },
        total: 2,
      );
      expect(votingBallotCarryingBundleCount(state), 1);
      final delivering = votingBallotProgress(state);
      expect(delivering.stage, VotingBallotStage.delivering);
      expect(delivering.completedProposals, 1);
      expect(delivering.detail(testL10n), 'Delivering your responses');
    });

    test('uses concise casting copy while proving', () {
      final early = votingBallotProgress(
        _ballotState(
          voteProgress: _proving(total: 37, proven: 0, inFlight: 0.4),
          total: 37,
        ),
      );
      expect(early.detail(testL10n), 'Casting votes');
      expect(early.fraction, greaterThan(0));

      final single = votingBallotProgress(
        _ballotState(voteProgress: _proving(total: 1, proven: 0), total: 1),
      );
      expect(single.detail(testL10n), 'Casting votes');

      final submittingOne = votingBallotProgress(
        _ballotState(voteProgress: _proving(total: 1, proven: 1), total: 1),
      );
      expect(submittingOne.detail(testL10n), isEmpty);
    });

    test('a proof in flight moves the ring between whole questions', () {
      final started = votingBallotProgress(
        _ballotState(voteProgress: _proving(total: 4, proven: 1), total: 4),
      );
      final halfway = votingBallotProgress(
        _ballotState(
          voteProgress: _proving(total: 4, proven: 1, inFlight: 0.5),
          total: 4,
        ),
      );
      expect(halfway.provenProposals, started.provenProposals);
      expect(halfway.fraction, greaterThan(started.fraction!));
    });

    test('reports nothing to count before the first vote event', () {
      final progress = votingBallotProgress(
        _ballotState(voteProgress: const {}, total: 37),
      );
      expect(progress.stage, VotingBallotStage.preparing);
      expect(progress.fraction, isNull);
      expect(progress.detail(testL10n), 'Preparing your ballot');
    });

    test('names the chain and then the helpers once proving is done', () {
      final submitting = votingBallotProgress(
        _ballotState(voteProgress: _proving(total: 3, proven: 3), total: 3),
      );
      expect(submitting.stage, VotingBallotStage.submitting);
      expect(submitting.detail(testL10n), isEmpty);

      // The SDK makes each vote's helper plan durable before it broadcasts, so
      // this — the first per-vote event after proving — is the wallet waiting
      // out a whole chain episode. Reporting it as delivery left the delivered
      // count truthfully at zero for the entire wait and then jumping to done.
      final confirming = votingBallotProgress(
        _ballotState(
          voteProgress: {
            for (var proposalId = 1; proposalId <= 3; proposalId++)
              VotingVoteKey(
                bundleIndex: 0,
                proposalId: proposalId,
              ): VotingSessionProgress(
                phase: VotingProgressPhase.submitting,
                bundleIndex: 0,
                proposalId: proposalId,
                proofProgress: 1,
              ),
          },
          total: 3,
        ),
      );
      expect(confirming.stage, VotingBallotStage.confirming);
      expect(confirming.detail(testL10n), 'Waiting for chain confirmation');

      // On the wire and still unconfirmed is the same wait.
      final onWire = votingBallotProgress(
        _ballotState(
          voteProgress: {
            for (var proposalId = 1; proposalId <= 3; proposalId++)
              VotingVoteKey(
                bundleIndex: 0,
                proposalId: proposalId,
              ): VotingSessionProgress(
                phase: VotingProgressPhase.submitted,
                bundleIndex: 0,
                proposalId: proposalId,
                proofProgress: 1,
              ),
          },
          total: 3,
        ),
      );
      expect(onWire.stage, VotingBallotStage.confirming);

      final delivering = votingBallotProgress(
        _ballotState(
          voteProgress: {
            for (var proposalId = 1; proposalId <= 3; proposalId++)
              VotingVoteKey(
                bundleIndex: 0,
                proposalId: proposalId,
              ): VotingSessionProgress(
                phase: proposalId == 1
                    ? VotingProgressPhase.completed
                    : VotingProgressPhase.confirmed,
                bundleIndex: 0,
                proposalId: proposalId,
                proofProgress: 1,
              ),
          },
          total: 3,
        ),
      );
      expect(delivering.stage, VotingBallotStage.delivering);
      expect(delivering.detail(testL10n), 'Delivering your responses');
    });

    test('keeps a resumed run at the tally it inherited', () {
      // A resume never sees events for questions an earlier run finished, so
      // the tally stays the authority for how many are already done.
      final progress = votingBallotProgress(
        _ballotState(voteProgress: const {}, completed: 30, total: 37),
      );
      expect(progress.completedProposals, 30);
      expect(progress.fraction, closeTo(30 / 37, 1e-9));
    });

    test('a proposal is proven once the furthest bundle has proved it', () {
      // A proposal can be voted in several bundles, and the driver interleaves
      // them, so a bundle that starts late reports `proofStarting` for a
      // proposal another bundle already proved. Requiring every bundle to
      // agree let that late starter pull the proposal back out of the proven
      // set — the counter fell and the stage flipped from delivering back to
      // proving. The furthest bundle to report is what the counter reads.
      final progress = votingBallotProgress(
        _ballotState(
          voteProgress: {
            const VotingVoteKey(
              bundleIndex: 0,
              proposalId: 1,
            ): const VotingSessionProgress(
              phase: VotingProgressPhase.signing,
              bundleIndex: 0,
              proposalId: 1,
              proofProgress: 1,
            ),
            const VotingVoteKey(
              bundleIndex: 1,
              proposalId: 1,
            ): const VotingSessionProgress(
              phase: VotingProgressPhase.proofProgress,
              bundleIndex: 1,
              proposalId: 1,
              proofProgress: 0.4,
            ),
          },
          total: 1,
        ),
      );
      expect(progress.provenProposals, 1);
      expect(progress.stage, VotingBallotStage.submitting);
    });
  });

  group('votingAuthorityProgress', () {
    test('tracks the delegation proof, which is all this step does now', () {
      VotingSessionState state(double proofProgress) => VotingSessionState(
        roundId: 'round',
        phase: VotingSessionPhase.delegating,
        delegationProgress: {
          0: VotingSessionProgress(
            phase: VotingProgressPhase.proofProgress,
            bundleIndex: 0,
            proofProgress: proofProgress,
          ),
        },
      );

      expect(votingAuthorityProgress(state(0.2)).fraction, closeTo(0.18, 1e-9));
      expect(votingAuthorityProgress(state(0.9)).fraction, closeTo(0.81, 1e-9));
      // Nothing proved yet is nothing to count. The ring is the report.
      expect(votingAuthorityProgress(state(0.9)).detail(testL10n), isNull);
      final proved = votingAuthorityProgress(state(1));
      expect(proved.provedBundles, 1);
      expect(
        proved.detail(testL10n),
        'Finalizing delegation — 1 of 1 bundles proved',
      );
    });
  });

  group('VotingProgressRatchet', () {
    VotingBallotProgress ballot({
      VotingBallotStage stage = VotingBallotStage.proving,
      int proven = 0,
      int completed = 0,
      int total = 0,
      double? fraction,
    }) {
      return VotingBallotProgress(
        stage: stage,
        provenProposals: proven,
        completedProposals: completed,
        totalProposals: total,
        fraction: fraction,
      );
    }

    VotingAuthorityProgress authority({
      int proved = 0,
      int total = 0,
      double? fraction,
    }) {
      return VotingAuthorityProgress(
        provedBundles: proved,
        totalBundles: total,
        fraction: fraction,
      );
    }

    VotingProgressView advance(
      VotingProgressRatchet ratchet, {
      VotingSubmissionProgressStep step =
          VotingSubmissionProgressStep.castingVotes,
      VotingAuthorityProgress? authorityProgress,
      VotingBallotProgress? ballotProgress,
    }) {
      return ratchet.advance(
        step: step,
        authority: authorityProgress ?? authority(),
        ballot: ballotProgress ?? ballot(),
      );
    }

    test('holds the ballot denominator through a run-scoped tally', () {
      // The SDK tally measures one run against what that run started owing. A
      // round is driven by two runs, so the second owes less — "of 37" came
      // back as "of 12", and briefly as nothing at all.
      final ratchet = VotingProgressRatchet();
      advance(
        ratchet,
        ballotProgress: ballot(proven: 20, total: 37, fraction: 0.5),
      );
      final collapsed = advance(
        ratchet,
        ballotProgress: ballot(total: 0, fraction: null),
      );
      expect(collapsed.ballot.totalProposals, 37);
      expect(collapsed.ballot.provenProposals, 20);
      final shrunk = advance(
        ratchet,
        ballotProgress: ballot(proven: 5, total: 12, fraction: 0.4),
      );
      expect(shrunk.ballot.totalProposals, 37);
      expect(shrunk.ballot.provenProposals, 20);
      expect(shrunk.ballot.detail(testL10n), 'Casting votes');
    });

    test('never sends the step list backwards', () {
      // A sibling bundle owing a signature, a plan refresh naming `delegate`,
      // a wallet-sync pause: all of them reported a pre-vote phase while a
      // vote was in flight.
      final ratchet = VotingProgressRatchet();
      advance(ratchet, step: VotingSubmissionProgressStep.castingVotes);
      final back = advance(
        ratchet,
        step: VotingSubmissionProgressStep.provingAuthority,
      );
      expect(back.step, VotingSubmissionProgressStep.castingVotes);
      final forward = advance(
        ratchet,
        step: VotingSubmissionProgressStep.finalizing,
      );
      expect(forward.step, VotingSubmissionProgressStep.finalizing);
    });

    test('never sends the ballot stage backwards', () {
      final ratchet = VotingProgressRatchet();
      advance(
        ratchet,
        ballotProgress: ballot(
          stage: VotingBallotStage.delivering,
          proven: 3,
          completed: 1,
          total: 3,
          fraction: 0.8,
        ),
      );
      final back = advance(
        ratchet,
        ballotProgress: ballot(
          stage: VotingBallotStage.proving,
          proven: 1,
          completed: 0,
          total: 3,
          fraction: 0.3,
        ),
      );
      expect(back.ballot.stage, VotingBallotStage.delivering);
      expect(back.ballot.detail(testL10n), 'Delivering your responses');
      expect(back.ballot.fraction, 0.8);
    });

    test('holds the ring, and keeps the ends indeterminate', () {
      final ratchet = VotingProgressRatchet();
      // Nothing measured yet: indeterminate is the honest answer.
      expect(
        advance(
          ratchet,
          ballotProgress: ballot(stage: VotingBallotStage.preparing),
        ).ballot.fraction,
        isNull,
      );
      advance(
        ratchet,
        ballotProgress: ballot(proven: 2, total: 4, fraction: 0.6),
      );
      // Mid-run, an indeterminate value is a regression, not a fresh start.
      expect(
        advance(
          ratchet,
          ballotProgress: ballot(proven: 2, total: 4, fraction: null),
        ).ballot.fraction,
        0.6,
      );
      expect(
        advance(
          ratchet,
          ballotProgress: ballot(proven: 1, total: 4, fraction: 0.3),
        ).ballot.fraction,
        0.6,
      );
    });

    test('lets the delegation ring go indeterminate once it is finalizing', () {
      // `votingAuthorityProgress` reports null to keep the ring animating
      // while the round driver finishes work it cannot measure. That is the
      // end of the step, not a regression.
      final ratchet = VotingProgressRatchet();
      advance(
        ratchet,
        authorityProgress: authority(proved: 1, total: 2, fraction: 0.9),
      );
      final finalizing = advance(
        ratchet,
        authorityProgress: authority(proved: 2, total: 2, fraction: null),
      );
      expect(finalizing.authority.fraction, isNull);
      expect(
        finalizing.authority.detail(testL10n),
        'Finalizing delegation — 2 of 2 bundles proved',
      );
    });

    test('the ring resumes from its mark after an indeterminate frame', () {
      // `votingAuthorityProgress` reports null once every known bundle has
      // settled. If a later plan adds a bundle, the step is measurable again —
      // and it has to resume where the ring was, not from a spinner.
      final ratchet = VotingProgressRatchet();
      advance(
        ratchet,
        authorityProgress: authority(proved: 2, total: 2, fraction: 0.9),
      );
      expect(
        advance(
          ratchet,
          authorityProgress: authority(proved: 2, total: 2, fraction: null),
        ).authority.fraction,
        isNull,
      );
      final resumed = advance(
        ratchet,
        authorityProgress: authority(proved: 2, total: 3, fraction: 0.6),
      );
      expect(resumed.authority.fraction, 0.9);
      expect(resumed.authority.detail(testL10n), '2 of 3 bundles proved');
    });

    test('clamps a latched count to the denominator it is shown against', () {
      final ratchet = VotingProgressRatchet();
      advance(
        ratchet,
        ballotProgress: ballot(proven: 9, completed: 9, total: 9),
      );
      final view = advance(
        ratchet,
        ballotProgress: ballot(proven: 2, completed: 1, total: 9),
      );
      expect(view.ballot.completedProposals, lessThanOrEqualTo(9));
      expect(view.ballot.provenProposals, 9);
    });

    test('held repeats the last mark, and reset forgets it', () {
      // The session provider refreshes through its loading state, so the
      // status screen gets frames with no projection to fold. It repeats this
      // rather than falling back to the first step.
      final ratchet = VotingProgressRatchet();
      expect(ratchet.held, isNull);
      final view = advance(
        ratchet,
        step: VotingSubmissionProgressStep.castingVotes,
        ballotProgress: ballot(
          proven: 3,
          completed: 1,
          total: 3,
          fraction: 0.7,
        ),
      );
      expect(ratchet.held?.step, view.step);
      expect(
        ratchet.held?.ballot.detail(testL10n),
        view.ballot.detail(testL10n),
      );
      ratchet.reset();
      expect(ratchet.held, isNull);
    });

    test('reset starts the next attempt from nothing', () {
      final ratchet = VotingProgressRatchet();
      advance(
        ratchet,
        step: VotingSubmissionProgressStep.finalizing,
        ballotProgress: ballot(proven: 4, completed: 4, total: 4, fraction: 1),
      );
      ratchet.reset();
      final fresh = advance(
        ratchet,
        step: VotingSubmissionProgressStep.provingAuthority,
        ballotProgress: ballot(total: 0),
      );
      expect(fresh.step, VotingSubmissionProgressStep.provingAuthority);
      expect(fresh.ballot.totalProposals, 0);
      expect(fresh.ballot.completedProposals, 0);
    });
  });
}
