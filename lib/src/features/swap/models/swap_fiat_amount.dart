import 'swap_models.dart';
import 'swap_fiat_value_formatting.dart';
import 'swap_token_amount_formatting.dart';

double? swapUsdUnitPriceForAsset(SwapState state, {required SwapAsset asset}) {
  return swapUsdUnitPriceFromPrices(state.indicativeUsdPrices, asset);
}

double? swapUsdValueForAsset(
  SwapState state, {
  required SwapAsset asset,
  required double amount,
}) {
  if (!amount.isFinite || amount <= 0) return null;
  final usdUnitPrice = swapUsdUnitPriceForAsset(state, asset: asset);
  return usdUnitPrice == null ? null : amount * usdUnitPrice;
}

double? swapUsdUnitPriceFromPrices(
  Map<SwapAsset, double> usdPrices,
  SwapAsset asset,
) {
  final direct = _usableUnitPrice(usdPrices[asset]);
  if (direct != null) return direct;
  for (final entry in usdPrices.entries) {
    if (entry.key.hasSamePricingMarketAs(asset)) {
      final price = _usableUnitPrice(entry.value);
      if (price != null) return price;
    }
  }
  return null;
}

String swapFiatDisplayText(
  SwapState state, {
  required SwapAsset asset,
  required String tokenAmountText,
}) {
  final amount = double.tryParse(tokenAmountText.trim());
  if (amount == null || amount <= 0) return r'$0';
  final usdValue = swapUsdValueForAsset(state, asset: asset, amount: amount);
  if (usdValue == null) return r'$--';
  return '\$${groupSwapAmountText(swapFormatFiatValue(usdValue))}';
}

String swapFiatInputTextFromTokenText(
  SwapState state, {
  required SwapAsset asset,
  required String tokenAmountText,
}) {
  final amount = double.tryParse(tokenAmountText.trim());
  if (amount == null || amount <= 0) return '';
  final usdValue = swapUsdValueForAsset(state, asset: asset, amount: amount);
  if (usdValue == null) return '';
  return swapFormatFiatValue(usdValue);
}

String? swapTokenAmountTextFromFiatText(
  SwapState state, {
  required SwapAsset asset,
  required String fiatAmountText,
}) {
  final fiatAmount = double.tryParse(fiatAmountText.trim());
  if (fiatAmount == null || fiatAmount <= 0) return '';
  final usdUnitPrice = swapUsdUnitPriceForAsset(state, asset: asset);
  if (usdUnitPrice == null || usdUnitPrice <= 0) return null;
  return asset.formatAmountDownForInput(fiatAmount / usdUnitPrice);
}

/// Token-equivalent meta line shown while the card is in fiat input mode.
/// The design shows the bare amount with no symbol suffix.
String swapTokenAmountDisplayText({required String tokenAmountText}) {
  final amount = tokenAmountText.trim();
  if (amount.isEmpty) return '0';
  return groupSwapAmountText(amount);
}

/// Whether [side] should be worked out from the amount typed on the other side
/// but no live price has loaded to do it.
bool swapAmountEstimateMissing(SwapState state, SwapAmountInputSide side) {
  if (state.reviewQuote != null || state.indicativeRate != null) return false;
  final typedSide = state.quoteMode.usesInputAmount
      ? SwapAmountInputSide.pay
      : SwapAmountInputSide.receive;
  if (side == typedSide) return false;
  return _isPositiveAmount(state.quoteAmountText) ||
      _isPositiveAmount(
        typedSide == SwapAmountInputSide.pay
            ? state.amountFiatText
            : state.receiveFiatText,
      );
}

/// The line under [side]'s amount: its value in the unit not being typed, or
/// `--` when that takes a price that has not loaded.
String swapAmountMetaText(SwapState state, SwapAmountInputSide side) {
  final (asset, tokenText, fiatText, mode) = switch (side) {
    SwapAmountInputSide.pay => (
      state.direction.fromAsset(state.externalAsset),
      state.amountText,
      state.amountFiatText,
      state.amountInputMode,
    ),
    SwapAmountInputSide.receive => (
      state.direction.toAsset(state.externalAsset),
      state.receiveAmountText,
      state.receiveFiatText,
      state.receiveAmountInputMode,
    ),
  };
  final unknown =
      tokenText.trim().isEmpty &&
      (swapAmountEstimateMissing(state, side) || _isPositiveAmount(fiatText));
  if (mode == SwapAmountInputMode.fiat) {
    return unknown
        ? '--' // l10n-ignore: placeholder glyph
        : swapTokenAmountDisplayText(tokenAmountText: tokenText);
  }
  return unknown
      ? r'$--'
      : swapFiatDisplayText(state, asset: asset, tokenAmountText: tokenText);
}

bool _isPositiveAmount(String text) => (double.tryParse(text.trim()) ?? 0) > 0;

double? _usableUnitPrice(double? value) {
  return value != null && value.isFinite && value > 0 ? value : null;
}
