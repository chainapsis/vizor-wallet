import '../../../core/l10n/l10n.dart';
import 'swap_models.dart';

/// The wallet txids that may be a swap's ZEC payout: every destination-chain
/// hash 1Click reported, since a refund can share that list in any order. A
/// record saved before the list was kept has only the first hash.
List<String> swapPayoutWalletTxids({
  required List<String>? destinationChainTxHashes,
  required String? destinationChainTxHash,
}) => swapChainTxidsToWalletTxidHexes(
  destinationChainTxHashes ?? [destinationChainTxHash],
);

/// The wallet txids that may be a payout NEAR reports sent to a one-time
/// address, which only receiver recovery can find, or null for any other swap.
/// Finding any of them settles it; its age says nothing about receipt.
List<String>? swapPayoutAwaitingDiscovery({
  required bool privateAddress,
  required SwapDirection? direction,
  required SwapIntentStatus status,
  required List<String> walletTxids,
}) {
  if (!privateAddress ||
      direction != SwapDirection.externalToZec ||
      status != SwapIntentStatus.complete ||
      walletTxids.isEmpty) {
    return null;
  }
  return walletTxids;
}

/// The update notice for a swap whose one-time payout or refund the wallet
/// still has to find, or null for an ordinary or settled swap. An open swap
/// into ZEC, or one [findingPayout], waits on its payout. An open swap out of
/// ZEC may still be refunded.
String? swapUpdateRequiredText(
  AppLocalizations l10n,
  SwapIntent intent, {
  required bool findingPayout,
}) {
  if (!intent.privateAddress) return null;
  return switch (intent.direction) {
    SwapDirection.externalToZec
        when findingPayout || !intent.status.isTerminal =>
      l10n.swapPayoutUpdateRequired,
    SwapDirection.zecToExternal when !intent.status.isTerminal =>
      l10n.swapRefundUpdateRequired,
    _ => null,
  };
}
