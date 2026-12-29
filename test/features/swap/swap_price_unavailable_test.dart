import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_amount_input_mapper.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_fiat_amount.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_models.dart';

const _state = SwapState(
  direction: SwapDirection.zecToExternal,
  amountText: '1',
  receiveAmountText: '',
  destinationText: '',
  externalAsset: SwapAsset.usdt,
  reviewVisible: false,
  intents: [],
  pricingLoadFailed: true,
);

String _meta(SwapState state, SwapAmountInputSide side) =>
    swapAmountMetaText(state, side);

void main() {
  test('no asset gets an estimate without a live price', () {
    for (final asset in swapExternalAssets) {
      final state = swapStateWithIndicativeCounterpart(
        _state.copyWith(externalAsset: asset),
      );
      expect(state.quote, isNull, reason: asset.symbol);
      expect(state.receiveAmountText, isEmpty, reason: asset.symbol);
    }
  });

  test('an unknown side reads --, an empty composer still reads zero', () {
    expect(_meta(_state, SwapAmountInputSide.pay), r'$--');
    expect(_meta(_state, SwapAmountInputSide.receive), r'$--');
    expect(
      swapAmountEstimateMissing(_state, SwapAmountInputSide.receive),
      isTrue,
    );

    final empty = _state.copyWith(amountText: '');
    expect(_meta(empty, SwapAmountInputSide.pay), r'$0');
    expect(_meta(empty, SwapAmountInputSide.receive), r'$0');
    expect(
      swapAmountEstimateMissing(empty, SwapAmountInputSide.receive),
      isFalse,
    );
  });

  test('a dollar amount without a price leaves both token amounts unknown', () {
    final state = _state.copyWith(
      amountText: '',
      amountFiatText: '100',
      amountInputMode: SwapAmountInputMode.fiat,
      receiveAmountInputMode: SwapAmountInputMode.fiat,
    );
    expect(_meta(state, SwapAmountInputSide.pay), '--');
    expect(_meta(state, SwapAmountInputSide.receive), '--');
  });

  test('Retry needs a failed load, no price and no other reason', () {
    expect(_state.priceUnavailable, isTrue);
    expect(_state.copyWith(pricingLoading: true).priceUnavailable, isTrue);
    expect(_state.copyWith(pricingLoadFailed: false).priceUnavailable, isFalse);
    expect(
      _state
          .copyWith(indicativeExternalPerZec: {SwapAsset.usdt: 800})
          .priceUnavailable,
      isFalse,
    );
    expect(
      _state
          .copyWith(supportedAssetsError: const SwapLiteralMessage('Tor'))
          .priceUnavailable,
      isFalse,
    );
  });
}
