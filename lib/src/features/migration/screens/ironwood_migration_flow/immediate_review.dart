part of '../ironwood_migration_flow_screen.dart';

/// The review of a move that happens in one step, whichever pool it leaves.
class _ImmediateReviewLayout extends StatelessWidget {
  const _ImmediateReviewLayout({
    required this.amount,
    required this.fee,
    required this.completion,
    required this.tradeoff,
    required this.message,
    required this.backLabel,
    required this.onBack,
    required this.confirmKey,
    required this.confirmLabel,
    required this.warns,
    required this.busy,
    required this.onConfirm,
    this.signingTime,
    this.tradeoffTitle,
    this.tradeoffNote = '',
  });

  final String amount;
  final String fee;
  final String completion;

  /// How long the hardware wallet takes, when that is worth a row.
  final String? signingTime;

  /// What the move gives away, if anything. The highlighted words stand out in it.
  final String? tradeoffTitle;
  final String? tradeoff;

  /// Follows [tradeoff], on a line of its own.
  final String tradeoffNote;

  /// Why it cannot go on, under the cards.
  final String? message;

  /// Null leaves the button as the only way on.
  final String? backLabel;
  final VoidCallback? onBack;
  final Key confirmKey;
  final String confirmLabel;

  /// Whether the button warns, as when there is a more private way.
  final bool warns;
  final bool busy;
  final VoidCallback? onConfirm;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final tradeoffTitle = this.tradeoffTitle;
    final tradeoff = this.tradeoff;
    final message = this.message;
    final backLabel = this.backLabel;
    final signingTime = this.signingTime;
    return SizedBox(
      width: 420,
      height: 656,
      child: Stack(
        children: [
          Positioned(
            left: 12,
            top: 96,
            width: 396,
            child: Column(
              children: [
                Text(
                  context.l10n.migrationImmediateReviewTitle,
                  textAlign: TextAlign.center,
                  style: AppTypography.headlineSmall.copyWith(
                    color: colors.text.accent,
                  ),
                ),
                const SizedBox(height: 24),
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.background.ground,
                    borderRadius: BorderRadius.circular(24),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 24,
                    ),
                    child: Column(
                      children: [
                        _ImmediateReviewRow(
                          label: context.l10n.commonAmount,
                          value: amount,
                        ),
                        const SizedBox(height: 8),
                        _ImmediateReviewRow(
                          label: context.l10n.migrationImmediateFees,
                          value: fee,
                        ),
                        const SizedBox(height: 8),
                        _ImmediateReviewRow(
                          label: context.l10n.migrationImmediateTransactionTime,
                          value: completion,
                        ),
                        if (signingTime != null) ...[
                          const SizedBox(height: 8),
                          _ImmediateReviewRow(
                            label: context.l10n.sendReviewSigningTime,
                            value: signingTime,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                if (tradeoff != null) ...[
                  const SizedBox(height: 16),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: colors.background.inverse,
                      borderRadius: BorderRadius.circular(24),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 22, 16, 22),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          AppIcon(
                            AppIcons.transparentBalance,
                            size: 20,
                            color: colors.text.inverse,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (tradeoffTitle != null) ...[
                                  Text(
                                    tradeoffTitle,
                                    style: AppTypography.bodyMediumStrong
                                        .copyWith(color: colors.text.inverse),
                                  ),
                                  const SizedBox(height: 8),
                                ],
                                Text.rich(
                                  TextSpan(
                                    children: [
                                      ..._tradeoffSpans(context, tradeoff),
                                      TextSpan(text: tradeoffNote),
                                    ],
                                  ),
                                  style: AppTypography.bodyMedium.copyWith(
                                    color: colors.text.inverse,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
                if (message != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    message,
                    textAlign: TextAlign.center,
                    style: AppTypography.bodySmall.copyWith(
                      color: colors.text.destructive,
                    ),
                  ),
                ],
              ],
            ),
          ),
          Positioned(
            left: 95,
            top: 540,
            width: 230,
            child: Column(
              children: [
                if (backLabel == null)
                  const SizedBox(height: 44)
                else
                  AppButton(
                    onPressed: onBack,
                    variant: AppButtonVariant.ghost,
                    height: 44,
                    minWidth: 230,
                    expand: true,
                    leading: const AppIcon(AppIcons.chevronBackward, size: 18),
                    child: Text(backLabel),
                  ),
                const SizedBox(height: 12),
                AppButton(
                  key: confirmKey,
                  onPressed: onConfirm,
                  variant: warns
                      ? AppButtonVariant.destructive
                      : AppButtonVariant.primary,
                  height: 44,
                  minWidth: 230,
                  expand: true,
                  leading: busy
                      ? AppIcon(
                          AppIcons.loader,
                          size: 18,
                          semanticLabel: context
                              .l10n
                              .migrationImmediateAuthorisingSemantics,
                        )
                      : warns
                      ? const AppIcon(AppIcons.warning, size: 18)
                      : null,
                  child: Text(confirmLabel),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ImmediateReviewRow extends StatelessWidget {
  const _ImmediateReviewRow({
    required this.label,
    required this.value,
    super.key,
  });

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 24,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: AppTypography.labelLarge.copyWith(
              color: context.colors.text.secondary,
            ),
          ),
          Text(
            value,
            style: AppTypography.labelLarge.copyWith(
              color: context.colors.text.accent,
            ),
          ),
        ],
      ),
    );
  }
}

/// The desktop design tints the sentence's closing period with the highlight.
List<InlineSpan> _tradeoffSpans(BuildContext context, String body) {
  final highlight = context.l10n.migrationImmediateTradeoffHighlight;
  final end = body.indexOf(highlight) + highlight.length;
  final emphasized =
      end > highlight.length - 1 &&
          end < body.length &&
          '.。'.contains(body[end])
      ? '$highlight${body[end]}'
      : highlight;
  return emphasisSpans(body, [
    emphasized,
  ], TextStyle(color: migrationTradeoffHighlight(context)));
}
