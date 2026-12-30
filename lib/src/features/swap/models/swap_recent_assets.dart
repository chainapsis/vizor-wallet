import '../domain/swap_asset.dart';
import '../domain/swap_intent_status.dart';
import 'swap_intent.dart';

/// The external assets of past swaps and payments, newest first, as they appear
/// in [assets]. Only swaps that moved funds count, and pairs that can no longer
/// be selected are left out.
List<SwapAsset> recentSwapAssets({
  required Iterable<SwapIntent> intents,
  required List<SwapAsset> assets,
}) {
  final used = <(SwapAsset, DateTime)>[];
  for (final intent in intents) {
    final saved = intent.externalAsset;
    if (saved == null || !_movedFunds(intent)) continue;
    final asset = _listedAsset(saved, assets);
    if (asset == null) continue;
    // Status polling rewrites updatedAt, so it is only a fallback for records
    // without a creation time.
    used.add((
      asset,
      intent.createdAt ??
          intent.updatedAt ??
          DateTime.fromMillisecondsSinceEpoch(0),
    ));
  }
  used.sort((a, b) => b.$2.compareTo(a.$2));
  return {for (final (asset, _) in used) asset}.toList();
}

/// The entry of [assets] that [saved] stands for. An older record can lack the
/// provider's asset id; it then counts only when its token and network name one
/// entry, never as a guess between two contracts.
SwapAsset? _listedAsset(SwapAsset saved, List<SwapAsset> assets) {
  for (final asset in assets) {
    if (asset == saved) return asset;
  }
  if (saved.assetId != null) return null;
  final matches = [
    for (final asset in assets)
      if (asset.symbol == saved.symbol &&
          asset.chainTicker == saved.chainTicker)
        asset,
  ];
  return matches.length == 1 ? matches.single : null;
}

bool _movedFunds(SwapIntent intent) => switch (intent.status) {
  SwapIntentStatus.complete ||
  SwapIntentStatus.depositObserved ||
  SwapIntentStatus.processing => true,
  SwapIntentStatus.awaitingDeposit ||
  SwapIntentStatus.awaitingExternalDeposit ||
  SwapIntentStatus.providerStatusUnknown =>
    intent.hasConfirmedDepositEvidence ||
        intent.hasProviderObservedDepositEvidence,
  SwapIntentStatus.incompleteDeposit ||
  SwapIntentStatus.refunded ||
  SwapIntentStatus.expired ||
  SwapIntentStatus.failed => false,
};
