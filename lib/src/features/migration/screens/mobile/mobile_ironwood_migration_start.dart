part of 'mobile_ironwood_migration_flow_screen.dart';

enum _MobileMigrationStartPhase { loading, keystoneReady, error }

enum _PrivateMigrationContinuationDestination {
  status,
  keystoneCombinedSigning,
  keystoneDenominationSigning,
}

bool _privatePlanUsesCombinedKeystoneSigning(
  rust_sync.OrchardMigrationPrivatePlan plan,
) => plan.denominationSplitStageCount > 0;

Future<void> _refreshPrivateMigrationDraftPresentation(WidgetRef ref) async {
  ref.invalidate(ironwoodMigrationRouteCtaProvider);
  ref.invalidate(ironwoodHomeMigrationCtaProvider);
  ref.invalidate(ironwoodPostMigrationStateProvider);
  try {
    await ref.read(ironwoodHomeMigrationCtaProvider.future);
  } catch (error) {
    // The durable draft is already saved. Let the destination screen reconcile
    // it rather than trapping the user on the option picker for a stale read.
    debugPrint('Failed to refresh private migration presentation: $error');
  }
}

Future<bool> _hasDurablePrivateMigrationRun(WidgetRef ref) async {
  ref.invalidate(ironwoodMigrationRouteCtaProvider);
  try {
    final cta = await ref.read(ironwoodMigrationRouteCtaProvider.future);
    return cta.status?.activeRunId != null;
  } catch (_) {
    return false;
  }
}

void _openPrivateMigrationDestination(
  BuildContext context,
  ({
    _PrivateMigrationContinuationDestination destination,
    MobileIronwoodMigrationKeystoneCombinedSignEntry? combinedEntry,
    MobileIronwoodMigrationKeystoneDenominationSignEntry? denominationEntry,
  })
  continuation,
  rust_sync.OrchardMigrationPrivatePlan plan,
) {
  switch (continuation.destination) {
    case _PrivateMigrationContinuationDestination.status:
      context.go(
        '/migration/private/status',
        extra: MobileIronwoodMigrationStatusEntry(approvedPlan: plan),
      );
      return;
    case _PrivateMigrationContinuationDestination.keystoneCombinedSigning:
      final entry = continuation.combinedEntry;
      if (entry == null) {
        throw StateError('Keystone signing request is unavailable.');
      }
      context.go('/migration/private/keystone/sign', extra: entry);
      return;
    case _PrivateMigrationContinuationDestination.keystoneDenominationSigning:
      final entry = continuation.denominationEntry;
      if (entry == null) {
        throw StateError(
          'Keystone preparation signing request is unavailable.',
        );
      }
      context.go(
        '/migration/private/keystone/denominations/sign',
        extra: entry,
      );
      return;
  }
}

Future<
  ({
    _PrivateMigrationContinuationDestination destination,
    MobileIronwoodMigrationKeystoneCombinedSignEntry? combinedEntry,
    MobileIronwoodMigrationKeystoneDenominationSignEntry? denominationEntry,
  })
>
_continuePrivateMigrationAfterNotificationGate(
  WidgetRef ref,
  rust_sync.OrchardMigrationPrivatePlan plan,
) async {
  final accountState = await ref.read(accountProvider.future);
  final accountUuid = accountState.activeAccountUuid;
  if (accountUuid == null) {
    throw StateError('No active account is selected.');
  }

  final activeAccount = accountState.activeAccount;
  if (activeAccount?.isLedger ?? false) {
    throw StateError('Private migration is not available for Ledger accounts.');
  }

  if (activeAccount?.isKeystone ?? false) {
    final service = ref.read(ironwoodMigrationServiceProvider);
    if (!_privatePlanUsesCombinedKeystoneSigning(plan)) {
      final request = await service.prepareKeystoneDenominationPrivateMigration(
        accountUuid: accountUuid,
        approvedSchedule: plan.scheduledTransfers,
      );
      if (request.messages.isEmpty) {
        await service.completeKeystoneDenominationPrivateMigration(
          accountUuid: accountUuid,
          requestId: request.requestId,
          signedMessages: const [],
          approvedSchedule: plan.scheduledTransfers,
        );
        _invalidateStartedPrivateMigration(ref);
        return (
          destination: _PrivateMigrationContinuationDestination.status,
          combinedEntry: null,
          denominationEntry: null,
        );
      }
      return (
        destination: _PrivateMigrationContinuationDestination
            .keystoneDenominationSigning,
        combinedEntry: null,
        denominationEntry: MobileIronwoodMigrationKeystoneDenominationSignEntry(
          approvedSchedule: plan.scheduledTransfers,
          request: request,
          accountUuid: accountUuid,
        ),
      );
    }
    if (await _hasDurablePrivateMigrationRun(ref)) {
      return (
        destination: _PrivateMigrationContinuationDestination.status,
        combinedEntry: null,
        denominationEntry: null,
      );
    }
    final request = await service.prepareKeystoneSingleQrPrivateMigration(
      accountUuid: accountUuid,
      approvedSchedule: plan.scheduledTransfers,
    );
    return (
      destination:
          _PrivateMigrationContinuationDestination.keystoneCombinedSigning,
      combinedEntry: MobileIronwoodMigrationKeystoneCombinedSignEntry(
        approvedSchedule: plan.scheduledTransfers,
        request: request,
        accountUuid: accountUuid,
      ),
      denominationEntry: null,
    );
  }

  await ref
      .read(ironwoodMigrationCoordinatorProvider.notifier)
      .startSoftwareMigration(
        accountUuid: accountUuid,
        approvedSchedule: plan.scheduledTransfers,
      );

  _invalidateStartedPrivateMigration(ref);
  return (
    destination: _PrivateMigrationContinuationDestination.status,
    combinedEntry: null,
    denominationEntry: null,
  );
}

void _invalidateStartedPrivateMigration(WidgetRef ref) {
  ref.invalidate(ironwoodPostMigrationStateProvider);
  ref.invalidate(ironwoodMigrationRouteCtaProvider);
  ref.invalidate(ironwoodHomeMigrationCtaProvider);
  ref.invalidate(ironwoodMigrationFlowDataProvider);
  ref.invalidate(ironwoodMigrationPrivatePlanProvider);
}

class MobileIronwoodMigrationStartScreen extends ConsumerStatefulWidget {
  const MobileIronwoodMigrationStartScreen({this.approvedPlan, super.key});

  final rust_sync.OrchardMigrationPrivatePlan? approvedPlan;

  @override
  ConsumerState<MobileIronwoodMigrationStartScreen> createState() =>
      _MobileIronwoodMigrationStartScreenState();
}

class _MobileIronwoodMigrationStartScreenState
    extends ConsumerState<MobileIronwoodMigrationStartScreen> {
  static const _messageCount = 3;
  static const _messagePeriod = Duration(milliseconds: 1400);

  Timer? _messageTimer;
  _MobileMigrationStartPhase _phase = _MobileMigrationStartPhase.loading;
  _PrivateMigrationContinuationDestination? _destination;
  MobileIronwoodMigrationKeystoneCombinedSignEntry? _keystoneCombinedEntry;
  rust_sync.OrchardMigrationPrivatePlan? _resolvedPlan;
  String? _error;
  var _messageIndex = 0;
  var _isPreparing = false;
  var _keystoneHandedOff = false;
  var _approvedPlanRefused = false;
  late final IronwoodMigrationService _migrationService;

  @override
  void initState() {
    super.initState();
    // Held for `dispose`, which runs after `ref` can no longer be read.
    _migrationService = ref.read(ironwoodMigrationServiceProvider);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_prepare());
    });
  }

  @override
  void dispose() {
    _messageTimer?.cancel();
    final entry = _keystoneCombinedEntry;
    if (entry != null && !_keystoneHandedOff) {
      // The request already exists in Rust. Leaving it behind would make it
      // reject every later preparation for this account.
      unawaited(_discardKeystoneCombinedRequest(entry));
    }
    super.dispose();
  }

  Future<void> _discardKeystoneCombinedRequest(
    MobileIronwoodMigrationKeystoneCombinedSignEntry entry, {
    bool propagateError = false,
  }) async {
    try {
      await _migrationService.discardKeystonePrivateMigrationRequest(
        accountUuid: entry.accountUuid,
        requestId: entry.request.requestId,
      );
    } catch (error) {
      if (propagateError) rethrow;
      debugPrint('Failed to discard the Keystone signing request: $error');
    }
  }

  Future<void> _cancelKeystoneSigning({bool navigate = true}) async {
    if (_phase != _MobileMigrationStartPhase.keystoneReady) return;
    final entry = _keystoneCombinedEntry;
    if (entry != null) {
      await _discardKeystoneCombinedRequest(entry, propagateError: !navigate);
    }
    _keystoneCombinedEntry = null;
    _destination = null;
    _messageTimer?.cancel();
    if (!mounted) return;
    if (navigate) context.go('/migration/options');
  }

  void _startMessageRotation() {
    _messageTimer?.cancel();
    _messageTimer = Timer.periodic(_messagePeriod, (_) {
      if (!mounted || _phase != _MobileMigrationStartPhase.loading) return;
      setState(() {
        _messageIndex = (_messageIndex + 1) % _messageCount;
      });
    });
  }

  Future<void> _prepare() async {
    if (_isPreparing) return;
    _isPreparing = true;
    final minimumDelay = Future<void>.delayed(
      ref.read(mobileIronwoodMigrationStartMinimumDurationProvider),
    );
    var draftSaved = false;
    if (mounted) {
      setState(() {
        _phase = _MobileMigrationStartPhase.loading;
        _destination = null;
        _keystoneCombinedEntry = null;
        _error = null;
        _messageIndex = 0;
      });
    }
    _startMessageRotation();

    try {
      final plan =
          (_approvedPlanRefused ? null : widget.approvedPlan) ??
          await ref.read(ironwoodMigrationPrivatePlanProvider.future);
      if (plan == null) {
        throw StateError('Migration plan is unavailable.');
      }
      _resolvedPlan = plan;

      final accountState = await ref.read(accountProvider.future);
      if (!mounted) return;
      final accountUuid = accountState.activeAccountUuid;
      if (accountUuid == null) {
        throw StateError('No active account is selected.');
      }
      final activeAccount = accountState.activeAccount;
      if (activeAccount?.isLedger ?? false) {
        throw StateError(
          'Private migration is not available for Ledger accounts.',
        );
      }
      final refusal = ref.read(
        signerRefusalProvider((
          accountUuid,
          SignerCapability.ironwoodMigrationPrivate,
        )),
      );
      if (refusal != null) throw refusal;
      final isKeystone = activeAccount?.isKeystone ?? false;
      if (isKeystone && !_keystoneTwoRoundPlanSupported(plan)) {
        throw StateError(
          'This migration needs more transactions than one Keystone '
          'signing request supports.',
        );
      }

      if (!isKeystone || !_privatePlanUsesCombinedKeystoneSigning(plan)) {
        await ref
            .read(ironwoodMigrationServiceProvider)
            .savePrivateMigrationDraft(
              accountUuid: accountUuid,
              approvedSchedule: plan.scheduledTransfers,
            );
        draftSaved = true;
        if (!mounted) return;
        await _refreshPrivateMigrationDraftPresentation(ref);
        if (!mounted) return;
      }

      final continuation = await _continuePrivateMigrationAfterNotificationGate(
        ref,
        plan,
      );
      await minimumDelay;
      if (!mounted) {
        // The request exists in Rust from here on, but nothing has stored it
        // for `dispose` yet. Leaving it behind would make Rust reject every
        // later attempt for this account until the process restarts.
        final orphanedEntry = continuation.combinedEntry;
        if (orphanedEntry != null) {
          await _discardKeystoneCombinedRequest(orphanedEntry);
        }
        return;
      }

      if (continuation.destination ==
          _PrivateMigrationContinuationDestination.keystoneCombinedSigning) {
        _messageTimer?.cancel();
        _isPreparing = false;
        setState(() {
          _phase = _MobileMigrationStartPhase.keystoneReady;
          _destination = continuation.destination;
          _keystoneCombinedEntry = continuation.combinedEntry;
        });
        return;
      }
      _isPreparing = false;
      _openPrivateMigrationDestination(context, continuation, plan);
    } catch (error) {
      await minimumDelay;
      if (!mounted) return;
      if (draftSaved || await _hasDurablePrivateMigrationRun(ref)) {
        if (!mounted) return;
        _isPreparing = false;
        context.go(
          '/migration/private/status',
          extra: MobileIronwoodMigrationStatusEntry(
            approvedPlan: _resolvedPlan,
          ),
        );
        return;
      }
      _messageTimer?.cancel();
      _isPreparing = false;
      // A schedule drawn before the upgrade can never start; Retry draws a
      // new one.
      if (networkUpgradeHoldKind(error) == NetworkUpgradeHold.scheduleChanged) {
        ref.invalidate(ironwoodMigrationPrivatePlanProvider);
        _approvedPlanRefused = true;
      }
      setState(() {
        _phase = _MobileMigrationStartPhase.error;
        _error = _mobilePrivateMigrationStartErrorMessage(context.l10n, error);
      });
    } finally {
      _isPreparing = false;
    }
  }

  void _continueWithKeystone() {
    final plan = _resolvedPlan;
    final entry = _keystoneCombinedEntry;
    if (plan == null ||
        entry == null ||
        _destination !=
            _PrivateMigrationContinuationDestination.keystoneCombinedSigning) {
      return;
    }
    _keystoneHandedOff = true;
    _openPrivateMigrationDestination(context, (
      destination:
          _PrivateMigrationContinuationDestination.keystoneCombinedSigning,
      combinedEntry: entry,
      denominationEntry: null,
    ), plan);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final messages = [
      l10n.migrationMobileStartMessagePreparing,
      l10n.migrationMobileStartMessageOrganizing,
      l10n.migrationAnalyzingPreparingPlan,
    ];
    final loading = _phase == _MobileMigrationStartPhase.loading;
    final ready = _phase == _MobileMigrationStartPhase.keystoneReady;
    return _MobileIronwoodMigrationBackScope(
      onSidebarExit: _phase == _MobileMigrationStartPhase.keystoneReady
          ? () async {
              await _cancelKeystoneSigning(navigate: false);
              return true;
            }
          : null,
      // Loading is mid-preparation and stays put. keystoneReady leaves through
      // the same cancel path as its on-screen button, so the prepared signing
      // request is discarded instead of orphaned.
      onFallback: switch (_phase) {
        _MobileMigrationStartPhase.loading => null,
        _MobileMigrationStartPhase.keystoneReady => () => unawaited(
          _cancelKeystoneSigning(),
        ),
        _MobileMigrationStartPhase.error => () => context.go(
          '/migration/options',
        ),
      },
      child: _MigrationPreviewPage(
        navTitle: context.l10n.migrationMobilePreparingTitle,
        showBackButton: _phase == _MobileMigrationStartPhase.error,
        onBack: _phase == _MobileMigrationStartPhase.error
            ? () => context.go('/migration/options')
            : null,
        bottom: ready
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  AppButton(
                    key: const ValueKey(
                      'mobile_ironwood_migration_start_continue_button',
                    ),
                    expand: true,
                    constrainContent: true,
                    height: 50,
                    onPressed: _continueWithKeystone,
                    leading: const AppIcon(AppIcons.qr, size: 20),
                    child: Text(context.l10n.commonContinue),
                  ),
                  const SizedBox(height: AppSpacing.s),
                  AppButton(
                    key: const ValueKey(
                      'mobile_ironwood_migration_start_cancel_button',
                    ),
                    variant: AppButtonVariant.ghost,
                    expand: true,
                    constrainContent: true,
                    height: 50,
                    onPressed: () => unawaited(_cancelKeystoneSigning()),
                    child: Text(context.l10n.commonCancel),
                  ),
                ],
              )
            : _phase == _MobileMigrationStartPhase.error
            ? SizedBox(
                width: double.infinity,
                child: AppButton(
                  key: const ValueKey(
                    'mobile_ironwood_migration_start_retry_button',
                  ),
                  expand: true,
                  constrainContent: true,
                  height: 50,
                  onPressed: _isPreparing ? null : () => unawaited(_prepare()),
                  child: Text(context.l10n.commonRetry),
                ),
              )
            : null,
        child: Center(
          child: SizedBox(
            key: loading
                ? const ValueKey('mobile_ironwood_migration_start_loading')
                : null,
            width: 320,
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 240),
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeOutCubic,
              child: ready
                  ? _MobileMigrationStartReadyContent(
                      key: const ValueKey(
                        'mobile_ironwood_migration_start_keystone_ready',
                      ),
                    )
                  : _phase == _MobileMigrationStartPhase.error
                  ? _MobileMigrationStartErrorContent(error: _error)
                  : _MobileMigrationStartLoadingContent(
                      message: messages[_messageIndex],
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MobileMigrationStartPreview extends StatelessWidget {
  const _MobileMigrationStartPreview({this.ready = false});

  final bool ready;

  @override
  Widget build(BuildContext context) {
    return _MigrationPreviewPage(
      navTitle: context.l10n.migrationMobilePreparingTitle,
      showBackButton: false,
      bottom: ready
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AppButton(
                  expand: true,
                  constrainContent: true,
                  height: 50,
                  onPressed: _noopMigrationPreviewAction,
                  leading: const AppIcon(AppIcons.qr, size: 20),
                  child: Text(context.l10n.commonContinue),
                ),
                const SizedBox(height: AppSpacing.s),
                AppButton(
                  variant: AppButtonVariant.ghost,
                  expand: true,
                  constrainContent: true,
                  height: 50,
                  onPressed: _noopMigrationPreviewAction,
                  child: Text(context.l10n.commonCancel),
                ),
              ],
            )
          : null,
      child: Center(
        child: SizedBox(
          width: 320,
          child: ready
              ? const _MobileMigrationStartReadyContent()
              : _MobileMigrationStartLoadingContent(
                  message: context.l10n.migrationMobileStartMessagePreparing,
                ),
        ),
      ),
    );
  }
}

class _MobileMigrationStartLoadingContent extends StatelessWidget {
  const _MobileMigrationStartLoadingContent({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const IronwoodMigrationAnalyzingProgressBar(
          key: ValueKey('mobile_ironwood_migration_start_loading_indicator'),
        ),
        const SizedBox(height: AppSpacing.xl),
        AnimatedSwitcher(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 220),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeOutCubic,
          transitionBuilder: (child, animation) =>
              FadeTransition(opacity: animation, child: child),
          child: IronwoodMigrationShimmerText(
            key: ValueKey(message),
            text: message,
            textAlign: TextAlign.center,
            style: AppTypography.headlineSmall,
            baseColor: context.colors.text.muted,
            highlightColor: context.colors.text.accent,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        SizedBox(
          width: 286,
          child: Text(
            context.l10n.migrationMobileStartLoadingBody,
            textAlign: TextAlign.center,
            style: AppTypography.bodyMedium.copyWith(
              color: context.colors.text.primary,
            ),
          ),
        ),
      ],
    );
  }
}

class _MobileMigrationStartReadyContent extends StatelessWidget {
  const _MobileMigrationStartReadyContent({super.key});

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        AppIcon(
          AppIcons.migrationSign,
          size: 40,
          color: context.colors.icon.success,
        ),
        const SizedBox(height: AppSpacing.base),
        Text(
          context.l10n.migrationNextActionDetailReadyToSign,
          textAlign: TextAlign.center,
          style: AppTypography.headlineSmall.copyWith(
            color: context.colors.text.accent,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        SizedBox(
          width: 286,
          child: Text(
            context.l10n.migrationMobileStartReadyBody,
            textAlign: TextAlign.center,
            style: AppTypography.bodyMedium.copyWith(
              color: context.colors.text.primary,
            ),
          ),
        ),
      ],
    );
  }
}

class _MobileMigrationStartErrorContent extends StatelessWidget {
  const _MobileMigrationStartErrorContent({this.error});

  final String? error;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        AppIcon(
          AppIcons.warningCircle,
          size: 40,
          color: context.colors.icon.destructive,
        ),
        const SizedBox(height: AppSpacing.base),
        Text(
          context.l10n.migrationMobileStartErrorTitle,
          textAlign: TextAlign.center,
          style: AppTypography.headlineSmall.copyWith(
            color: context.colors.text.accent,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          error ?? context.l10n.migrationMobileStartErrorFallback,
          textAlign: TextAlign.center,
          style: AppTypography.bodyMedium.copyWith(
            color: context.colors.text.primary,
          ),
        ),
      ],
    );
  }
}
