part of 'mobile_ironwood_migration_flow_screen.dart';

bool _keystoneTwoRoundPlanSupported(
  rust_sync.OrchardMigrationPrivatePlan plan,
) {
  return plan.signingBatchLimit > 0;
}

String _mobilePrivateMigrationStartErrorMessage(
  AppLocalizations l10n,
  Object error,
) {
  final upgradeHold = networkUpgradeHoldMessage(l10n, error);
  if (upgradeHold != null) return upgradeHold;
  final message = error.toString().toLowerCase();
  if (message.contains('mnemonic')) {
    return l10n.homeShieldErrorSeedUnavailable;
  }
  if (message.contains('secret storage') ||
      message.contains('unlocked session')) {
    return l10n.migrationErrorUnlockBeforeStart;
  }
  if (message.contains('sync')) {
    return l10n.migrationErrorWaitForSync;
  }
  if (message.contains('broadcast') || message.contains('sendtransaction')) {
    return l10n.migrationErrorBroadcast;
  }
  return l10n.migrationErrorStart;
}

/// The review of a move that happens in one step, whichever pool it leaves.
class _MobileImmediateReviewLayout extends StatelessWidget {
  const _MobileImmediateReviewLayout({
    required this.amount,
    required this.fee,
    required this.completion,
    required this.tradeoffTitle,
    required this.tradeoff,
    required this.message,
    required this.backLabel,
    required this.onBack,
    required this.confirmKey,
    required this.confirmLabel,
    required this.busy,
    required this.onConfirm,
    this.warns = true,
    this.tradeoffNote,
  });

  final String amount;
  final String fee;
  final String completion;

  /// What the move gives away. The highlighted words stand out in it.
  final String tradeoffTitle;
  final String tradeoff;

  /// Follows [tradeoff].
  final String? tradeoffNote;

  /// Why it cannot go on, above the button.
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
    final l10n = context.l10n;
    final colors = context.colors;
    final message = this.message;
    final backLabel = this.backLabel;
    final tradeoffNote = this.tradeoffNote;
    return _MobileMigrationReviewScaffold(
      onBack: onBack,
      bottom: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (backLabel != null) ...[
            AppButton(
              variant: AppButtonVariant.secondary,
              expand: true,
              height: 50,
              onPressed: onBack,
              leading: const AppIcon(AppIcons.chevronBackward, size: 20),
              child: Text(backLabel),
            ),
            const SizedBox(height: AppSpacing.s),
          ],
          if (message != null) ...[
            Text(
              message,
              textAlign: TextAlign.center,
              style: AppTypography.bodyMedium.copyWith(
                color: colors.text.destructive,
              ),
            ),
            const SizedBox(height: AppSpacing.s),
          ],
          AppButton(
            key: confirmKey,
            variant: warns
                ? AppButtonVariant.destructive
                : AppButtonVariant.primary,
            expand: true,
            height: 50,
            onPressed: onConfirm,
            leading: busy
                ? const AppIcon(AppIcons.loader, size: 20)
                : warns
                ? const AppIcon(AppIcons.warning, size: 20)
                : null,
            child: Text(confirmLabel),
          ),
        ],
      ),
      child: Column(
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 160),
            child: _MobileReviewCard(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.sm,
                vertical: AppSpacing.md,
              ),
              child: Column(
                children: [
                  _ReviewRow(
                    label: l10n.commonAmount,
                    value: amount,
                    height: 32,
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  _ReviewRow(
                    label: l10n.migrationImmediateFees,
                    value: fee,
                    height: 32,
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  _ReviewRow(
                    label: l10n.migrationReviewCompleteIn,
                    value: completion,
                    height: 32,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          ConstrainedBox(
            key: const ValueKey('mobile_ironwood_fast_privacy_card'),
            constraints: BoxConstraints(
              minHeight: tradeoffNote == null ? 0 : 189,
            ),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: colors.background.inverse,
                borderRadius: BorderRadius.circular(24),
                border: Border.all(
                  color: colors.border.inverseOpacity,
                  width: 1.5,
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.sm,
                  vertical: AppSpacing.base,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AppIcon(
                      AppIcons.transparentBalance,
                      key: const ValueKey('mobile_ironwood_fast_privacy_icon'),
                      size: 20,
                      color: colors.text.inverse,
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            tradeoffTitle,
                            style: AppTypography.bodyMedium.copyWith(
                              color: colors.text.inverse,
                              fontWeight: FontWeight.w600,
                              height: 16 / 14,
                              letterSpacing: -0.06,
                            ),
                          ),
                          const SizedBox(height: AppSpacing.xs),
                          Text.rich(
                            TextSpan(
                              children: [
                                ...emphasisSpans(
                                  tradeoff,
                                  [l10n.migrationImmediateTradeoffHighlight],
                                  TextStyle(
                                    color: migrationTradeoffHighlight(context),
                                  ),
                                ),
                                if (tradeoffNote != null) ...[
                                  const TextSpan(text: ' '),
                                  TextSpan(
                                    text: tradeoffNote,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            // On the span it would drop the language's font.
                            style: AppTypography.bodyMedium.copyWith(
                              color: colors.text.inverse,
                              fontSize: 15.5,
                              height: 21 / 14,
                              letterSpacing: -0.21,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A one-step move that is out, for a crossing without a scene.
class _MobileImmediateSubmittedPage extends StatelessWidget {
  const _MobileImmediateSubmittedPage({
    required this.amount,
    required this.onDone,
  });

  final String amount;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return _MigrationPreviewPage(
      navTitle: context.l10n.migrationMobileFastTitle,
      showBackButton: false,
      bottom: AppButton(
        key: const ValueKey('mobile_ironwood_immediate_done_button'),
        expand: true,
        constrainContent: true,
        height: 50,
        onPressed: onDone,
        child: Text(context.l10n.commonDone),
      ),
      child: Center(
        child: SizedBox(
          key: const ValueKey('mobile_ironwood_immediate_submitted'),
          width: 320,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AppIcon(
                AppIcons.checkCircle,
                size: 40,
                color: colors.icon.success,
              ),
              const SizedBox(height: AppSpacing.base),
              Text(
                context.l10n.migrationMobileFastSubmittedTitle,
                textAlign: TextAlign.center,
                style: AppTypography.headlineSmall.copyWith(
                  color: colors.text.accent,
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                context.l10n.migrationMobileFastSubmittedBody(amount),
                textAlign: TextAlign.center,
                style: AppTypography.bodyMedium.copyWith(
                  color: colors.text.primary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
