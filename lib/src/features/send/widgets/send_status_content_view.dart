import 'package:flutter/widgets.dart';

import '../../../core/widgets/hybrid_encryption_indicator.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/primitives.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/receipt_loading_skeleton.dart';
import '../../../core/widgets/review_list_row.dart';
import '../../../core/widgets/review_wrap_card.dart';
import 'send_review_layout.dart';
import '../../../core/l10n/l10n.dart';

/// Display phase of a submitted send on the redesigned status screens.
enum SendStatusPhase { inProgress, completed, failed }

/// Presentational content view for the three send status screens
/// (in progress / sent successfully / send failed).
///
/// Shares the review layout shell and swaps the phase-dependent pieces:
/// * title and Status row (loader / check-circle / cancel icon + color),
/// * connector glyph — arrow-down normally, uturn-up on failed,
/// * failed extras — strikethrough on the recipient headline and the wrap
///   card pinned to the dark `#1b1f1f` surface in BOTH themes.
///
/// Navigation uses the page-toolbar back button. A retained signed batch
/// can supply a Retry action without changing ordinary terminal receipts.
class SendStatusContentView extends StatelessWidget {
  const SendStatusContentView({
    required this.phase,
    required this.amountText,
    required this.recipient,
    required this.timestampText,
    required this.txIdText,
    required this.feeText,
    this.hybridEncryption = false,
    this.isShieldedRecipient = true,
    this.recipientAddressType,
    this.fiatText,
    this.feeLabel,
    this.feeHelpText,
    this.memoText,
    this.memoExpanded = false,
    this.memoLoading = false,
    this.noticeText,
    this.titleOverride,
    this.recipientRow,
    this.onShowFullAddress,
    this.onExpandMemo,
    this.onOpenExplorer,
    this.onRetry,
    this.onFeeHelp,
    super.key,
  }) : assert(recipient != null || recipientRow != null);

  final SendStatusPhase phase;

  /// Formatted send amount ("123.12 ZEC").
  final String amountText;

  final SendReviewRecipient? recipient;

  final bool hybridEncryption;

  /// Pool badge for raw-address recipients.
  final bool isShieldedRecipient;

  /// Full protocol address type from validation when available.
  final String? recipientAddressType;

  /// Formatted timestamp ("25 May, 13:30").
  final String timestampText;

  /// Transaction id (display-truncated by the row when long). The Tx ID row
  /// is omitted when null — no txid exists until the broadcast returns.
  final String? txIdText;

  /// Formatted fee ("0.012 ZEC").
  final String feeText;

  /// Optional fiat sub-label under the amount; hidden when null.
  final String? fiatText;

  /// Optional memo; the Message row is omitted when null.
  final String? feeLabel;
  final String? feeHelpText;
  final String? memoText;

  /// Whether the Message row shows the full memo (see [ReviewMemoRows]).
  final bool memoExpanded;

  /// Reserves the collapsed message row until the detail read completes.
  final bool memoLoading;

  /// Optional status detail under the wrap card — the partial/offline
  /// broadcast guidance or the failure reason. Hidden when null.
  final String? noticeText;

  /// Flow-specific title. Null keeps the standard Send status copy.
  final String? titleOverride;

  /// Flow-specific recipient presentation. Null keeps the standard Send row.
  final Widget? recipientRow;

  final VoidCallback? onShowFullAddress;
  final VoidCallback? onExpandMemo;
  final VoidCallback? onOpenExplorer;

  /// Reuses the signed transaction after Rust retained a retryable failure.
  final VoidCallback? onRetry;
  final VoidCallback? onFeeHelp;

  bool get _failed => phase == SendStatusPhase.failed;

  @override
  Widget build(BuildContext context) {
    return SendReviewContentColumn(
      title:
          titleOverride ??
          switch (phase) {
            SendStatusPhase.inProgress =>
              context.l10n.sendStatusTitleInProgress,
            SendStatusPhase.completed => context.l10n.commonSentSuccessfully,
            SendStatusPhase.failed => context.l10n.commonSendFailed,
          },
      children: [
        SendReviewInfoSection(
          amountText: amountText,
          fiatText: fiatText,
          recipient: recipient,
          isShieldedRecipient: isShieldedRecipient,
          recipientAddressType: recipientAddressType,
          connectorIconName: _failed ? AppIcons.uturnUp : AppIcons.arrowDown,
          recipientStruckThrough: _failed,
          recipientRow: recipientRow,
          onShowFullAddress: onShowFullAddress,
        ),
        if (hybridEncryption)
          HybridEncryptionIndicator.forRecipient(recipient?.address),
        _statusCard(),
        if (noticeText != null)
          Builder(
            builder: (context) => Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
              child: Text(
                noticeText!,
                textAlign: TextAlign.center,
                style: AppTypography.bodyMedium.copyWith(
                  color: context.colors.text.secondary,
                ),
              ),
            ),
          ),
        if (onRetry != null)
          Center(
            child: AppButton(
              onPressed: onRetry,
              child: Text(context.l10n.commonRetry),
            ),
          ),
      ],
    );
  }

  Widget _statusCard() {
    final card = Builder(
      builder: (context) {
        final colors = context.colors;
        final (statusValue, statusIconName, statusColor) = switch (phase) {
          SendStatusPhase.inProgress => (
            context.l10n.commonInProgress,
            AppIcons.loader,
            colors.text.secondary,
          ),
          SendStatusPhase.completed => (
            context.l10n.commonCompleted,
            AppIcons.checkCircle,
            colors.text.positiveStrong,
          ),
          SendStatusPhase.failed => (
            context.l10n.commonFailed,
            AppIcons.cancel,
            colors.text.destructive,
          ),
        };

        return ReviewWrapCard(
          surfaceColor: _failed ? Primitives.p50Dark : null,
          children: [
            ReviewListRow(
              label: context.l10n.sendStatusRowStatus,
              value: statusValue,
              labelColor: _failed ? colors.text.destructive : null,
              valueColor: statusColor,
              leadingIconName: statusIconName,
            ),
            // Detail rows stack with no gap (one group); the card's 16px gap
            // applies between groups only.
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (memoLoading)
                  const ReceiptMemoSkeleton()
                else if (memoText != null)
                  ReviewMemoRows(
                    memoText: memoText!,
                    expanded: memoExpanded,
                    onToggle: onExpandMemo,
                  ),
                ReviewListRow(
                  label: context.l10n.commonTimestamp,
                  value: timestampText,
                ),
                if (txIdText != null)
                  ReviewListRow(
                    label: context.l10n.commonTxId,
                    value: txIdText!,
                    trailingIconName: AppIcons.arrowTopRight,
                    onPressed: onOpenExplorer,
                  ),
              ],
            ),
            const ReviewWrapDivider(),
            ReviewListRow(
              label: feeLabel ?? context.l10n.txFeeInfoTitle,
              value: feeText,
              trailingIconName: AppIcons.help,
              trailingIconColor: colors.text.secondary,
              trailingIconTooltip: feeHelpText ?? context.l10n.txFeeHelpTooltip,
              onPressed: onFeeHelp,
            ),
          ],
        );
      },
    );

    if (!_failed) return card;
    // The failed card keeps the dark #1b1f1f surface in BOTH themes (Figma
    // resolves foreground/neutral/ground to the dark value on this screen).
    // Scoping the dark theme over the card resolves every row, icon, and
    // divider token to its dark value — including the #4d5252 divider that
    // explicit per-row color props could not reach.
    return AppTheme(data: AppThemeData.dark, child: card);
  }
}
