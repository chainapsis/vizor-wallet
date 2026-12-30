import 'package:flutter/widgets.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/review_info_row.dart';
import '../../../core/widgets/receipt_loading_skeleton.dart';
import '../../../core/widgets/review_list_row.dart';
import '../../../core/widgets/review_wrap_card.dart';
import '../../send/widgets/send_review_layout.dart';
import '../../../core/l10n/l10n.dart';
import '../vault_activity.dart';
import '../../../core/zcash/spendable_wait.dart';

/// Display status of a transparent-balance shielding transaction.
enum ShieldedReceiptStatus { inProgress, completed, failed }

/// Receipt for ordinary shielding and same-account vault transfers.
///
/// There is no dedicated Figma frame for this state yet, so this reuses the
/// send/receive receipt primitives: an Amount review row flowing into a
/// shielded-balance destination row, followed by the standard status detail
/// card.
class ShieldedReceiptView extends StatelessWidget {
  const ShieldedReceiptView({
    required this.amountText,
    required this.timestampText,
    required this.txIdText,
    this.vault,
    this.isConsolidation = false,
    this.consolidationInputCount,
    this.submissionUnknown = false,
    this.spendableWait,
    this.status = ShieldedReceiptStatus.completed,
    this.feeText,
    this.feeLabel,
    this.feeHelpText,
    this.memoText,
    this.memoExpanded = false,
    this.memoLoading = false,
    this.onExpandMemo,
    this.onTxIdPressed,
    this.onFeeHelpPressed,
    super.key,
  });

  final String amountText;
  final String timestampText;
  final String txIdText;
  final ShieldedReceiptStatus status;
  final VaultActivity? vault;
  final bool isConsolidation;
  final int? consolidationInputCount;
  final bool submissionUnknown;
  final ReceivedSpendableWait? spendableWait;
  final String? feeText;
  final String? feeLabel;
  final String? feeHelpText;
  final String? memoText;
  final bool memoExpanded;

  /// Reserves the collapsed message row until the detail read completes.
  final bool memoLoading;
  final VoidCallback? onExpandMemo;
  final VoidCallback? onTxIdPressed;
  final VoidCallback? onFeeHelpPressed;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final memo = memoText?.trim();
    final from = vault?.from ?? VaultBalance.transparent;
    final to = vault?.to ?? VaultBalance.shielded;
    final title = submissionUnknown
        ? l10n.activityConsolidationUnknown
        : isConsolidation
        ? switch (status) {
            ShieldedReceiptStatus.inProgress =>
              l10n.sendConsolidateStatusInProgress,
            ShieldedReceiptStatus.completed =>
              spendableWait != null
                  ? l10n.sendConsolidateStatusInProgress
                  : l10n.activityTitleConsolidated,
            ShieldedReceiptStatus.failed => l10n.sendConsolidateStatusFailed,
          }
        : vault?.title(
                l10n,
                failed: status == ShieldedReceiptStatus.failed,
                pending: status == ShieldedReceiptStatus.inProgress,
                receipt: true,
              ) ??
              switch (status) {
                ShieldedReceiptStatus.inProgress =>
                  l10n.activityTitleShieldingInProgress,
                ShieldedReceiptStatus.completed =>
                  l10n.commonShieldedSuccessfully,
                ShieldedReceiptStatus.failed =>
                  l10n.activityTitleShieldingFailed,
              };
    final (statusValue, statusIconName, statusColor) = switch (status) {
      ShieldedReceiptStatus.inProgress => (
        l10n.commonInProgress,
        AppIcons.loader,
        colors.text.secondary,
      ),
      ShieldedReceiptStatus.completed when spendableWait != null => (
        availableInLabel(l10n, spendableWait!.wait),
        AppIcons.time,
        colors.text.accent,
      ),
      ShieldedReceiptStatus.completed => (
        l10n.commonCompleted,
        AppIcons.checkCircle,
        colors.text.positiveStrong,
      ),
      ShieldedReceiptStatus.failed => (
        l10n.commonFailed,
        AppIcons.cancel,
        colors.text.destructive,
      ),
    };

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          title,
          textAlign: TextAlign.center,
          style: AppTypography.bodyLarge.copyWith(
            color: colors.text.accent,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: AppSpacing.base),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
          child: ReviewInfoFlow(
            connectorColor: colors.text.secondary,
            rows: [
              ReviewInfoRow(
                label: l10n.commonAmount,
                value: amountText,
                leading: ClipOval(
                  child: Image.asset(
                    'assets/icons/desktop/network_zec.png',
                    width: AppAssetSize.size,
                    height: AppAssetSize.size,
                    fit: BoxFit.cover,
                  ),
                ),
                bottomLeftIconName: isConsolidation ? null : from.icon,
                bottomLeftIconColor: from == VaultBalance.transparent
                    ? null
                    : colors.text.brandCrimson,
                bottomLeftText: isConsolidation ? null : from.fromLabel(l10n),
              ),
              ReviewInfoRow(
                label: l10n.commonTo,
                value: to.nameForReceipt(l10n),
                leading: ReviewInfoIconCircle(iconName: to.icon),
                bottomLeftIconName: to.icon,
                bottomLeftIconColor: to == VaultBalance.transparent
                    ? null
                    : colors.text.brandCrimson,
                bottomLeftText: to.pool(l10n),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.base),
        ReviewWrapCard(
          children: [
            ReviewListRow(
              label: l10n.activityReceiptStatus,
              value: submissionUnknown
                  ? l10n.activityConsolidationCheck
                  : statusValue,
              valueColor: statusColor,
              leadingIconName: statusIconName,
            ),
            Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (memoLoading)
                  const ReceiptMemoSkeleton()
                else if (memo != null && memo.isNotEmpty)
                  ReviewMemoRows(
                    memoText: memo,
                    expanded: memoExpanded,
                    onToggle: onExpandMemo,
                  ),
                if (isConsolidation &&
                    status != ShieldedReceiptStatus.failed &&
                    consolidationInputCount != null)
                  ReviewListRow(
                    label: status == ShieldedReceiptStatus.inProgress
                        ? l10n.sendConsolidateNu9Notes
                        : l10n.activityConsolidationInputs,
                    value: consolidationInputCount.toString(),
                  ),
                if (isConsolidation &&
                    status == ShieldedReceiptStatus.inProgress &&
                    !submissionUnknown)
                  ReviewListRow(
                    label: l10n.activityReceiptConfirmations,
                    value: l10n.activityReceiptConfirmationsProgress(
                      '0',
                      kNoteConsolidationConfirmations.toString(),
                    ),
                  ),
                if (status == ShieldedReceiptStatus.completed &&
                    spendableWait != null)
                  ReviewListRow(
                    label: l10n.activityReceiptConfirmations,
                    value: l10n.activityReceiptConfirmationsProgress(
                      spendableWait!.confirmations.toString(),
                      spendableWait!.requiredConfirmations.toString(),
                    ),
                  ),
                ReviewListRow(
                  label: l10n.commonTimestamp,
                  value: timestampText,
                ),
                ReviewListRow(
                  label: l10n.commonTxId,
                  value: txIdText,
                  trailingIconName: AppIcons.arrowTopRight,
                  onPressed: onTxIdPressed,
                ),
              ],
            ),
            if (feeText != null) ...[
              const ReviewWrapDivider(),
              ReviewListRow(
                label: feeLabel ?? l10n.txFeeInfoTitle,
                value: feeText!,
                trailingIconName: AppIcons.help,
                trailingIconColor: colors.text.secondary,
                trailingIconTooltip:
                    feeHelpText ?? context.l10n.txFeeHelpTooltip,
                onPressed: onFeeHelpPressed,
              ),
            ],
          ],
        ),
      ],
    );
  }
}
