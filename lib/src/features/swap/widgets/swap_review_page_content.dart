import '../../../core/l10n/l10n.dart';

import 'package:flutter/widgets.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/address_line_text.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/review_list_row.dart';
import '../../../core/widgets/review_wrap_card.dart';
import '../../address_book/models/address_book_contact.dart';
import '../domain/swap_address_plan.dart';
import '../domain/swap_contract.dart';
import '../models/swap_address_book_helpers.dart';
import '../../../core/formatting/address_display.dart';
import '../models/swap_detail_tooltips.dart';
import '../models/swap_fiat_value_formatting.dart';
import '../models/swap_quote_text.dart';
import '../models/swap_token_amount_formatting.dart';
import 'swap_amount_text.dart';
import 'one_time_address_label.dart';
import 'swap_review_info.dart';

/// Content width inside the 420 content area (Figma ' Review' frame).
const double _swapReviewContentWidth = 396;

class SwapReviewPageContent extends StatelessWidget {
  const SwapReviewPageContent({
    required this.quote,
    required this.addressPlan,
    required this.expired,
    required this.amountWarning,
    required this.startError,
    this.startBlockedReason,
    this.slippageToleranceTextOverride,
    this.payFiatTextOverride,
    this.receiveFiatTextOverride,
    this.onCopy,
    this.showTitle = true,
    this.addressBookContacts = const [],
    this.userExternalContactId,
    this.payMode = false,
    this.flowConnector,
    super.key,
  });

  final SwapQuote quote;
  final SwapAddressPlan addressPlan;

  /// Saved contacts used to label the recipient/refund address lines when
  /// they match an address-book entry.
  final Iterable<AddressBookContact> addressBookContacts;
  final String? userExternalContactId;
  final bool expired;
  final String? amountWarning;
  final String? startError;
  final String? startBlockedReason;
  final String? slippageToleranceTextOverride;
  final String? payFiatTextOverride;
  final String? receiveFiatTextOverride;

  /// Copies the full counterparty address to the clipboard (and surfaces a
  /// toast). Wired by the screen so the review summary's Copy affordance
  /// reuses the same mechanic as the rest of the swap flow.
  final ValueChanged<String>? onCopy;

  /// The mobile host renders its own top-nav title; it hides this
  /// inline one so "Review swap" doesn't appear twice.
  final bool showTitle;
  final bool payMode;

  /// Optional replacement for the paying/receiving flow arrow row.
  final Widget? flowConnector;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return SizedBox(
      key: const ValueKey('swap_review_panel'),
      width: _swapReviewContentWidth,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showTitle) ...[
            Text(
              payMode
                  ? context.l10n.swapReviewConfirmPaymentTitle
                  : context.l10n.commonReviewSwap,
              key: ValueKey(payMode ? 'pay_review_title' : 'swap_review_title'),
              textAlign: TextAlign.center,
              style: AppTypography.bodyLarge.copyWith(
                fontWeight: FontWeight.w600,
                color: colors.text.accent,
              ),
            ),
            const SizedBox(height: AppSpacing.base),
          ],
          if (payMode && quote.direction.sendsZec)
            _PayReviewCard(
              quote: quote,
              addressPlan: addressPlan,
              onCopy: onCopy,
            )
          else ...[
            SwapReviewInfo(
              pay: _paySideData(context.l10n),
              receive: _receiveSideData(context.l10n),
              onCopy: onCopy,
              flowConnector: flowConnector,
            ),
            const SizedBox(height: AppSpacing.base),
            _SwapReviewDetailCard(
              quote: quote,
              slippageToleranceTextOverride: slippageToleranceTextOverride,
            ),
          ],
          if (amountWarning != null) ...[
            const SizedBox(height: AppSpacing.sm),
            _ReviewNotice(
              key: const ValueKey('swap_review_amount_warning'),
              message: amountWarning!,
            ),
          ],
          if (expired) ...[
            const SizedBox(height: AppSpacing.sm),
            _ReviewNotice(message: context.l10n.swapReviewQuoteExpired),
          ],
          if (startError != null) ...[
            const SizedBox(height: AppSpacing.sm),
            _ReviewNotice(message: startError!),
          ],
          if (startBlockedReason != null) ...[
            const SizedBox(height: AppSpacing.sm),
            _ReviewNotice(message: startBlockedReason!),
          ],
        ],
      ),
    );
  }

  SwapReviewInfoSideData _paySideData(AppLocalizations l10n) {
    final sendsZec = quote.direction.sendsZec;
    // ZEC side shows the fiat value; the external pay side (external→ZEC)
    // shows the refund address.
    if (sendsZec) {
      return SwapReviewInfoSideData(
        asset: quote.sellAsset,
        label: payMode ? l10n.commonYouPay : l10n.commonYourePaying,
        amountText: groupSwapAmountText(quote.sellAmountText),
        detailText: payMode
            ? l10n.commonPrivatelyFromShieldedBalance
            : groupSwapAmountText(payFiatTextOverride ?? _payFiatText(quote)),
        oneTimeAddress: addressPlan.oneTimeZecAddress
            ? OneTimeAddressRole.refund
            : null,
      );
    }
    final refundAddress = addressPlan.oneClickRefundTo.trim();
    return SwapReviewInfoSideData(
      asset: quote.sellAsset,
      label: l10n.commonYourePaying,
      amountText: groupSwapAmountText(quote.sellAmountText),
      // Under the amount paid, a bare address would read as the payee.
      detailAddress: _contactAwareAddressLine(
        l10n.commonRefundToAddress,
        refundAddress,
        quote.sellAsset,
        keepBefore: true,
      ),
      detailCopyText: refundAddress,
    );
  }

  SwapReviewInfoSideData _receiveSideData(AppLocalizations l10n) {
    final sendsZec = quote.direction.sendsZec;
    // ZEC side shows the fiat value; the external receive side (ZEC→external)
    // shows the recipient address with its chain label.
    if (!sendsZec) {
      return SwapReviewInfoSideData(
        asset: quote.receiveAsset,
        label: l10n.commonYoureReceiving,
        amountText: groupSwapAmountText(quote.receiveEstimateText),
        detailText: groupSwapAmountText(
          receiveFiatTextOverride ?? _receiveFiatText(quote),
        ),
        oneTimeAddress: addressPlan.oneTimeZecAddress
            ? OneTimeAddressRole.payout
            : null,
      );
    }
    final recipientAddress = addressPlan.userExternalAddress.trim();
    return SwapReviewInfoSideData(
      asset: quote.receiveAsset,
      label: payMode ? l10n.commonRecipientGets : l10n.commonYoureReceiving,
      amountText: groupSwapAmountText(quote.receiveEstimateText),
      detailAddress: _contactAwareAddressLine(
        (address) =>
            l10n.commonToAddressOnChain(address, quote.receiveAsset.chainLabel),
        recipientAddress,
        quote.receiveAsset,
      ),
      detailCopyText: recipientAddress,
    );
  }

  /// [template]'s compact address line, naming the saved contact when the
  /// address matches an address-book entry on [asset]'s chain.
  AddressLine _contactAwareAddressLine(
    String Function(String address) template,
    String address,
    SwapAsset asset, {
    bool keepBefore = false,
  }) {
    return AddressLine.inTemplate(
      template,
      address: truncatedAddress(address),
      keepBefore: keepBefore,
      label: addressBookContactForSwapAsset(
        contacts: addressBookContacts,
        asset: asset,
        address: address,
        contactId: userExternalContactId,
      )?.label,
    );
  }
}

class _PayReviewCard extends StatelessWidget {
  const _PayReviewCard({
    required this.quote,
    required this.addressPlan,
    required this.onCopy,
  });

  final SwapQuote quote;
  final SwapAddressPlan addressPlan;
  final ValueChanged<String>? onCopy;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final recipientAddress = addressPlan.userExternalAddress.trim();
    final feeText = quote.totalFeesText?.trim();
    return ReviewWrapCard(
      key: const ValueKey('pay_review_summary'),
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              context.l10n.commonRecipientGets,
              textAlign: TextAlign.center,
              style: AppTypography.labelSmall.copyWith(
                color: colors.text.secondary,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                quote.receiveEstimateText,
                maxLines: 1,
                style: appSerifDisplayStyle(
                  color: colors.text.accent,
                ).copyWith(fontSize: 46, height: 1),
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
            _PayRecipientPill(
              asset: quote.receiveAsset,
              address: recipientAddress,
              onCopy: onCopy,
            ),
          ],
        ),
        const ReviewWrapDivider(),
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    context.l10n.commonYouPay,
                    style: AppTypography.bodyMediumStrong.copyWith(
                      color: colors.text.secondary,
                    ),
                  ),
                ),
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: Text(
                      '≈ ${quote.sellAmountText}',
                      maxLines: 1,
                      style: appSerifDisplayStyle(
                        color: colors.text.accent,
                      ).copyWith(fontSize: 20, height: 1),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.xs),
            Row(
              children: [
                Container(
                  width: 9,
                  height: 9,
                  decoration: BoxDecoration(
                    color: colors.icon.accent,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(width: AppSpacing.xs),
                Expanded(
                  child: Text(
                    context.l10n.commonPrivatelyFromShieldedBalance,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.labelSmall.copyWith(
                      color: colors.text.secondary,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
        const ReviewWrapDivider(),
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ReviewListRow(
              label: context.l10n.commonRate,
              value: swapDetailValueText(context.l10n, quote.rateText),
            ),
            if (feeText != null && feeText.isNotEmpty)
              ReviewListRow(
                label: context.l10n.commonNetworkConversionFees,
                value: feeText,
              ),
            ReviewListRow(
              label: context.l10n.swapReviewQuoteHolds,
              value: swapQuoteExpiryText(context.l10n, quote),
            ),
          ],
        ),
      ],
    );
  }
}

class _PayRecipientPill extends StatelessWidget {
  const _PayRecipientPill({
    required this.asset,
    required this.address,
    required this.onCopy,
  });

  final SwapAsset asset;
  final String address;
  final ValueChanged<String>? onCopy;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final copyable = address.isNotEmpty && onCopy != null;
    return Center(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: copyable ? () => onCopy!(address) : null,
        child: Container(
          constraints: const BoxConstraints(maxWidth: 300),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.s,
            vertical: AppSpacing.xxs,
          ),
          decoration: ShapeDecoration(
            color: colors.background.neutralSubtleOpacity,
            shape: const StadiumBorder(),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: _ChainAddressText(
                  chain: asset.chainLabel,
                  address: truncatedAddress(address),
                  style: AppTypography.labelSmall.copyWith(
                    color: colors.text.secondary,
                  ),
                ),
              ),
              if (copyable) ...[
                const SizedBox(width: AppSpacing.xxs),
                AppIcon(
                  AppIcons.copy,
                  size: AppIconSize.medium,
                  color: colors.icon.regular,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// "Chain · address" on one line. A chain name too long for the room is
/// shortened first, so the address keeps every character.
class _ChainAddressText extends StatelessWidget {
  const _ChainAddressText({
    required this.chain,
    required this.address,
    required this.style,
  });

  final String chain;
  final String address;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              chain,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              // A shortened name ends at its ellipsis, not at the room's edge.
              textWidthBasis: TextWidthBasis.longestLine,
              style: style,
            ),
          ),
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: constraints.maxWidth),
            child: Text(
              ' · $address',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
          ),
        ],
      ),
    );
  }
}

class SwapReviewPageActions extends StatelessWidget {
  const SwapReviewPageActions({
    required this.expired,
    required this.starting,
    this.startBlockedReason,
    this.waitLabel,
    required this.sendsZec,
    required this.onCancelReview,
    required this.onReviewAgain,
    required this.onStartIntent,
    this.payMode = false,
    this.receiveAmountText,
    super.key,
  });

  final bool expired;
  final bool starting;
  final String? startBlockedReason;
  final String? waitLabel;
  final bool sendsZec;
  final VoidCallback onCancelReview;
  final VoidCallback onReviewAgain;
  final VoidCallback onStartIntent;
  final bool payMode;
  final String? receiveAmountText;

  @override
  Widget build(BuildContext context) {
    final startingLabel = payMode
        ? context.l10n.commonPayingButton
        : sendsZec
        ? context.l10n.swapReviewStartingSending
        : context.l10n.swapReviewStartingLockingQuote;
    final primaryLabel = expired
        ? context.l10n.swapReviewReviewAgain
        : (startBlockedReason != null || waitLabel != null)
        ? waitLabel ?? context.l10n.commonNotEnoughZec
        : starting
        ? startingLabel
        : payMode
        ? _payReviewActionLabel(context.l10n, receiveAmountText)
        : context.l10n.swapReviewConfirmSwap;
    final showPrimaryArrow =
        !expired &&
        !starting &&
        startBlockedReason == null &&
        waitLabel == null;
    return SizedBox(
      key: const ValueKey('swap_review_actions'),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          AppButton(
            key: expired
                ? const ValueKey('swap_review_again_button')
                : const ValueKey('swap_start_button'),
            onPressed: (startBlockedReason != null || waitLabel != null)
                ? null
                : expired
                ? onReviewAgain
                : starting
                ? null
                : onStartIntent,
            variant: AppButtonVariant.primary,
            size: AppButtonSize.large,
            minWidth: 196,
            leading: showPrimaryArrow
                ? payMode
                      ? const AppIcon(AppIcons.coins)
                      : const AppIcon(AppIcons.swapArrows)
                : null,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 184),
              child: Text(
                primaryLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.s),
          AppButton(
            key: const ValueKey('swap_review_cancel_button'),
            // A start under way ends in its order, not back in the composer.
            onPressed: starting ? null : onCancelReview,
            variant: AppButtonVariant.ghost,
            size: AppButtonSize.large,
            minWidth: 196,
            child: Text(context.l10n.commonCancel),
          ),
        ],
      ),
    );
  }
}

String _payReviewActionLabel(AppLocalizations l10n, String? receiveAmountText) {
  final amount = compactSwapAmountText(receiveAmountText ?? '').trim();
  return amount.isEmpty
      ? l10n.swapReviewConfirmPaymentTitle
      : l10n.swapReviewPayAmount(amount);
}

/// Figma 'Review Wrap': the slippage / minimum / fee summary card, built on
/// the core [ReviewWrapCard] + [ReviewListRow] primitives.
class _SwapReviewDetailCard extends StatelessWidget {
  const _SwapReviewDetailCard({
    required this.quote,
    required this.slippageToleranceTextOverride,
  });

  final SwapQuote quote;
  final String? slippageToleranceTextOverride;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return ReviewWrapCard(
      key: const ValueKey('swap_review_details'),
      children: [
        // One Figma `List` group: consecutive 32px rows stack with no gap —
        // the card's 16px child gap applies only around the divider.
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ReviewListRow(
              label: context.l10n.commonSlippageTolerance,
              value:
                  slippageToleranceTextOverride ??
                  swapReviewSlippageToleranceText(context.l10n, quote),
            ),
            ReviewListRow(
              label: context.l10n.commonGuaranteedMinimum,
              value: swapReviewMinimumReceiveText(context.l10n, quote),
              trailingIconName: AppIcons.help,
              trailingIconColor: colors.icon.muted,
              trailingIconTooltip: swapMinimumReceiveTooltip(
                context.l10n,
                quote.receiveAsset.symbol,
              ),
            ),
          ],
        ),
        const ReviewWrapDivider(),
        ReviewListRow(
          label: context.l10n.commonSwapFee,
          value: groupSwapAmountText(
            swapDetailValueText(context.l10n, quote.feeLabel),
          ),
          trailingIconName: AppIcons.help,
          trailingIconColor: colors.icon.muted,
          trailingIconTooltip: swapFeeTooltip(context.l10n),
        ),
      ],
    );
  }
}

class _ReviewNotice extends StatelessWidget {
  const _ReviewNotice({required this.message, super.key});

  final String message;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final textStyle = AppTypography.bodySmall.copyWith(
      color: colors.text.destructive,
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          height: textStyle.fontSize! * textStyle.height!,
          child: Center(
            child: AppIcon(
              AppIcons.warning,
              size: 16,
              color: colors.icon.destructive,
            ),
          ),
        ),
        const SizedBox(width: AppSpacing.xs),
        Expanded(child: Text(message, style: textStyle)),
      ],
    );
  }
}

String _payFiatText(SwapQuote quote) {
  return _quoteFiatText(quote.fiatValueBasis?.sellUsdValue(quote.sellAmount));
}

String _receiveFiatText(SwapQuote quote) {
  return _quoteFiatText(
    quote.fiatValueBasis?.receiveUsdValue(quote.receiveAmount),
  );
}

String _quoteFiatText(double? value) {
  return value == null ? r'$--' : swapFormatCompactFiatValue(value);
}

/// Public for the mobile review content, which renders the same row.
String swapReviewSlippageToleranceText(AppLocalizations l10n, SwapQuote quote) {
  return _compactDetailValueText(l10n, quote.slippageToleranceText);
}

/// Public for the mobile review content, which renders the same row.
String swapReviewMinimumReceiveText(AppLocalizations l10n, SwapQuote quote) {
  return _compactDetailValueText(l10n, quote.minimumReceiveText);
}

String _compactDetailValueText(AppLocalizations l10n, String value) {
  final worded = swapDetailValueText(l10n, value);
  return worded == value
      ? groupSwapAmountText(compactSwapAmountText(value))
      : worded;
}
