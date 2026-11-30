import 'package:flutter/widgets.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_profile_picture.dart';
import '../../../core/widgets/review_info_row.dart';
import '../../../core/widgets/review_list_row.dart';
import '../../../core/widgets/review_wrap_card.dart';
import '../../address_book/models/address_book_contact.dart';
import '../domain/swap_asset.dart';
import '../models/swap_activity_status_mapper.dart';
import '../../../core/formatting/address_display.dart';
import 'swap_asset_icon.dart';
import 'swap_status_page_content.dart';
import 'swap_progress_explorer_footer.dart';
import '../../../core/l10n/l10n.dart';

/// Desktop Pay activity status for Figma nodes 6245:109737 / 6245:110194 and
/// their dark variants. The Activity pane host already provides the toolbar
/// reserve and 16px top inset. In-progress cards grow with their timeline;
/// terminal cards retain the original 396x549 reference geometry.
class PayActivityStatusContent extends StatelessWidget {
  const PayActivityStatusContent({
    required this.status,
    required this.amountAsset,
    required this.amountText,
    required this.amountFiatText,
    required this.recipientAddress,
    required this.onShowFullAddress,
    this.recipientContact,
    this.onOpenExplorer,
    this.progressPresentation,
    this.activeTab = SwapStatusTab.progress,
    this.onTabChanged,
    this.flowConnector,
    super.key,
  });

  final PayActivityStatusPresentation status;
  final SwapAsset amountAsset;
  final String amountText;
  final String amountFiatText;
  final String recipientAddress;
  final AddressBookContact? recipientContact;
  final VoidCallback onShowFullAddress;
  final VoidCallback? onOpenExplorer;
  final SwapActivityStatusPresentation? progressPresentation;
  final SwapStatusTab activeTab;
  final ValueChanged<SwapStatusTab>? onTabChanged;

  /// Optional replacement for the amount-to-recipient arrow.
  final Widget? flowConnector;

  static const Size contentSize = Size(396, 549);
  static const double reviewInfoHeight = 204;
  static const double detailCardHeight = 257;

  int get _outcomeDetailRowCount => switch (status.phase) {
    PayActivityStatusPhase.failed =>
      1 + (status.refundAddress?.isNotEmpty == true ? 1 : 0),
    PayActivityStatusPhase.refunded => [
      status.refundedAmountText,
      status.refundAddress,
      status.refundFeeText,
    ].where((value) => value != null && value.isNotEmpty).length,
    PayActivityStatusPhase.completed when status.unusedAmountText != null => 3,
    _ => 2,
  };

  double get _extraDetailHeight => _outcomeDetailRowCount > 2
      ? (_outcomeDetailRowCount - 2) * ReviewListRow.height
      : 0;

  @override
  Widget build(BuildContext context) {
    final progress = progressPresentation;
    final showTabs = progress?.showTabs ?? false;
    // Minimum height: mixed Latin and CJK lines run slightly taller.
    return ConstrainedBox(
      key: const ValueKey('pay_activity_status_content'),
      constraints: BoxConstraints(
        minWidth: contentSize.width,
        maxWidth: contentSize.width,
        minHeight: showTabs ? 0 : contentSize.height + _extraDetailHeight,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            status.title(context.l10n),
            key: const ValueKey('pay_activity_status_title'),
            textAlign: TextAlign.center,
            style: AppTypography.bodyLarge.copyWith(
              color: context.colors.text.accent,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: AppSpacing.base),
          _reviewInfo(context),
          const SizedBox(height: AppSpacing.base),
          if (showTabs && progress != null) ...[
            SwapStatusTabs(
              activeTab: activeTab,
              progressLabel: context.l10n.commonPaymentProgress,
              onChanged: onTabChanged,
            ),
            const SizedBox(height: AppSpacing.sm),
            if (activeTab == SwapStatusTab.progress)
              ReviewWrapCard(
                key: const ValueKey('pay_status_progress_card'),
                padding: progress.explorerUri == null && !progress.confidential
                    ? kReviewWrapCardPadding
                    : kReviewWrapCardPadding.copyWith(bottom: AppSpacing.sm),
                children: [
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SwapAnimatedProgressRoute(
                        steps: progress.steps,
                        progressIndex: progress.progressIndex,
                        badgeKind: progress.badgeKind,
                      ),
                      if (progress.explorerUri case final uri?)
                        SwapProgressExplorerFooter(uri: uri)
                      else if (progress.confidential)
                        const SwapProgressConfidentialNote(payment: true),
                    ],
                  ),
                ],
              )
            else
              _detailCard(context),
          ] else
            _detailCard(context),
        ],
      ),
    );
  }

  Widget _reviewInfo(BuildContext context) {
    final contact = recipientContact;
    final compactRecipient = truncatedAddress(recipientAddress);

    return ConstrainedBox(
      key: const ValueKey('pay_status_review_info'),
      constraints: const BoxConstraints(minHeight: reviewInfoHeight),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
        child: ReviewInfoFlow(
          connector: flowConnector,
          rows: [
            ReviewInfoRow(
              key: const ValueKey('pay_status_amount_row'),
              label: payActivityStatusAmountLabel(context.l10n, status.phase),
              value: amountText,
              leading: SwapAssetIcon(
                asset: amountAsset,
                size: 32,
                showChainBadge: true,
              ),
              bottomLeftText: amountFiatText,
            ),
            ReviewInfoRow(
              key: const ValueKey('pay_status_recipient_row'),
              label: context.l10n.commonTo,
              value: contact?.label ?? compactRecipient,
              leading: contact == null
                  ? const ReviewInfoIconCircle(iconName: AppIcons.wallet)
                  : AppProfilePicture(
                      profilePictureId: contact.profilePictureId,
                      size: AppProfilePictureSize.large,
                    ),
              bottomLeftText: contact == null
                  ? context.l10n.swapPayStatusNewAddress
                  : compactRecipient,
              trailingActionLabel: context.l10n.commonShowFullAddress,
              trailingActionKey: const ValueKey('pay_status_show_full_address'),
              onTrailingAction: onShowFullAddress,
            ),
          ],
        ),
      ),
    );
  }

  Widget _detailCard(BuildContext context) {
    final colors = context.colors;
    final (statusColor, statusIcon) = switch (status.phase) {
      PayActivityStatusPhase.completed => (
        colors.text.positiveStrong,
        AppIcons.checkCircle,
      ),
      PayActivityStatusPhase.refunded => (
        colors.text.positiveStrong,
        AppIcons.uturnUp,
      ),
      PayActivityStatusPhase.failed => (
        colors.text.destructive,
        AppIcons.warning,
      ),
      PayActivityStatusPhase.inProgress => (
        colors.text.secondary,
        AppIcons.loader,
      ),
    };
    final animationsDisabled =
        MediaQuery.maybeOf(context)?.disableAnimations ?? false;

    return SizedBox(
      key: const ValueKey('pay_status_detail_card'),
      height: detailCardHeight + _extraDetailHeight,
      child: ReviewWrapCard(
        children: [
          TickerMode(
            enabled: !animationsDisabled,
            child: ReviewListRow(
              key: const ValueKey('pay_status_status_row'),
              label: context.l10n.swapStatusRowLabel,
              value: status.statusLabel(context.l10n),
              valueColor: statusColor,
              leadingIconName: statusIcon,
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ReviewListRow(
                label: context.l10n.commonTimestamp,
                value: status.timestampText,
              ),
              ReviewListRow(
                label: context.l10n.commonTxId,
                value: status.txIdText,
                trailingIconName: onOpenExplorer == null
                    ? null
                    : AppIcons.arrowTopRight,
                trailingIconColor: colors.icon.muted,
                // Without an explorer link the row copies the Tx ID instead.
                copyText: onOpenExplorer == null ? status.txIdCopyText : null,
                onPressed: onOpenExplorer,
              ),
            ],
          ),
          const ReviewWrapDivider(),
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (status.phase == PayActivityStatusPhase.failed)
                ReviewListRow(
                  label: context.l10n.swapPayStatusSourceAmount,
                  value: status.convertedFromText,
                ),
              if (status.phase == PayActivityStatusPhase.refunded &&
                  status.refundedAmountText?.isNotEmpty == true)
                ReviewListRow(
                  label: context.l10n.commonRefundedAmount,
                  value: status.refundedAmountText!,
                ),
              if ((status.phase == PayActivityStatusPhase.failed ||
                      status.phase == PayActivityStatusPhase.refunded) &&
                  status.refundAddress?.isNotEmpty == true)
                ReviewListRow(
                  label: context.l10n.commonRefundTo,
                  value: truncatedAddress(status.refundAddress!),
                  copyText: status.refundAddress,
                  scaleValueToFit: true,
                ),
              if (status.phase == PayActivityStatusPhase.refunded &&
                  status.refundFeeText?.isNotEmpty == true)
                ReviewListRow(
                  label: context.l10n.commonRefundFee,
                  value: status.refundFeeText!,
                ),
              if (status.phase == PayActivityStatusPhase.inProgress ||
                  status.phase == PayActivityStatusPhase.completed) ...[
                ReviewListRow(
                  label: context.l10n.swapPayStatusConvertedFrom,
                  value: status.convertedFromText,
                  trailingIconName: AppIcons.shieldKeyhole,
                ),
                if (status.phase == PayActivityStatusPhase.completed &&
                    status.unusedAmountText != null)
                  ReviewListRow(
                    label: context.l10n.swapActivityUnusedAsset(
                      SwapAsset.zec.symbol,
                    ),
                    value: status.unusedAmountText!,
                    trailingIconName: status.unusedReturning
                        ? AppIcons.time
                        : AppIcons.help,
                    trailingIconColor: colors.text.secondary,
                    trailingIconTooltip: status.unusedReturning
                        ? context.l10n.swapActivityUnusedPendingTooltip
                        : context.l10n.swapActivityUnusedTooltip,
                  ),
                ReviewListRow(
                  label: context.l10n.txFeeInfoTitle,
                  value: status.transactionFeeText,
                  trailingIconName: AppIcons.help,
                  trailingIconColor: colors.text.secondary,
                  trailingIconTooltip: context.l10n.txFeeHelpTooltip,
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}
