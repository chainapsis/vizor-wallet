/// The delegator types of the proxy delegation client API (contracts-v1
/// section 15.1), zcash_voting's `wire` types as the bridge generates them,
/// with the constants and derived values the screens share.
///
/// Rust `u64` fields are [BigInt] and `u32`/`u16` fields are [int]. An
/// answer with several kinds is a kind enum plus the fields each kind fills.
library;

import 'package:flutter/foundation.dart';

import '../../../rust/third_party/zcash_voting/wire.dart';

export '../../../rust/api/proxy_delegator.dart' show ApiProxyAllocation;
export '../../../rust/third_party/zcash_voting/wire.dart'
    show
        ConfirmedDelegate,
        DelegateBallotKind,
        DelegateBallotView,
        DelegateCheck,
        DelegateEntryStatus,
        FeaturedDelegate,
        ProxyAllocationOutcome,
        ProxyAllocationPreview,
        ProxyAllocationRequest,
        ProxyAvailability,
        ProxyAvailabilityKind,
        ProxyDelegateChoice,
        ProxyDelegateListing,
        ProxyDelegationError,
        ProxyDelegationErrorKind,
        ProxyDelegationStage,
        ProxyDelegationView,
        ProxyPreviewDelegation;

/// The `limit` the wallet reads the registry and a round's delegate ballots
/// with: zcash_voting's `REGISTRY_LIMIT`, so one answer holds the whole
/// list. zcash_voting refuses an answer that continues.
const kProxyListLimit = 2000;

/// Most delegates one allocation may name (plan section 4.4).
const kProxyMaxDelegates = 8;

/// Basis points in a whole allocation.
const kProxyFullBps = 10000;

/// Zatoshi in one ballot, the proxy weight unit (0.125 ZEC).
final kProxyZatoshiPerBallot = BigInt.from(12500000);

/// Converts a ballot count to zatoshi.
BigInt proxyBallotsToZatoshi(BigInt ballots) =>
    ballots * kProxyZatoshiPerBallot;

/// [time] in whole unix seconds, as the bridge takes times.
BigInt proxyUnixSeconds(DateTime time) =>
    BigInt.from(time.millisecondsSinceEpoch ~/ 1000);

/// [error] for a log line, with a delegator error's kind and detail, which
/// the generated class does not print.
String describeProxyDelegationError(Object error) =>
    error is ProxyDelegationError
    ? 'ProxyDelegationError(${error.kind.name}' // l10n-ignore: error description for logs
          '${error.detail == null ? '' : ': ${error.detail}'})'
    : '$error';

/// The proof right before the commit gave a delegate another verdict than
/// ok, so nothing was committed and the review shows the new check.
class ProxyReviewChangedException implements Exception {
  /// Creates the exception.
  const ProxyReviewChangedException();

  @override
  String toString() => 'ProxyReviewChangedException';
}

/// What stopped a proxy ballot submit, which then recorded nothing (see
/// `VotingSubmissionJobsNotifier.submitProxyBallot`).
sealed class ProxySubmitRefusal {
  const ProxySubmitRefusal();
}

/// The round's fresh availability blocks a new delegation.
final class ProxySubmitBlocked extends ProxySubmitRefusal {
  /// Creates the refusal.
  const ProxySubmitBlocked(this.availability);

  /// The blocking availability.
  final ProxyAvailability availability;
}

/// The commit failed with [error], or the review had no preview to commit
/// when [error] is null.
final class ProxySubmitFailed extends ProxySubmitRefusal {
  /// Creates the refusal.
  const ProxySubmitFailed([this.error]);

  /// Why the commit failed.
  final Object? error;
}

/// Round facts the delegator screens need.
@immutable
class ProxyRoundContext {
  /// Creates the context.
  const ProxyRoundContext({
    required this.voteEndTime,
    required this.eligibleBallots,
  });

  /// The round's `vote_end_time` as the vote server reports it.
  final DateTime voteEndTime;

  /// Voting power the wallet can still allocate, in ballots.
  final BigInt eligibleBallots;
}

/// What the screens derive from a listing.
extension ProxyDelegateListingChoice on ProxyDelegateListing {
  /// Whether a delegation to this delegate would be refused at confirm.
  bool get blocked => status != DelegateEntryStatus.active;

  /// The choice this entry contributes to an allocation request: the
  /// pre-proving check requires the proven entry at its index to hold
  /// exactly this handle and address (contracts-v1 section 11.11).
  ProxyDelegateChoice choice(int percentBps) => ProxyDelegateChoice(
    delegateIndex: index,
    percentBps: percentBps,
    handle: handle,
    address: address,
  );
}
