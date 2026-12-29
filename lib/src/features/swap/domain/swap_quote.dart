import 'dart:math' as math;

import '../../../core/formatting/number_format.dart';
import 'swap_asset.dart';
import 'swap_direction.dart';
import 'swap_fiat_value_basis.dart';

/// Safety window before a provider quote's hard expiry. Starting an intent
/// inside this window is rejected because execution may not finish in time.
const kSwapQuoteStartExpiryBuffer = Duration(seconds: 5);

/// Runs once a quote request is ready to leave the device, with the deposit
/// deadline it carries. If it fails, the request is not sent.
typedef SwapQuoteSendHook = Future<void> Function(DateTime deadline);

class SwapQuoteRequest {
  const SwapQuoteRequest({
    required this.direction,
    required this.externalAsset,
    double? amount,
    double? sellAmount,
    required this.destination,
    this.mode = SwapQuoteMode.exactInput,
    String? amountText,
    String? sellAmountText,
    this.refundAddress,
    this.dryRun = false,
    this.slippageBps,
    this.deadline,
    this.beforeSend,
    this.confidential = false,
  }) : assert(
         amount != null || sellAmount != null,
         'SwapQuoteRequest amount is required',
       ),
       amount = amount ?? sellAmount ?? 0,
       amountText = amountText ?? sellAmountText;

  final SwapDirection direction;
  final SwapAsset externalAsset;
  final SwapQuoteMode mode;
  final double amount;
  final String? amountText;
  final String destination;
  final String? refundAddress;
  final bool dryRun;
  final int? slippageBps;
  final Duration? deadline;
  final SwapQuoteSendHook? beforeSend;

  /// Requests NEAR Intents' confidential route, which hides the link between
  /// the deposit and the payout.
  final bool confidential;

  SwapAsset get sellAsset => direction.fromAsset(externalAsset);
  SwapAsset get receiveAsset => direction.toAsset(externalAsset);
  SwapAsset get amountAsset => mode.usesInputAmount ? sellAsset : receiveAsset;

  double get sellAmount {
    if (!mode.usesInputAmount) {
      throw StateError('Exact-output quote requests do not carry sellAmount');
    }
    return amount;
  }

  String? get sellAmountText => mode.usesInputAmount ? amountText : null;
}

/// Detail values a provider may leave without an amount. Quotes and swap
/// records store these exact words, which earlier builds also wrote and show;
/// screens word them through `swapDetailValueText`.
const kSwapIncludedInRateToken =
    'Included in shown rate'; // l10n-ignore: stored token
const kSwapNotReportedToken = 'Not reported'; // l10n-ignore: stored token
const kSwapRatePendingToken = 'Rate pending'; // l10n-ignore: stored token

/// A ZEC pair's rate, always priced per ZEC so both swap directions and Pay
/// read alike: `1 ZEC = 796.73 USDC`, `1 ZEC = 229.4M PEPE`.
String swapZecRateText(SwapAsset externalAsset, double externalPerZec) =>
    '1 ZEC = ${formatSwapRateAmount(externalPerZec)} ' // l10n-ignore: rate format
    '${externalAsset.symbol}';

/// At least four significant digits and two decimals, grouped, below 10,000,
/// so a stablecoin keeps its cents; from 10,000, K, M or B truncated to four
/// significant digits.
String formatSwapRateAmount(double value) {
  if (!value.isFinite || value <= 0) return '--'; // l10n-ignore: placeholder
  if (value < 10000) {
    var fractionDigits = 2;
    for (var bound = 10.0; value < bound && fractionDigits < 20; bound /= 10) {
      fractionDigits++;
    }
    final fixed = value.toStringAsFixed(fractionDigits);
    if (double.parse(fixed) < 10000) {
      final [whole, fraction] = fixed.split('.');
      return '${formatGroupedIntegerDigits(whole)}.$fraction';
    }
  }
  const markers = ['K', 'M', 'B']; // l10n-ignore: amount suffixes
  final digits = BigInt.from(value < 10000 ? 10000 : value).toString();
  final group = math.min((digits.length - 1) ~/ 3, markers.length);
  final lead = digits.length - group * 3;
  final fraction = digits
      .substring(lead, lead + math.max(0, 4 - lead))
      .replaceFirst(RegExp(r'0+$'), '');
  final whole = digits.substring(0, lead);
  return '$whole${fraction.isEmpty ? '' : '.$fraction'}${markers[group - 1]}';
}

class SwapDepositInstruction {
  const SwapDepositInstruction({
    required this.asset,
    required this.address,
    this.expiresInLabel,
    this.reuseWarning,
    this.memo,
    this.deadline,
  });

  final SwapAsset asset;
  final String address;

  /// No screen reads these; screens word the deadline from [deadline] and
  /// show their own reuse warning.
  final String? expiresInLabel;
  final String? reuseWarning;
  final String? memo;
  final DateTime? deadline;
}

class SwapProviderRefundInfo {
  const SwapProviderRefundInfo({
    this.minimumDepositText,
    this.refundFeeText,
    this.recordedRefundFeeText,
    this.depositedAmountText,
    this.refundedAmountText,
    this.refundReason,
  });

  final String? minimumDepositText;
  final String? refundFeeText;

  /// Refund fee reported in status details, rather than the quote estimate.
  final String? recordedRefundFeeText;
  final String? depositedAmountText;
  final String? refundedAmountText;
  final String? refundReason;

  bool get hasRecordedRefund {
    final amountText = refundedAmountText?.trim();
    if (amountText == null || amountText.isEmpty) return false;
    final amount = double.tryParse(
      amountText.split(' ').first.replaceAll(',', ''),
    );
    return amount != null && amount > 0;
  }

  bool get hasAny =>
      minimumDepositText != null ||
      refundFeeText != null ||
      recordedRefundFeeText != null ||
      depositedAmountText != null ||
      refundedAmountText != null ||
      refundReason != null;

  SwapProviderRefundInfo merge(SwapProviderRefundInfo? other) {
    if (other == null) return this;
    return SwapProviderRefundInfo(
      minimumDepositText: other.minimumDepositText ?? minimumDepositText,
      refundFeeText: other.refundFeeText ?? refundFeeText,
      recordedRefundFeeText:
          other.recordedRefundFeeText ?? recordedRefundFeeText,
      depositedAmountText: other.depositedAmountText ?? depositedAmountText,
      refundedAmountText: other.refundedAmountText ?? refundedAmountText,
      refundReason: other.refundReason ?? refundReason,
    );
  }
}

class SwapQuote {
  const SwapQuote({
    required this.direction,
    required this.sellAsset,
    required this.receiveAsset,
    required this.externalAsset,
    this.mode = SwapQuoteMode.exactInput,
    required this.sellAmount,
    required this.receiveAmount,
    required this.minimumReceiveAmount,
    required this.providerLabel,
    required this.feeLabel,
    this.totalFeesText,
    this.expiryLabel,
    required this.depositInstruction,
    this.quoteExpiresAt,
    this.providerQuoteId,
    this.sellAmountBaseUnits,
    this.sellAmountTextOverride,
    this.receiveEstimateTextOverride,
    this.minimumReceiveTextOverride,
    this.slippageToleranceTextOverride,
    this.rateTextOverride,
    this.providerRefundInfo,
    this.fiatValueBasis,
    this.swapRefundIndex,
    this.receiveRequestId,
    this.confidential = false,
  });

  factory SwapQuote.estimate({
    required SwapDirection direction,
    required SwapAsset externalAsset,
    double? amount,
    double? sellAmount,
    SwapQuoteMode mode = SwapQuoteMode.exactInput,
    String providerLabel = 'NEAR Intents', // l10n-ignore: brand name
    String? expiryLabel = '07:12',
    DateTime? quoteExpiresAt,
    DateTime? depositDeadline,
    required double externalPerZec,
    int slippageBps = 50,
  }) {
    assert(externalAsset.name != 'zec');
    final quoteAmount = amount ?? sellAmount;
    if (quoteAmount == null) {
      throw ArgumentError('SwapQuote.estimate amount is required');
    }
    final sellAsset = direction.fromAsset(externalAsset);
    final receiveAsset = direction.toAsset(externalAsset);
    final rate = externalPerZec;
    final estimatedSellAmount = switch (mode) {
      SwapQuoteMode.exactInput || SwapQuoteMode.flexInput => quoteAmount,
      SwapQuoteMode.exactOutput =>
        direction.sendsZec ? quoteAmount / rate : quoteAmount * rate,
    };
    final receiveAmount = switch (mode) {
      SwapQuoteMode.exactInput || SwapQuoteMode.flexInput =>
        direction.sendsZec ? quoteAmount * rate : quoteAmount / rate,
      SwapQuoteMode.exactOutput => quoteAmount,
    };
    return SwapQuote(
      direction: direction,
      sellAsset: sellAsset,
      receiveAsset: receiveAsset,
      externalAsset: externalAsset,
      mode: mode,
      sellAmount: estimatedSellAmount,
      receiveAmount: receiveAmount,
      minimumReceiveAmount: receiveAmount * (1 - slippageBps / 10000),
      providerLabel: providerLabel,
      feeLabel: kSwapIncludedInRateToken,
      expiryLabel: expiryLabel,
      quoteExpiresAt: quoteExpiresAt,
      depositInstruction: SwapDepositInstruction(
        asset: sellAsset,
        address:
            'one-time-${sellAsset.symbol.toLowerCase()}-deposit-placeholder',
        deadline: depositDeadline,
      ),
      rateTextOverride: swapZecRateText(externalAsset, rate),
    );
  }

  final SwapDirection direction;
  final SwapAsset sellAsset;
  final SwapAsset receiveAsset;
  final SwapAsset externalAsset;
  final SwapQuoteMode mode;
  final double sellAmount;
  final double receiveAmount;
  final double minimumReceiveAmount;
  final String providerLabel;

  /// The provider's fee text, or [kSwapIncludedInRateToken].
  final String feeLabel;
  final String? totalFeesText;

  /// Overrides the expiry shown in review; null words it from
  /// [quoteExpiresAt] (`swapQuoteExpiryText`).
  final String? expiryLabel;
  final DateTime? quoteExpiresAt;
  final SwapDepositInstruction depositInstruction;
  final String? providerQuoteId;
  final BigInt? sellAmountBaseUnits;
  final String? sellAmountTextOverride;
  final String? receiveEstimateTextOverride;
  final String? minimumReceiveTextOverride;
  final String? slippageToleranceTextOverride;
  final String? rateTextOverride;
  final SwapProviderRefundInfo? providerRefundInfo;
  final SwapFiatValueBasis? fiatValueBasis;

  /// Local key identity. Never sent to the quote provider.
  final BigInt? swapRefundIndex;

  /// Local identity of the incoming quote request that reserved this quote's
  /// receive address. Never sent to the quote provider.
  final String? receiveRequestId;

  /// Copies `quote`, replacing each local identity that is given.
  SwapQuote.withLocalIdentity(
    SwapQuote quote, {
    BigInt? swapRefundIndex,
    String? receiveRequestId,
  }) : direction = quote.direction,
       sellAsset = quote.sellAsset,
       receiveAsset = quote.receiveAsset,
       externalAsset = quote.externalAsset,
       mode = quote.mode,
       sellAmount = quote.sellAmount,
       receiveAmount = quote.receiveAmount,
       minimumReceiveAmount = quote.minimumReceiveAmount,
       providerLabel = quote.providerLabel,
       feeLabel = quote.feeLabel,
       totalFeesText = quote.totalFeesText,
       expiryLabel = quote.expiryLabel,
       quoteExpiresAt = quote.quoteExpiresAt,
       depositInstruction = quote.depositInstruction,
       providerQuoteId = quote.providerQuoteId,
       sellAmountBaseUnits = quote.sellAmountBaseUnits,
       sellAmountTextOverride = quote.sellAmountTextOverride,
       receiveEstimateTextOverride = quote.receiveEstimateTextOverride,
       minimumReceiveTextOverride = quote.minimumReceiveTextOverride,
       slippageToleranceTextOverride = quote.slippageToleranceTextOverride,
       rateTextOverride = quote.rateTextOverride,
       providerRefundInfo = quote.providerRefundInfo,
       fiatValueBasis = quote.fiatValueBasis,
       confidential = quote.confidential,
       swapRefundIndex = swapRefundIndex ?? quote.swapRefundIndex,
       receiveRequestId = receiveRequestId ?? quote.receiveRequestId;

  /// Whether the provider confirmed the confidential route for this quote.
  final bool confidential;

  /// Deadline used by review countdowns and the start gate. Provider quote
  /// expiries reserve [kSwapQuoteStartExpiryBuffer]; deposit-only deadlines
  /// do not need the provider execution buffer.
  DateTime? get actionDeadline {
    final providerDeadline = quoteExpiresAt;
    return providerDeadline == null
        ? depositInstruction.deadline
        : providerDeadline.subtract(kSwapQuoteStartExpiryBuffer);
  }

  String get pairText => '${sellAsset.symbol} -> ${receiveAsset.symbol}';
  String get sellAmountText =>
      sellAmountTextOverride ??
      '${mode == SwapQuoteMode.exactOutput ? sellAsset.formatAmountUp(sellAmount) : sellAsset.formatAmount(sellAmount)} ${sellAsset.symbol}';
  String get receiveEstimateText =>
      receiveEstimateTextOverride ??
      '${mode.usesInputAmount ? receiveAsset.formatAmountDown(receiveAmount) : receiveAsset.formatAmount(receiveAmount)} ${receiveAsset.symbol}';
  String get minimumReceiveText =>
      minimumReceiveTextOverride ??
      '${receiveAsset.formatAmountDown(minimumReceiveAmount)} ${receiveAsset.symbol}';

  String get slippageToleranceText {
    final override = slippageToleranceTextOverride;
    if (override != null) {
      return override;
    }
    final percent = receiveProtectionPercent;
    final sellBuffer = sellAmount * percent / 100;
    return '${formatSwapProtectionAmount(sellAsset, sellBuffer)} ' // l10n-ignore: amount format
        '${sellAsset.symbol} (${formatSwapProtectionPercent(percent)})';
  }

  double get receiveProtectionPercent {
    if (receiveAmount <= 0 || !receiveAmount.isFinite) return 0;
    final buffer = receiveAmount - minimumReceiveAmount;
    return buffer <= 0 || !buffer.isFinite ? 0 : buffer / receiveAmount * 100;
  }

  /// Receive-side counterpart to [slippageToleranceText]: how much of the
  /// asset being received is protected by the configured slippage (the gap
  /// between the quoted and the guaranteed-minimum receive). Figma's review
  /// card lists this as a dedicated "Price protection" row.
  String get priceProtectionText {
    final percent = receiveProtectionPercent;
    final buffer = receiveAmount - minimumReceiveAmount;
    final amount = buffer <= 0 || !buffer.isFinite ? 0.0 : buffer;
    return '${formatSwapProtectionAmount(receiveAsset, amount)} ' // l10n-ignore: amount format
        '${receiveAsset.symbol} (${formatSwapProtectionPercent(percent)})';
  }

  String get rateText {
    final override = rateTextOverride;
    if (override != null) {
      return override;
    }
    if (sellAmount <= 0 || receiveAmount <= 0) return kSwapRatePendingToken;
    return swapZecRateText(
      externalAsset,
      direction.sendsZec
          ? receiveAmount / sellAmount
          : sellAmount / receiveAmount,
    );
  }
}
