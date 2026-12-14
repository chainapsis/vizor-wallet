import '../../../../core/l10n/l10n.dart';
import 'package:flutter/widgets.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/app_icon.dart';
import '../../../../core/widgets/app_profile_picture.dart';
import '../../../../core/widgets/mobile/mobile_address_verify_sheet.dart';
import '../../../../core/widgets/mobile/mobile_surface_card.dart';
import '../../../../core/widgets/review_info_row.dart';
import '../../../address_book/models/address_book_contact.dart';
import '../../../swap/domain/swap_quote.dart';
import '../../../../core/formatting/address_display.dart';
import '../../../swap/models/swap_quote_text.dart';
import '../../../swap/widgets/swap_asset_icon.dart';

const _reviewCardRadius = 28.0;

/// Mobile Pay review content from Figma light/dark frames 6268:32537 and
/// 6268:85861, including the quote-expired variants 6268:85289/85888.
class MobilePayReviewContent extends StatefulWidget {
  const MobilePayReviewContent({
    required this.quote,
    required this.recipientAddress,
    required this.recipientContact,
    required this.payingFiatText,
    required this.convertedFiatText,
    required this.expiresInText,
    required this.expired,
    this.flowConnector,
    super.key,
  });

  final SwapQuote quote;
  final String recipientAddress;
  final AddressBookContact? recipientContact;
  final String? payingFiatText;
  final String? convertedFiatText;
  final String? expiresInText;
  final bool expired;

  /// Optional replacement for the gap between the paying and recipient rows.
  final Widget? flowConnector;

  @override
  State<MobilePayReviewContent> createState() => _MobilePayReviewContentState();
}

class _MobilePayReviewContentState extends State<MobilePayReviewContent> {
  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final quote = widget.quote;
    final contact = widget.recipientContact;
    final compactRecipient = truncatedAddress(widget.recipientAddress);

    return Column(
      key: const ValueKey('mobile_pay_review_content'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          key: const ValueKey('mobile_pay_review_summary_card'),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm,
            vertical: AppSpacing.md,
          ),
          decoration: BoxDecoration(
            color: colors.background.ground,
            borderRadius: BorderRadius.circular(_reviewCardRadius),
            boxShadow: mobileSurfaceShadows(colors),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ReviewInfoRow(
                key: const ValueKey('mobile_pay_review_paying_row'),
                label: context.l10n.payReviewPaying,
                value: quote.receiveEstimateText,
                valueFit: BoxFit.scaleDown,
                leading: SwapAssetIcon(
                  asset: quote.receiveAsset,
                  size: AppAssetSize.size,
                  badgeScale: 0.5,
                  overhangScale: 0.1,
                ),
                bottomLeftText: widget.payingFiatText,
              ),
              widget.flowConnector ?? const SizedBox(height: AppSpacing.md),
              ReviewInfoRow(
                key: const ValueKey('mobile_pay_review_recipient_row'),
                label: context.l10n.commonTo,
                value: contact?.label ?? compactRecipient,
                // An address headline shrinks to fit a narrow phone rather
                // than losing its tail.
                valueFit: contact == null ? BoxFit.scaleDown : null,
                leading: contact == null
                    ? const ReviewInfoIconCircle(iconName: AppIcons.wallet)
                    : AppProfilePicture(
                        profilePictureId: contact.profilePictureId,
                        size: AppProfilePictureSize.navLarge,
                      ),
                bottomLeftText: contact == null
                    ? context.l10n.payReviewUnknownAddress
                    : compactRecipient,
                trailingActionLabel: context.l10n.commonFullAddress,
                trailingActionKey: const ValueKey(
                  'mobile_pay_review_full_address_button',
                ),
                onTrailingAction: () => showMobileAddressVerifySheet(
                  context,
                  title: context.l10n.commonAddressForChain(
                    quote.receiveAsset.chainLabel,
                  ),
                  address: widget.recipientAddress,
                  leading: SwapAssetIcon(
                    asset: quote.receiveAsset,
                    size: 32,
                    showChainBadge: false,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        _QuoteExpiryDivider(
          expired: widget.expired,
          expiresInText:
              widget.expiresInText ?? swapQuoteExpiryText(context.l10n, quote),
        ),
        const SizedBox(height: AppSpacing.md),
        Container(
          key: const ValueKey('mobile_pay_review_converted_card'),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm,
            vertical: AppSpacing.md,
          ),
          decoration: BoxDecoration(
            color: colors.background.ground,
            borderRadius: BorderRadius.circular(_reviewCardRadius),
            boxShadow: mobileSurfaceShadows(colors),
          ),
          child: Opacity(
            key: const ValueKey('mobile_pay_review_converted_opacity'),
            opacity: widget.expired ? 0.5 : 1,
            child: ReviewInfoRow(
              key: const ValueKey('mobile_pay_review_converted_row'),
              label: context.l10n.payReviewConvertedAmount,
              value: quote.sellAmountText,
              valueFit: BoxFit.scaleDown,
              leading: SwapAssetIcon(
                asset: quote.sellAsset,
                size: AppAssetSize.size,
                showChainBadge: false,
              ),
              bottomLeftText: widget.convertedFiatText,
            ),
          ),
        ),
      ],
    );
  }
}

class _QuoteExpiryDivider extends StatelessWidget {
  const _QuoteExpiryDivider({
    required this.expired,
    required this.expiresInText,
  });

  final bool expired;
  final String expiresInText;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return SizedBox(
      key: const ValueKey('mobile_pay_review_expiry_divider'),
      height: 38,
      child: Row(
        children: [
          Expanded(child: _DividerLine(color: colors.border.subtle)),
          const SizedBox(width: AppSpacing.s),
          if (expired)
            Text(
              context.l10n.payReviewQuoteExpired,
              style: AppTypography.labelLarge.copyWith(
                color: colors.text.destructive,
              ),
            )
          else
            Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: context.l10n.payReviewQuoteExpiresIn,
                    style: AppTypography.labelLarge.copyWith(
                      color: colors.text.secondary,
                    ),
                  ),
                  TextSpan(
                    text: expiresInText,
                    style: AppTypography.labelLarge.copyWith(
                      color: colors.text.accent,
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(width: AppSpacing.s),
          Expanded(child: _DividerLine(color: colors.border.subtle)),
        ],
      ),
    );
  }
}

class _DividerLine extends StatelessWidget {
  const _DividerLine({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 1.5,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(AppRadii.medium),
      ),
    );
  }
}

/// Bottom-pinned actions for the active, submitting, blocked, expired, and
/// inactive Pay review states. The inactive variant mirrors
/// [MobileSwapReviewActions]: a lone return button after Keystone signing
/// left this review without a live quote.
class MobilePayReviewActions extends StatelessWidget {
  const MobilePayReviewActions({
    required this.expired,
    required this.starting,
    this.inactive = false,
    required this.startBlockedReason,
    this.waitLabel,
    required this.onConfirm,
    required this.onRefreshQuote,
    required this.onCancel,
    super.key,
  });

  final bool expired;
  final bool starting;
  final bool inactive;
  final String? startBlockedReason;
  final String? waitLabel;
  final VoidCallback onConfirm;
  final VoidCallback onRefreshQuote;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final blocked = (startBlockedReason != null || waitLabel != null);
    final primaryLabel = inactive
        ? context.l10n.payReviewReturnToPay
        : expired
        ? context.l10n.payReviewRefreshQuote
        : blocked
        ? waitLabel ?? context.l10n.commonNotEnoughZec
        : starting
        ? context.l10n.commonPayingButton
        : context.l10n.payReviewConfirmPay;
    final primaryAction = inactive
        ? onCancel
        : expired
        ? onRefreshQuote
        : blocked || starting
        ? null
        : onConfirm;
    final primaryKey = inactive
        ? const ValueKey('mobile_pay_review_return_to_pay_button')
        : expired
        ? const ValueKey('mobile_pay_review_refresh_quote_button')
        : const ValueKey('mobile_pay_review_confirm_button');

    return Column(
      key: const ValueKey('mobile_pay_review_actions'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppButton(
          key: primaryKey,
          expand: true,
          constrainContent: true,
          onPressed: primaryAction,
          leading: inactive || blocked || starting
              ? null
              : AppIcon(
                  expired ? AppIcons.renew : AppIcons.paid,
                  size: AppIconSize.large,
                ),
          child: Text(primaryLabel),
        ),
        if (!inactive) ...[
          const SizedBox(height: AppSpacing.s),
          AppButton(
            key: const ValueKey('mobile_pay_review_cancel_button'),
            variant: AppButtonVariant.ghost,
            expand: true,
            constrainContent: true,
            onPressed: starting ? null : onCancel,
            child: Text(context.l10n.commonCancel),
          ),
        ],
      ],
    );
  }
}
