import 'swap_chain_txid.dart';
import 'swap_intent.dart';
import '../domain/swap_contract.dart';

/// How often, and for how long after it completed, a swap is polled again for
/// its excess refund (see [swapAwaitsRefundFollowUp]).
const swapRefundFollowUpInterval = Duration(minutes: 5);
const swapRefundFollowUpWindow = Duration(hours: 1);

/// Whether a completed swap that sent ZEC is polled again for what its excess
/// refund adds: the refunded amount and the transactions that name it. An
/// exact-output quote is funded with its slippage buffer, and 1Click returns
/// the unused part after the swap completes. A reported zero refund or the
/// window ends it, so an unanswered refund never polls forever.
bool swapAwaitsRefundFollowUp(SwapIntent intent, DateTime now) {
  if (intent.status != SwapIntentStatus.complete ||
      intent.direction != SwapDirection.zecToExternal) {
    return false;
  }
  if (intent.providerSwapType != SwapQuoteMode.exactOutput.oneClickSwapType) {
    return false;
  }
  final refund = intent.providerRefundInfo;
  if (refund?.refundedAmountText != null && !refund!.hasRecordedRefund) {
    return false;
  }
  final completedAt = intent.completedAt;
  return completedAt != null &&
      now.toUtc().difference(completedAt.toUtc()) < swapRefundFollowUpWindow;
}

/// The excess refund a completed ZEC→external swap reported, as its record
/// shows it.
class SwapExcessRefund {
  const SwapExcessRefund({
    required this.amountText,
    required this.returnTxHash,
    required this.returning,
  });

  /// The refunded amount 1Click reported, such as `14.67033711 ZEC`.
  final String amountText;

  /// The 1Click hash of the wallet transaction that brought the refund in, or
  /// null until the wallet holds one of the swap's hashes.
  final String? returnTxHash;

  /// Whether the refund may still be on its way: the wallet does not hold it
  /// yet and the follow-up window is still open. Past the window an unmatched
  /// refund is shown as reported, not as pending.
  final bool returning;
}

/// The excess refund to show on a completed swap that sent ZEC, or null when
/// it reported none. [returnTxHash] is the 1Click hash the wallet was found to
/// hold (see [swapRefundChainTxHashes]).
SwapExcessRefund? swapExcessRefundOf(
  SwapIntent intent, {
  required String? returnTxHash,
  required DateTime now,
}) {
  final refund = intent.providerRefundInfo;
  if (intent.status != SwapIntentStatus.complete ||
      intent.direction != SwapDirection.zecToExternal ||
      refund == null ||
      !refund.hasRecordedRefund) {
    return null;
  }
  final completedAt = intent.completedAt;
  return SwapExcessRefund(
    amountText: refund.refundedAmountText!,
    returnTxHash: returnTxHash,
    returning:
        returnTxHash == null &&
        completedAt != null &&
        now.toUtc().difference(completedAt.toUtc()) < swapRefundFollowUpWindow,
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
