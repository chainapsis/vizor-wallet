import 'swap_chain_txid.dart';
import 'swap_intent.dart';
import '../domain/swap_contract.dart';

/// How often, and for how long after it completed, a swap is polled again for
/// its excess refund (see [swapAwaitsRefundFollowUp]).
const swapRefundFollowUpInterval = Duration(minutes: 5);
const swapRefundFollowUpWindow = Duration(hours: 1);

/// Whether 1Click may still add an excess refund to a completed swap that sent
/// ZEC: the refunded amount and the transactions that name it. An exact-output
/// quote is funded with its slippage buffer, and 1Click returns the unused
/// part after the swap completes. A reported zero refund ends it. A record no
/// status filled in since Vizor kept 1Click's hash lists may be any swap type,
/// so it counts until one does.
bool swapRefundMayChange(SwapIntent intent) {
  if (intent.status != SwapIntentStatus.complete ||
      intent.direction != SwapDirection.zecToExternal) {
    return false;
  }
  if (intent.originChainTxHashes == null &&
      intent.destinationChainTxHashes == null) {
    return true;
  }
  if (intent.providerSwapType != SwapQuoteMode.exactOutput.oneClickSwapType) {
    return false;
  }
  final refund = intent.providerRefundInfo;
  return refund?.refundedAmountText == null || refund!.hasRecordedRefund;
}

/// Whether a completed swap's refund is polled now: for
/// [swapRefundFollowUpWindow] after it completed, so an unanswered refund
/// never polls forever (see [swapRefundMayChange]).
bool swapAwaitsRefundFollowUp(SwapIntent intent, DateTime now) {
  final completedAt = intent.completedAt;
  return swapRefundMayChange(intent) &&
      completedAt != null &&
      now.toUtc().difference(completedAt.toUtc()) < swapRefundFollowUpWindow;
}

/// Whether a refund check is due, at most every [swapRefundFollowUpInterval]
/// however often a screen asks.
bool swapRefundCheckDue(SwapIntent intent, DateTime now) {
  final checkedAt = intent.lastStatusCheckedAt;
  return checkedAt == null ||
      now.toUtc().difference(checkedAt.toUtc()) >= swapRefundFollowUpInterval;
}

/// Whether opening a swap's record checks its status once, since nothing
/// polls it: an expired swap, which 1Click may still have seen paid, or a
/// completed one whose refund may still change past the follow-up window.
/// [refundReceived] says the wallet already holds that refund.
bool swapRechecksOnOpen(
  SwapIntent intent, {
  required bool refundReceived,
  required DateTime now,
}) {
  if (intent.status == SwapIntentStatus.expired) return true;
  return !refundReceived &&
      swapRefundMayChange(intent) &&
      swapRefundCheckDue(intent, now);
}

/// The excess refund of a completed ZEC→external swap, as its record shows it.
class SwapExcessRefund {
  const SwapExcessRefund({
    required this.amountText,
    required this.returnTxHash,
  });

  /// The refunded amount 1Click reported, such as `14.67033711 ZEC`.
  final String amountText;

  /// The 1Click hash of the wallet transaction that brought the refund in.
  final String returnTxHash;
}

/// The excess refund to show on a completed swap that sent ZEC: only once the
/// wallet holds it, as the transaction [returnTxHash] names (see
/// [swapRefundChainTxHashes]). A refund 1Click reports but the wallet has not
/// received shows nothing, as in Activity.
SwapExcessRefund? swapExcessRefundOf(
  SwapIntent intent, {
  required String? returnTxHash,
}) {
  final refund = intent.providerRefundInfo;
  if (returnTxHash == null ||
      intent.status != SwapIntentStatus.complete ||
      intent.direction != SwapDirection.zecToExternal ||
      refund == null ||
      !refund.hasRecordedRefund) {
    return null;
  }
  return SwapExcessRefund(
    amountText: refund.refundedAmountText!,
    returnTxHash: returnTxHash,
  );
}

/// The 1Click hashes that may name a ZEC→external swap's refund: every origin
/// and destination hash it reported except the wallet's own deposit. The lists
/// give no hash a role; a hash the wallet holds is the refund, since the swap
/// pays the wallet nothing else.
List<String> swapRefundChainTxHashes(SwapIntent intent) {
  if (intent.direction != SwapDirection.zecToExternal) return const [];
  final deposit = swapChainTxidToWalletTxidHex(
    intent.depositTxHash ?? intent.originChainTxHash,
  );
  final seen = <String>{};
  return [
    for (final hash in [
      ...(intent.originChainTxHashes ?? [intent.originChainTxHash]),
      ...(intent.destinationChainTxHashes ?? [intent.destinationChainTxHash]),
    ])
      if (swapChainTxidToWalletTxidHex(hash) case final String txid
          when txid != deposit && seen.add(txid))
        hash!.trim(),
  ];
}
