import '../../core/l10n/l10n.dart' show AppLocalizations;
import '../../providers/voting/voting_state.dart';
import '../../rust/third_party/zcash_voting/wire.dart' as rust_wire;
import 'voting_poll_ordering.dart';
import 'voting_resume_plan.dart';

/// Shared by the submission receipt and the locked ballot on both layouts.
enum VotingResponseStatus {
  delivering,
  replicating,
  delivered,
  confirmed,
  endedUnconfirmed;

  static VotingResponseStatus forRound(
    VotingRoundDetails? round,
    rust_wire.RoundPlanView plan,
  ) {
    final status = plan.shareDelivery.status;
    if (status == rust_wire.ShareDeliveryStatus.confirmed) return confirmed;
    final end = round?.voteEndTime;
    if ((round != null &&
            votingPollListStatus(round.status) !=
                VotingPollListStatus.active) ||
        (end != null && !DateTime.now().isBefore(end))) {
      return endedUnconfirmed;
    }
    // Only the delivered message explicitly lets the voter close Vizor.
    if (status == rust_wire.ShareDeliveryStatus.delivered &&
        hasCompletedVoteForDisplay(plan) &&
        !hasBlockingRoundRecoveryWork(plan) &&
        hasConfirmedImmediateShare(plan)) {
      return delivered;
    }
    if (status == rust_wire.ShareDeliveryStatus.partiallyReplicated) {
      return replicating;
    }
    return delivering;
  }

  String label(AppLocalizations l10n) => switch (this) {
    delivering => l10n.votingBallotDelivering,
    replicating => l10n.votingBallotReplicating,
    delivered => l10n.votingBallotDelivered,
    confirmed => l10n.votingBallotConfirmed,
    endedUnconfirmed => l10n.votingBallotEndedUnconfirmed,
  };
}
