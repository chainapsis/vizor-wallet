import 'package:flutter/widgets.dart';

import '../../../core/widgets/hybrid_encryption_indicator.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/review_buttons_stack.dart';
import '../../../core/widgets/review_list_row.dart';
import '../../../core/widgets/review_wrap_card.dart';
import 'send_review_layout.dart';
import '../../../core/l10n/l10n.dart';

/// Presentational content view for the redesigned **Review send** step.
///
/// Covers both recipient variants from the Figma specs via
/// [SendReviewRecipient]: address-only (truncated UA headline + Shielded
/// badge) and contact (avatar + name headline + truncated address sub-line).
///
/// This widget owns no wallet/business logic — it renders a snapshot from
/// immutable props so the layout can be validated in Widgetbook before it is
/// wired into the live review screen. All callbacks are optional; the memo
/// expand chevron and fee help icon are visual affordances whose behavior is
/// supplied by the wiring slice.
class SendReviewContentView extends StatelessWidget {
  const SendReviewContentView({
    required this.amountText,
    required this.recipient,
    required this.feeText,
    this.hybridEncryption = false,
    this.isShieldedRecipient = true,
    this.recipientAddressType,
    this.fiatText,
    this.fundingSource,
    this.memoText,
    this.memoExpanded = false,
    this.movedText,
    this.signingTimeText,
    this.requestedAmountText,
    this.isPaymentRequest = false,
    this.titleOverride,
    this.recipientRow,
    this.confirmLabel,
    this.confirmLeadingIconName = AppIcons.plane,
    this.onConfirm,
    this.onCancel,
    this.onShowFullAddress,
    this.onExpandMemo,
    this.onFeeHelp,
    super.key,
  });

  /// Formatted send amount ("123.12 ZEC").
  final String amountText;

  final SendReviewRecipient recipient;

  final bool hybridEncryption;

  /// Pool badge for raw-address recipients.
  final bool isShieldedRecipient;

  /// Full protocol address type from validation when available.
  final String? recipientAddressType;

  /// Formatted fee ("0.012 ZEC").
  final String feeText;

  /// Optional fiat sub-label under the amount; the row is hidden when null.
  final String? fiatText;
  final String? fundingSource;

  /// Optional memo. When null the Message row (and its divider) is omitted
  /// from the wrap card; when present it renders single-line truncated with
  /// the expand affordance.
  final String? memoText;

  /// Whether the Message row shows the full memo (see [ReviewMemoRows]).
  final bool memoExpanded;

  /// Formatted amount that the payment moves to the account's new keys, or null
  /// when it moves none. It is the rest of the user's funds, so privacy mode
  /// masks it.
  final String? movedText;

  /// How long the hardware wallet takes to sign this Quantum-Safe payment, or
  /// null when no device signs it.
  final String? signingTimeText;

  /// Preformatted requested amount, shown only when it differs from what is
  /// about to be sent.
  final String? requestedAmountText;

  /// Retitles the screen "Review Payment" and the recipient row
  /// "Requested by". The link's own `label=` is never shown here.
  final bool isPaymentRequest;

  /// Optional screen title override (for example, `Consolidate notes`).
  final String? titleOverride;

  /// Optional flow-specific recipient row override.
  final Widget? recipientRow;

  /// Primary CTA label. The hardware-account wiring swaps in
  /// "Confirm with Keystone" while keeping the shared layout.
  final String? confirmLabel;

  /// 20px leading icon on the primary CTA (plane, or QR for Keystone).
  final String confirmLeadingIconName;

  final VoidCallback? onConfirm;
  final VoidCallback? onCancel;
  final VoidCallback? onShowFullAddress;
  final VoidCallback? onExpandMemo;
  final VoidCallback? onFeeHelp;

  @override
  Widget build(BuildContext context) {
    final fee = ReviewListRow(
      label: context.l10n.txFeeInfoTitle,
      value: feeText,
      trailingIconName: AppIcons.help,
      trailingIconColor: context.colors.text.secondary,
      trailingIconTooltip: context.l10n.txFeeHelpTooltip,
      onPressed: onFeeHelp,
    );
    final moved = movedText == null
        ? null
        : ReviewListRow(
            label: context.l10n.sendReviewMovedToNewKeys,
            value: movedText!,
          );
    final signingTime = signingTimeText == null
        ? null
        : ReviewListRow(
            label: context.l10n.sendReviewSigningTime,
            value: signingTimeText!,
          );

    return SendReviewContentColumn(
      title:
          titleOverride ??
          (isPaymentRequest
              ? context.l10n.commonReviewPayment
              : context.l10n.sendReviewTitle),
      children: [
        SendReviewInfoSection(
          amountText: amountText,
          fiatText: fiatText,
          recipient: recipient,
          isShieldedRecipient: isShieldedRecipient,
          recipientAddressType: recipientAddressType,
          isPaymentRequest: isPaymentRequest,
          requestedAmountText: requestedAmountText,
          recipientRow: recipientRow,
          onShowFullAddress: onShowFullAddress,
        ),
        if (hybridEncryption)
          HybridEncryptionIndicator.forRecipient(recipient.address),
        ReviewWrapCard(
          children: [
            if (fundingSource != null) ...[
              ReviewListRow(
                label: context.l10n.sendFundingSource,
                value: fundingSource!,
              ),
              const ReviewWrapDivider(),
            ],
            if (memoText != null) ...[
              ReviewMemoRows(
                memoText: memoText!,
                expanded: memoExpanded,
                onToggle: onExpandMemo,
              ),
              const ReviewWrapDivider(),
            ],
            if (moved == null) ...[
              fee,
              if (signingTime != null) ...[
                const ReviewWrapDivider(),
                signingTime,
              ],
            ] else
              // Close together, so that the smallest window still shows both
              // buttons below the card.
              Column(
                spacing: signingTime == null ? AppSpacing.sm : AppSpacing.xxs,
                children: [fee, moved, ?signingTime],
              ),
          ],
        ),
        ReviewButtonsStack(
          primaryKey: const ValueKey('send_confirm_button'),
          primaryLabel: confirmLabel ?? context.l10n.sendReviewConfirmAndSend,
          primaryLeadingIconName: confirmLeadingIconName,
          onPrimaryPressed: onConfirm,
          secondaryLabel: context.l10n.commonCancel,
          onSecondaryPressed: onCancel,
        ),
      ],
    );
  }
}
