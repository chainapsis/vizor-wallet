import 'package:zcash_wallet/src/features/swap/domain/swap_contract.dart';

/// Made-up price of one ZEC in [asset], for tests that need some rate.
double testSwapRate(SwapAsset asset) => switch (asset.symbol.toLowerCase()) {
  'usdc' => 70.1733333333,
  'usdt' => 70.11,
  'dai' => 70.08,
  'eth' || 'weth' => 0.0254,
  'btc' || 'wbtc' || 'xbtc' || 'cbbtc' => 0.00064,
  'sol' => 0.42,
  'near' || 'wnear' => 50.4,
  'doge' => 435,
  _ => 1,
};

/// [testSwapRate] for [assets] with no USD prices, so fiat values stay `$--`
/// and the provider's own catalog stays the asset list.
class TestSwapRatesSnapshot extends SwapPricingSnapshot {
  TestSwapRatesSnapshot(this.assets) : super(usdPrices: const {});

  final List<SwapAsset> assets;

  @override
  Map<SwapAsset, double> get externalPerZec => {
    for (final asset in assets) asset: testSwapRate(asset),
  };
}
