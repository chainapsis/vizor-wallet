import 'package:zcash_wallet/src/features/swap/domain/swap_contract.dart';
import 'test_swap_rates.dart';

class StaticNearIntentsSwapProvider
    implements SwapProvider, SwapPricingProvider {
  const StaticNearIntentsSwapProvider();

  @override
  String get providerLabel => 'NEAR Intents';

  @override
  Future<List<SwapAsset>> listSupportedExternalAssets() async {
    return swapExternalAssets;
  }

  @override
  Future<SwapPricingSnapshot> loadPricingSnapshot({
    bool forceRefresh = false,
  }) async => TestSwapRatesSnapshot(swapExternalAssets);

  @override
  Future<SwapQuote> quote(SwapQuoteRequest request) async {
    return SwapQuote.estimate(
      direction: request.direction,
      externalAsset: request.externalAsset,
      externalPerZec: testSwapRate(request.externalAsset),
      mode: request.mode,
      amount: request.amount,
      providerLabel: providerLabel,
    );
  }

  @override
  Future<SwapIntentSnapshot> startSwap(SwapQuote quote) async {
    return SwapIntentSnapshot.fromQuote(quote);
  }

  @override
  Future<SwapIntentSnapshot> getStatus(
    String intentId, {
    String? depositMemo,
  }) async {
    final quote = SwapQuote.estimate(
      direction: SwapDirection.zecToExternal,
      externalAsset: SwapAsset.usdc,
      externalPerZec: testSwapRate(SwapAsset.usdc),
      sellAmount: 2.4,
      providerLabel: providerLabel,
    );
    return SwapIntentSnapshot.fromQuote(quote, id: intentId);
  }

  @override
  Future<SwapIntentSnapshot> submitDepositTransaction({
    required String depositAddress,
    required String txHash,
    String? depositMemo,
    String? nearSenderAccount,
  }) async {
    final quote = SwapQuote.estimate(
      direction: SwapDirection.zecToExternal,
      externalAsset: SwapAsset.usdc,
      externalPerZec: testSwapRate(SwapAsset.usdc),
      sellAmount: 2.4,
      providerLabel: providerLabel,
    );
    final base = SwapIntentSnapshot.fromQuote(quote, id: depositAddress);
    return SwapIntentSnapshot(
      id: base.id,
      providerLabel: base.providerLabel,
      pairText: base.pairText,
      sellAmountText: base.sellAmountText,
      receiveEstimateText: base.receiveEstimateText,
      status: SwapIntentStatus.depositObserved,
      nextAction: 'Deposit detected',
      depositInstruction: base.depositInstruction,
    );
  }
}
