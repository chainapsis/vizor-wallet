part of '../ironwood_migration_flow_screen.dart';

class _IronwoodMigrationImmediateReviewContent extends ConsumerStatefulWidget {
  const _IronwoodMigrationImmediateReviewContent({
    required this.data,
    this.previewPlan,
  });

  final IronwoodMigrationFlowData data;
  final rust_sync.OrchardMigrationImmediatePlan? previewPlan;

  @override
  ConsumerState<_IronwoodMigrationImmediateReviewContent> createState() =>
      _IronwoodMigrationImmediateReviewContentState();
}

class _IronwoodMigrationImmediateReviewContentState
    extends ConsumerState<_IronwoodMigrationImmediateReviewContent> {
  bool _isBroadcasting = false;
  String? _error;
  String? _ledgerAccountUuid;
  rust_sync.OrchardMigrationImmediatePlan? _ledgerPlan;

  void _retryPlan() {
    setState(() => _error = null);
    if (OrchardSettingsEntry.reviewAccount(context) != null) {
      ref.invalidate(optionalOrchardMigrationProvider);
    }
    ref.invalidate(ironwoodMigrationImmediatePlanProvider);
  }

  Future<void> _start(rust_sync.OrchardMigrationImmediatePlan plan) async {
    if (_isBroadcasting) return;
    final origin = OrchardSettingsEntry.reviewAccount(context);
    setState(() {
      _isBroadcasting = true;
      _error = null;
    });
    try {
      final accountState = await ref.read(accountProvider.future);
      final accountUuid = accountState.activeAccountUuid;
      if (accountUuid == null) {
        throw StateError('No active account is selected.');
      }
      if (!mounted) return;
      if (!OrchardSettingsEntry.canStart(ref, origin, accountUuid)) return;
      final refusal = ref.read(
        signerRefusalProvider((
          accountUuid,
          SignerCapability.ironwoodMigrationImmediate,
        )),
      );
      if (refusal != null) throw refusal;
      final activeAccount = accountState.activeAccount;
      if (activeAccount?.isLedger ?? false) {
        if (!mounted) return;
        setState(() {
          _ledgerAccountUuid = accountUuid;
          _ledgerPlan = plan;
        });
        return;
      }
      if (activeAccount?.isKeystone ?? false) {
        if (!mounted) return;
        if (origin != null) {
          await context.push<void>(
            '/migration/immediate/keystone/sign',
            extra: (account: origin, plan: plan),
          );
        } else {
          context.go('/migration/immediate/keystone/sign', extra: plan);
        }
        return;
      }
      if (activeAccount?.isVaultSigner ?? false) {
        final result = await runVaultImmediateMigration(
          ref,
          accountUuid: accountUuid,
          plan: plan,
        );
        if (result == null || !mounted) return;
        await _finishImmediateMigration();
        return;
      }
      await ref
          .read(ironwoodMigrationServiceProvider)
          .startSoftwareImmediateMigration(
            accountUuid: accountUuid,
            approvedPlan: plan,
          );
      if (!mounted) return;
      await _finishImmediateMigration();
    } catch (error) {
      if (!mounted) return;
      if (error.toString().toLowerCase().contains('plan changed')) {
        ref.invalidate(ironwoodMigrationImmediatePlanProvider);
      }
      setState(() {
        _error = _immediateMigrationStartErrorMessage(context.l10n, error);
      });
    } finally {
      if (mounted) setState(() => _isBroadcasting = false);
    }
  }

  Future<void> _completeLedgerMigration(rust_sync.IronwoodMigrationResult _) =>
      _finishImmediateMigration();

  Future<void> _finishImmediateMigration() async {
    try {
      await ref.read(syncProvider.notifier).refreshAfterSend();
    } catch (_) {
      // Broadcast completion is authoritative; regular sync will reconcile it.
    }
    if (!mounted) return;
    _invalidateIronwoodMigrationStatusState(ref);
    context.go('/home');
  }

  void _cancelLedgerMigration() {
    if (!mounted) return;
    setState(() {
      _ledgerAccountUuid = null;
      _ledgerPlan = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final origin = OrchardSettingsEntry.reviewAccount(context);
    final fromSettings = origin != null;
    final ledgerAccountUuid = _ledgerAccountUuid;
    final ledgerPlan = _ledgerPlan;
    if (ledgerAccountUuid != null && ledgerPlan != null) {
      return LedgerImmediateMigrationSigningOverlay(
        accountUuid: ledgerAccountUuid,
        plan: ledgerPlan,
        onCancel: _cancelLedgerMigration,
        onComplete: _completeLedgerMigration,
      );
    }

    final planAsync = OrchardSettingsEntry.reviewPlan(
      ref,
      origin,
      widget.previewPlan == null
          ? ref.watch(ironwoodMigrationImmediatePlanProvider)
          : AsyncValue<rust_sync.OrchardMigrationImmediatePlan?>.data(
              widget.previewPlan,
            ),
    );
    final plan = planAsync.asData?.value;
    final tipHeight = ref.watch(
      syncProvider.select((sync) => sync.asData?.value.chainTipHeight),
    );
    final blockTimes = ref.watch(blockSpacingProvider).fromTip(tipHeight ?? 0);
    final planFailed = planAsync.hasError;
    final planUnavailable = planAsync.asData != null && plan == null;
    final planLoading = planAsync.isLoading;
    final privacyModeEnabled = ref.watch(privacyModeProvider);
    final amount = plan != null
        ? '${_displayZecAmountCompact(plan.migratedZatoshi, privacyModeEnabled: privacyModeEnabled)} ZEC' // l10n-ignore: amount format
        : planLoading
        ? context.l10n.commonCalculatingEllipsis
        : context.l10n.migrationImmediateUnavailable;
    final fee = plan != null
        ? '~${_formatZecAmountCompact(plan.feeZatoshi)} ZEC' // l10n-ignore: amount format
        : planLoading
        ? context.l10n.commonCalculatingEllipsis
        : context.l10n.migrationImmediateUnavailable;
    final planMessage = planFailed
        ? context.l10n.migrationImmediatePlanFailed
        : planUnavailable
        ? context.l10n.migrationImmediateNoBalance
        : null;
    final displayedError = _error ?? planMessage;
    final account = ref.watch(accountProvider).value?.activeAccount;
    final isLedgerAccount = account?.isLedger ?? false;
    final hidePrivateSuggestion =
        fromSettings || (account?.isVaultSigner ?? false);

    return _ImmediateReviewLayout(
      key: const ValueKey('ironwood_migration_immediate_review_screen'),
      amount: amount,
      fee: fee,
      completion: ironwoodImmediateMigrationCompletionEstimate(
        context.l10n,
        blockTimes,
      ),
      tradeoffTitle: context.l10n.migrationImmediateTradeoffTitle,
      tradeoff: context.l10n.migrationImmediateTradeoffBody(
        amount,
        context.l10n.migrationImmediateTradeoffHighlight,
      ),
      tradeoffNote: fromSettings
          ? '\n${context.l10n.migrationImmediateOptional}'
          : hidePrivateSuggestion
          ? ''
          : isLedgerAccount
          ? context.l10n.migrationImmediateTradeoffLedger
          : context.l10n.migrationImmediateTradeoffPrivate,
      message: displayedError,
      backLabel: hidePrivateSuggestion || isLedgerAccount
          ? context.l10n.commonBack
          : context.l10n.migrationImmediateConsiderOther,
      onBack: _isBroadcasting
          ? null
          : () => fromSettings
                ? OrchardSettingsEntry.back(context)
                : context.go('/migration/options'),
      confirmKey: const ValueKey(
        'ironwood_migration_immediate_broadcast_button',
      ),
      confirmLabel: _isBroadcasting
          ? context.l10n.migrationImmediateAuthorising
          : planFailed
          ? context.l10n.migrationImmediateRetryCalculation
          : planLoading
          ? context.l10n.commonCalculatingEllipsis
          : planUnavailable
          ? context.l10n.migrationImmediateUnavailable
          : context.l10n.migrationImmediateAuthoriseAnyway,
      warns: !planFailed,
      busy: _isBroadcasting,
      onConfirm: _isBroadcasting
          ? null
          : planFailed
          ? _retryPlan
          : plan == null
          ? null
          : () => unawaited(_start(plan)),
    );
  }
}

/// The review of a move that happens in one step, whichever pool it leaves.
class _ImmediateReviewLayout extends StatelessWidget {
  const _ImmediateReviewLayout({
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
    required this.warns,
    required this.busy,
    required this.onConfirm,
    this.tradeoffNote = '',
    super.key,
  });

  final String amount;
  final String fee;
  final String completion;

  /// What the move gives away. The highlighted words stand out in it.
  final String tradeoffTitle;
  final String tradeoff;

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
    final message = this.message;
    final backLabel = this.backLabel;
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
                      ],
                    ),
                  ),
                ),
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
                              Text(
                                tradeoffTitle,
                                style: AppTypography.bodyMediumStrong.copyWith(
                                  color: colors.text.inverse,
                                ),
                              ),
                              const SizedBox(height: 8),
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

String _immediateMigrationStartErrorMessage(
  AppLocalizations l10n,
  Object error,
) {
  if (error is SignerCapabilityException) return error.text(l10n);
  if (error is VaultMigrationCancelFailed) {
    return l10n.migrationKeystoneCancelFailed;
  }
  final upgradeHold = networkUpgradeHoldMessage(l10n, error);
  if (upgradeHold != null) return upgradeHold;
  final message = error.toString().toLowerCase();
  if (message.contains('plan changed')) {
    return l10n.migrationErrorPlanChanged;
  }
  if (message.contains('mnemonic')) {
    return l10n.homeShieldErrorSeedUnavailable;
  }
  if (message.contains('keystone')) return l10n.migrationErrorKeystonePrepare;
  if (message.contains('sync')) {
    return l10n.migrationErrorWaitForSync;
  }
  return l10n.migrationErrorStart;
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
