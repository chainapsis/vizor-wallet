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
  if (error is SignerCapabilityException) return error.text(l10n);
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

String _mobileImmediateMigrationStartErrorMessage(
  AppLocalizations l10n,
  Object error,
) {
  if (error is SignerCapabilityException) return error.text(l10n);
  if (error is VaultMigrationCancelFailed) {
    return l10n.migrationKeystoneCancelFailed;
  }
  final message = error.toString().toLowerCase();
  if (message.contains('plan changed')) {
    return l10n.migrationErrorPlanChanged;
  }
  return _mobilePrivateMigrationStartErrorMessage(l10n, error);
}

String _mobileImmediateMigratedAmountText(
  rust_sync.OrchardMigrationImmediatePlan plan, {
  required bool privacyModeEnabled,
}) {
  final amount = ZecAmount.fromZatoshi(
    plan.migratedZatoshi,
  ).pretty(minFractionDigits: 2, maxFractionDigits: 2).amountText;
  return '${hideIfPrivacyMode(amount, privacyModeEnabled: privacyModeEnabled)} ZEC'; // l10n-ignore: amount format
}

String _mobileImmediateFeeText(rust_sync.OrchardMigrationImmediatePlan plan) {
  return '${ZecAmount.fromZatoshi(plan.feeZatoshi).balance.amountText} ZEC'; // l10n-ignore: amount format
}

class _MobileMigrationFastReview extends ConsumerStatefulWidget {
  const _MobileMigrationFastReview({
    required this.data,
    required this.privacyModeEnabled,
    required this.previewPlan,
  });

  final IronwoodMigrationFlowData data;
  final bool privacyModeEnabled;
  final rust_sync.OrchardMigrationImmediatePlan? previewPlan;

  @override
  ConsumerState<_MobileMigrationFastReview> createState() =>
      _MobileMigrationFastReviewState();
}

class _MobileMigrationFastReviewState
    extends ConsumerState<_MobileMigrationFastReview> {
  bool _isBroadcasting = false;
  String? _broadcastError;
  rust_sync.OrchardMigrationImmediatePlan? _submittedPlan;

  /// Rust's English account of a broadcast that did not fully finish, shown
  /// behind a "Show details" button.
  String? _submittedMessage;

  /// Whether the network may not have received the transaction.
  bool _submittedUnconfirmed = false;
  String? _ledgerAccountUuid;
  rust_sync.OrchardMigrationImmediatePlan? _ledgerPlan;

  Future<void> _startImmediateMigration(
    rust_sync.OrchardMigrationImmediatePlan plan,
  ) async {
    if (_isBroadcasting) return;
    final origin = OrchardSettingsEntry.reviewAccount(context);
    setState(() {
      _isBroadcasting = true;
      _broadcastError = null;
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
        if (result != null) await _finishImmediateMigration(plan, result);
        return;
      }

      final result = await ref
          .read(ironwoodMigrationServiceProvider)
          .startSoftwareImmediateMigration(
            accountUuid: accountUuid,
            approvedPlan: plan,
          );
      await _finishImmediateMigration(plan, result);
    } catch (error) {
      if (!mounted) return;
      if (error.toString().toLowerCase().contains('plan changed')) {
        ref.invalidate(ironwoodMigrationImmediatePlanProvider);
      }
      setState(() {
        _broadcastError = _mobileImmediateMigrationStartErrorMessage(
          context.l10n,
          error,
        );
      });
    } finally {
      if (mounted) {
        setState(() {
          _isBroadcasting = false;
        });
      }
    }
  }

  Future<void> _finishImmediateMigration(
    rust_sync.OrchardMigrationImmediatePlan plan,
    rust_sync.IronwoodMigrationResult result,
  ) async {
    if (!mounted) return;
    try {
      await ref.read(syncProvider.notifier).refreshAfterSend();
    } catch (_) {
      // The broadcast is already durable. Home will continue normal sync
      // even when this best-effort immediate refresh cannot complete.
    }
    if (!mounted) return;

    // Home reads the migration CTA and the post-migration state, so both have
    // to be reconciled before this flow hands the user back to it.
    await _refreshPrivateMigrationDraftPresentation(ref);
    if (!mounted) return;

    // The notice words Rust's English account; the account itself goes to
    // the log and behind the notice's "Show details" button.
    final message = result.message?.trim() ?? '';
    logUntranslatedText(message);
    setState(() {
      _ledgerAccountUuid = null;
      _ledgerPlan = null;
      _submittedPlan = plan;
      _submittedMessage = message.isEmpty ? null : message;
      _submittedUnconfirmed = result.status == 'pending_broadcast';
    });
  }

  void _cancelLedgerMigration() {
    if (!mounted) return;
    setState(() {
      _ledgerAccountUuid = null;
      _ledgerPlan = null;
    });
  }

  void _retryPlanCalculation() {
    setState(() {
      _broadcastError = null;
    });
    if (OrchardSettingsEntry.reviewAccount(context) != null) {
      ref.invalidate(optionalOrchardMigrationProvider);
    }
    ref.invalidate(ironwoodMigrationImmediatePlanProvider);
  }

  void _openHome() => context.go('/home');

  @override
  Widget build(BuildContext context) {
    final origin = OrchardSettingsEntry.reviewAccount(context);
    final fromSettings = origin != null;
    final ledgerAccountUuid = _ledgerAccountUuid;
    final ledgerPlan = _ledgerPlan;
    final tipHeight = ref.watch(
      syncProvider.select((sync) => sync.asData?.value.chainTipHeight),
    );
    final blockTimes = ref.watch(blockSpacingProvider).fromTip(tipHeight ?? 0);

    final account = ref.watch(accountProvider).value?.activeAccount;
    final isLedgerAccount = account?.isLedger ?? false;
    final hidePrivateSuggestion =
        fromSettings || (account?.isVaultSigner ?? false);
    final submittedPlan = _submittedPlan;
    if (submittedPlan != null) {
      return _MobileIronwoodMigrationBackScope(
        onFallback: _openHome,
        pops: false,
        child: _MobileImmediateSubmittedPage(
          hasRemainder:
              !_submittedUnconfirmed &&
              ref.watch(optionalOrchardMigrationProvider).asData?.value != null,
          amount: _mobileImmediateMigratedAmountText(
            submittedPlan,
            privacyModeEnabled: widget.privacyModeEnabled,
          ),
          notice: _submittedMessage == null
              ? null
              : _submittedUnconfirmed
              ? context.l10n.migrationMobileFastSubmittedUnconfirmed
              : context.l10n.migrationMobileFastSubmittedNotTracked,
          details: _submittedMessage,
          onDone: _openHome,
        ),
      );
    }

    final planAsync = OrchardSettingsEntry.reviewPlan(
      ref,
      origin,
      widget.previewPlan != null
          ? AsyncValue<rust_sync.OrchardMigrationImmediatePlan?>.data(
              widget.previewPlan,
            )
          : ref.watch(ironwoodMigrationImmediatePlanProvider),
    );
    final plan = planAsync.asData?.value;
    final planUnavailable = planAsync.asData != null && plan == null;
    final ledgerSigning = ledgerAccountUuid != null && ledgerPlan != null;
    final canBroadcast = plan != null && !_isBroadcasting && !ledgerSigning;
    final l10n = context.l10n;
    final placeholderText = planUnavailable
        ? l10n.migrationMobileFastPlanUnavailable
        : l10n.commonCalculatingEllipsis;
    final privacyModeEnabled = widget.privacyModeEnabled;
    final migratedText = plan == null
        ? placeholderText
        : _mobileImmediateMigratedAmountText(
            plan,
            privacyModeEnabled: privacyModeEnabled,
          );
    final feeText = plan == null
        ? placeholderText
        : _mobileImmediateFeeText(plan);
    final privacyAmountText = plan == null
        ? '${hideIfPrivacyMode(widget.data.amountText, privacyModeEnabled: privacyModeEnabled)} ZEC' // l10n-ignore: amount format
        : _mobileImmediateMigratedAmountText(
            plan,
            privacyModeEnabled: privacyModeEnabled,
          );
    final leaveReview = _isBroadcasting || ledgerSigning
        ? null
        : () => fromSettings
              ? OrchardSettingsEntry.back(context)
              : context.go('/migration/options');
    final review = _MobileIronwoodMigrationBackScope(
      onFallback: leaveReview,
      child: _MobileImmediateReviewLayout(
        amount: migratedText,
        fee: feeText,
        completion: ironwoodImmediateMigrationCompletionEstimate(
          l10n,
          blockTimes,
        ),
        tradeoffTitle: l10n.migrationImmediateTradeoffTitle,
        tradeoff: l10n.migrationImmediateTradeoffBody(
          privacyAmountText,
          l10n.migrationImmediateTradeoffHighlight,
        ),
        tradeoffNote: fromSettings
            ? l10n.migrationImmediateOptional
            : hidePrivateSuggestion
            ? null
            : isLedgerAccount
            ? l10n.migrationMobileFastPrivacyLedger
            : l10n.migrationMobileFastPrivacyConsiderPrivate,
        planMessage: planAsync.hasError
            ? l10n.migrationMobileFastPlanError
            : planUnavailable
            ? l10n.migrationImmediateNoBalance
            : null,
        message: _broadcastError,
        backLabel: hidePrivateSuggestion || isLedgerAccount
            ? l10n.commonBack
            : l10n.migrationImmediateConsiderOther,
        onBack: leaveReview,
        extraAction: planAsync.hasError
            ? AppButton(
                key: const ValueKey(
                  'mobile_ironwood_immediate_retry_plan_button',
                ),
                variant: AppButtonVariant.ghost,
                expand: true,
                height: 50,
                onPressed: _isBroadcasting ? null : _retryPlanCalculation,
                child: Text(l10n.migrationImmediateRetryCalculation),
              )
            : null,
        confirmKey: const ValueKey(
          'mobile_ironwood_immediate_broadcast_button',
        ),
        confirmLabel: _isBroadcasting
            ? l10n.commonSending
            : l10n.commonContinueAnyway,
        busy: _isBroadcasting,
        onConfirm: canBroadcast ? () => _startImmediateMigration(plan) : null,
      ),
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        review,
        if (ledgerAccountUuid != null && ledgerPlan != null)
          LedgerImmediateMigrationSigningOverlay(
            accountUuid: ledgerAccountUuid,
            plan: ledgerPlan,
            mobile: true,
            onCancel: _cancelLedgerMigration,
            onComplete: (result) =>
                _finishImmediateMigration(ledgerPlan, result),
          ),
      ],
    );
  }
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
    this.planMessage,
    this.extraAction,
  });

  final String amount;
  final String fee;
  final String completion;

  /// What the move gives away. The highlighted words stand out in it.
  final String tradeoffTitle;
  final String tradeoff;

  /// Follows [tradeoff].
  final String? tradeoffNote;

  /// Why there is no plan, under the cards.
  final String? planMessage;

  /// How the move went wrong, above the button.
  final String? message;

  /// Null leaves the button as the only way on.
  final String? backLabel;
  final VoidCallback? onBack;
  final Widget? extraAction;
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
    final planMessage = this.planMessage;
    final tradeoffNote = this.tradeoffNote;
    final extraAction = this.extraAction;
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
          if (extraAction != null) ...[
            extraAction,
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
                    label: l10n.migrationImmediateTransactionTime,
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
          if (planMessage != null) ...[
            const SizedBox(height: AppSpacing.s),
            Text(
              planMessage,
              textAlign: TextAlign.center,
              style: AppTypography.bodyMedium.copyWith(
                color: colors.text.destructive,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// A one-step move that is out, whichever pool it left.
class _MobileImmediateSubmittedPage extends StatelessWidget {
  final bool hasRemainder;
  const _MobileImmediateSubmittedPage({
    required this.hasRemainder,
    required this.amount,
    required this.onDone,
    this.notice,
    this.details,
  });

  final String amount;

  /// What may still go wrong with it.
  final String? notice;

  /// Rust's own account of [notice].
  final String? details;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final notice = this.notice;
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
                hasRemainder
                    ? '${context.l10n.migrationMobileFastSubmittedBody(amount)}\n${context.l10n.migrationCompleteRemainder}'
                    : context.l10n.migrationMobileFastSubmittedBody(amount),
                textAlign: TextAlign.center,
                style: AppTypography.bodyMedium.copyWith(
                  color: colors.text.primary,
                ),
              ),
              if (notice != null) ...[
                const SizedBox(height: AppSpacing.sm),
                Text(
                  notice,
                  key: const ValueKey(
                    'mobile_ironwood_immediate_submitted_notice',
                  ),
                  textAlign: TextAlign.center,
                  style: AppTypography.bodyMedium.copyWith(
                    color: colors.text.warning,
                  ),
                ),
                ...untranslatedDetailsButton(details),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
