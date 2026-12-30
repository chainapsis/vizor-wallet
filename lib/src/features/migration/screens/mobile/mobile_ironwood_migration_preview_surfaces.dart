part of 'mobile_ironwood_migration_flow_screen.dart';

void _noopMigrationPreviewAction() {}

enum _MigrationBackdropGlow { positive, neutral }

class _MobileIronwoodMigrationPreviewSurface extends StatelessWidget {
  const _MobileIronwoodMigrationPreviewSurface({
    required this.surface,
    required this.data,
  });

  final MobileIronwoodMigrationPreviewSurface surface;
  final IronwoodMigrationFlowData data;

  @override
  Widget build(BuildContext context) {
    return switch (surface) {
      MobileIronwoodMigrationPreviewSurface.notificationsPrompt =>
        const _MigrationNotificationPromptPreview(),
      MobileIronwoodMigrationPreviewSurface.notificationsConfirmation =>
        const _MigrationNotificationPromptPreview(showConfirmation: true),
      MobileIronwoodMigrationPreviewSurface.migrationStartLoading =>
        const _MobileMigrationStartPreview(),
      MobileIronwoodMigrationPreviewSurface.migrationStartKeystoneReady =>
        const _MobileMigrationStartPreview(ready: true),
      MobileIronwoodMigrationPreviewSurface.preparationActive =>
        const _MigrationPreparationPreview(
          state: _MigrationPreparationState.active,
        ),
      MobileIronwoodMigrationPreviewSurface.preparationPaused =>
        _MigrationPreparationPreview(
          state: _MigrationPreparationState.paused,
          onContinue: _noopMigrationPreviewAction,
        ),
      MobileIronwoodMigrationPreviewSurface.preparationPausedKeystone =>
        _MigrationPreparationPreview(
          state: _MigrationPreparationState.paused,
          isKeystone: true,
          pausedMessage: context.l10n.migrationMobilePrepKeystoneSignature,
          onContinue: _noopMigrationPreviewAction,
        ),
      MobileIronwoodMigrationPreviewSurface.preparationSyncing =>
        const _MigrationPreparationPreview(
          state: _MigrationPreparationState.syncing,
        ),
      MobileIronwoodMigrationPreviewSurface.syncing =>
        const _MigrationProgressPreview(state: _MigrationProgressState.syncing),
      MobileIronwoodMigrationPreviewSurface.preparationCompleteModal =>
        const _MigrationProgressPreview(
          state: _MigrationProgressState.waitingNotificationsOn,
          showPreparationCompleteModal: true,
        ),
      MobileIronwoodMigrationPreviewSurface.migrationWaitingNotificationsOn =>
        const _MigrationProgressPreview(
          state: _MigrationProgressState.waitingNotificationsOn,
        ),
      MobileIronwoodMigrationPreviewSurface.migrationWaitingNotificationsOff =>
        const _MigrationProgressPreview(
          state: _MigrationProgressState.waitingNotificationsOff,
        ),
      MobileIronwoodMigrationPreviewSurface.migrationNeedsInput =>
        _MigrationProgressPreview(
          state: _MigrationProgressState.needsInput,
          currentSigningPartIndices: {
            for (var index = 0; index < _migrationPreviewPartsPerBatch; index++)
              index,
          },
          migratedAmountText: '777.888 ZEC', // l10n-ignore: preview fixture
          totalAmountText: '999.999 ZEC', // l10n-ignore: preview fixture
        ),
      MobileIronwoodMigrationPreviewSurface.migrationKeystoneSignAll =>
        _MigrationProgressPreview(
          state: _MigrationProgressState.needsInput,
          totalParts: 50,
          currentSigningPartIndices: {
            for (var index = 0; index < 50; index++) index,
          },
          migratedAmountText: '0 ZEC', // l10n-ignore: preview fixture
          totalAmountText: '50 ZEC', // l10n-ignore: preview fixture
          actionLabel: context.l10n.migrationMobileActionSign,
          actionBatchLabel: context.l10n.migrationMobileActionAllTransactions,
          actionBatchValue: '50 ZEC (100%)', // l10n-ignore: preview fixture
        ),
      MobileIronwoodMigrationPreviewSurface.migrationBroadcasting =>
        _MigrationProgressPreview(
          state: _MigrationProgressState.broadcasting,
          totalParts: 8,
          segmentValuesZatoshi: [
            for (final value in const [1, 3, 2, 5, 1, 4, 2, 6])
              BigInt.from(value),
          ],
        ),
      MobileIronwoodMigrationPreviewSurface.migrationComplete =>
        const _MigrationCompletePreview(
          amountText: '142.992 ZEC', // l10n-ignore: amount format
        ), // l10n-ignore: preview fixture
      MobileIronwoodMigrationPreviewSurface.homeAttention =>
        const _MigrationHomeAttentionPreview(),
      MobileIronwoodMigrationPreviewSurface.homeAttentionModal =>
        const _MigrationHomeAttentionPreview(showModal: true),
      MobileIronwoodMigrationPreviewSurface.keystoneScanHelp =>
        const _MigrationKeystoneHelpPreview(),
      MobileIronwoodMigrationPreviewSurface.migrationUpgradeStopped =>
        const _MigrationUpgradeStoppedView(
          stop: _previewUpgradeStop,
          onMoveRemaining: _noopMigrationPreviewAction,
          onBack: _noopMigrationPreviewAction,
        ),
      MobileIronwoodMigrationPreviewSurface.homeAttentionUpgradeStopped =>
        const _MigrationHomeAttentionPreview(
          kind: MobileIronwoodMigrationAttentionKind.upgradeStopped,
          count: 1,
        ),
      MobileIronwoodMigrationPreviewSurface.homeAttentionUpgradeStoppedModal =>
        const _MigrationHomeAttentionPreview(
          kind: MobileIronwoodMigrationAttentionKind.upgradeStopped,
          count: 1,
          showModal: true,
        ),
    };
  }
}

class _MigrationPreviewPage extends StatelessWidget {
  const _MigrationPreviewPage({
    required this.navTitle,
    required this.child,
    this.bottom,
    this.contentGap = AppSpacing.sm,
    this.backgroundColor,
    this.navForegroundColor,
    this.onBack,
    this.scrollableContent = false,
    this.showBackButton = true,
    this.backdropGlow,
  });

  final String navTitle;
  final Widget child;
  final Widget? bottom;
  final double contentGap;
  final Color? backgroundColor;
  final Color? navForegroundColor;
  final VoidCallback? onBack;
  final bool scrollableContent;
  final bool showBackButton;
  final _MigrationBackdropGlow? backdropGlow;

  @override
  Widget build(BuildContext context) {
    final glow = backdropGlow;
    return Scaffold(
      backgroundColor: backgroundColor ?? context.colors.background.window,
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (glow != null)
            IgnorePointer(
              child: DecoratedBox(
                key: const ValueKey('mobile_ironwood_migration_backdrop_glow'),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: const [0.54, 0.88, 1],
                    colors: [
                      const Color(0x00000000),
                      switch (glow) {
                        // Figma nodes 7008:16312 and 7020:18141 use this
                        // currently unexposed green/200 primitive.
                        _MigrationBackdropGlow.positive => const Color(
                          0xFF00A460,
                        ).withValues(alpha: 0.27),
                        // Figma node 7020:39486 uses gray/454545 at 50%.
                        _MigrationBackdropGlow.neutral => const Color(
                          0xFF454545,
                        ).withValues(alpha: 0.34),
                      },
                      switch (glow) {
                        _MigrationBackdropGlow.positive => const Color(
                          0xFF00A460,
                        ).withValues(alpha: 0.4),
                        _MigrationBackdropGlow.neutral => const Color(
                          0xFF454545,
                        ).withValues(alpha: 0.5),
                      },
                    ],
                  ),
                ),
              ),
            ),
          SafeArea(
            child: Column(
              children: [
                MobileTopNav.back(
                  title: navTitle,
                  titleStyle: AppTypography.headlineSmall.copyWith(
                    color: navForegroundColor ?? context.colors.text.accent,
                  ),
                  foregroundColor: navForegroundColor,
                  onBack: showBackButton
                      ? onBack ?? _noopMigrationPreviewAction
                      : null,
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(
                      kMobilePageMargin,
                      0,
                      kMobilePageMargin,
                      AppSpacing.s,
                    ),
                    child: Column(
                      children: [
                        SizedBox(height: contentGap),
                        Expanded(
                          child: scrollableContent
                              ? LayoutBuilder(
                                  builder: (context, constraints) {
                                    return SingleChildScrollView(
                                      child: ConstrainedBox(
                                        constraints: BoxConstraints(
                                          minHeight: constraints.maxHeight,
                                        ),
                                        child: IntrinsicHeight(child: child),
                                      ),
                                    );
                                  },
                                )
                              : child,
                        ),
                        if (bottom != null) ...[
                          const SizedBox(height: AppSpacing.sm),
                          bottom!,
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MobileMigrationNotificationPermissionScreen
    extends ConsumerStatefulWidget {
  const _MobileMigrationNotificationPermissionScreen({this.privatePlan});

  final rust_sync.OrchardMigrationPrivatePlan? privatePlan;

  @override
  ConsumerState<_MobileMigrationNotificationPermissionScreen> createState() =>
      _MobileMigrationNotificationPermissionScreenState();
}

class _MobileMigrationNotificationPermissionScreenState
    extends ConsumerState<_MobileMigrationNotificationPermissionScreen> {
  AppLifecycleListener? _lifecycleListener;
  var _busy = false;
  var _continueFailed = false;

  @override
  void initState() {
    super.initState();
    _lifecycleListener = AppLifecycleListener(onResume: _refreshAfterSettings);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_refreshAfterSettings());
    });
  }

  @override
  void dispose() {
    _lifecycleListener?.dispose();
    super.dispose();
  }

  Future<void> _refreshAfterSettings() async {
    if (_busy) return;
    try {
      final status = await ref
          .read(ironwoodMigrationServiceProvider)
          .notificationAuthorizationStatus();
      if (!mounted) return;
      if (status.allowsBackgroundMigration) {
        await _continueAfterNotificationGate();
      }
    } catch (_) {
      // Native status is fail-closed; keep the explanatory screen visible.
    }
  }

  Future<void> _allowNotifications() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _continueFailed = false;
    });
    try {
      final service = ref.read(ironwoodMigrationServiceProvider);
      final current = await service.notificationAuthorizationStatus();
      if (!mounted) return;
      final wasDenied =
          current == IronwoodMigrationNotificationAuthorizationStatus.denied;
      final status = wasDenied
          ? current
          : await service.requestNotificationPermission();
      if (!mounted) return;
      if (status.allowsBackgroundMigration) {
        await _continueAfterNotificationGate();
        return;
      }
      if (status == IronwoodMigrationNotificationAuthorizationStatus.denied) {
        if (wasDenied) {
          await service.openNotificationSystemSettings();
        } else {
          // The system dialog was just dismissed, and the same button now
          // routes to Settings instead. Say so rather than looking inert.
          setState(() {
            _continueFailed = true;
          });
        }
      }
    } catch (_) {
      // Keep the Figma surface unchanged when native permission lookup fails.
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirmNotNow() async {
    if (_busy) return;
    final action = await showAppMobileSheet<_NotificationConfirmationAction>(
      context: context,
      builder: (sheetContext) => MobileModalScaffold(
        title: '',
        showTitle: false,
        showClose: false,
        onClose: () => Navigator.of(sheetContext).pop(),
        child: _MigrationNotificationConfirmationContent(
          busy: _busy,
          onAllow: () => Navigator.of(
            sheetContext,
          ).pop(_NotificationConfirmationAction.allow),
          onContinueWithoutNotifications: () => Navigator.of(
            sheetContext,
          ).pop(_NotificationConfirmationAction.continueWithout),
        ),
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case _NotificationConfirmationAction.allow:
        await _allowNotifications();
        return;
      case _NotificationConfirmationAction.continueWithout:
        await _continueAfterNotificationGate();
        return;
    }
  }

  Future<void> _continueAfterNotificationGate() async {
    if (!mounted) return;
    context.go('/migration/private/start', extra: widget.privatePlan);
  }

  @override
  Widget build(BuildContext context) {
    return _MobileIronwoodMigrationBackScope(
      onFallback: () => context.go('/migration/options'),
      child: _MigrationNotificationPromptPreview(
        busy: _busy,
        errorMessage: _continueFailed
            ? context.l10n.migrationMobileNotifyStillOff
            : null,
        onBack: () => context.go('/migration/options'),
        onAllow: () => unawaited(_allowNotifications()),
        onNotNow: () => unawaited(_confirmNotNow()),
      ),
    );
  }
}

enum _NotificationConfirmationAction { allow, continueWithout }

class _MigrationNotificationPromptPreview extends StatelessWidget {
  const _MigrationNotificationPromptPreview({
    this.showConfirmation = false,
    this.onBack,
    this.onAllow,
    this.onNotNow,
    this.busy = false,
    this.errorMessage,
  });

  final bool showConfirmation;
  final VoidCallback? onBack;
  final VoidCallback? onAllow;
  final VoidCallback? onNotNow;
  final bool busy;
  final String? errorMessage;

  @override
  Widget build(BuildContext context) {
    final base = _MigrationPreviewPage(
      navTitle: context.l10n.migrationMobileNotifyTitle,
      backgroundColor: const Color(0xFF007F49),
      navForegroundColor: const Color(0xFFFFFFFF),
      onBack: onBack,
      bottom: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (errorMessage != null) ...[
            Text(
              errorMessage!,
              textAlign: TextAlign.center,
              style: AppTypography.bodyMedium.copyWith(
                color: const Color(0xFFFFFFFF),
              ),
            ),
            const SizedBox(height: AppSpacing.s),
          ],
          AppButton(
            key: const ValueKey('migration_preview_not_now'),
            variant: AppButtonVariant.ghost,
            expand: true,
            height: 50,
            onPressed: busy ? null : onNotNow ?? () {},
            enabledBackgroundColor: const Color(0x00000000),
            pressedBackgroundColor: const Color(0x1A052C1B),
            enabledLabelColor: const Color(0xFF052C1B),
            pressedLabelColor: const Color(0xFF052C1B),
            child: Text(context.l10n.onboardingNotNow),
          ),
          const SizedBox(height: AppSpacing.s),
          AppButton(
            key: const ValueKey('migration_preview_allow_notifications'),
            variant: AppButtonVariant.primary,
            expand: true,
            constrainContent: true,
            height: 50,
            onPressed: busy ? null : onAllow ?? () {},
            enabledBackgroundColor: const Color(0xFF052C1B),
            pressedBackgroundColor: GreenPrimitives.p50Dark,
            enabledLabelColor: const Color(0xFFDDEAE4),
            pressedLabelColor: const Color(0xFFDDEAE4),
            enabledBorderColor: const Color(0x1AFFFFFF),
            leading: const AppIcon(AppIcons.notificationBell, size: 20),
            child: Text(
              busy
                  ? context.l10n.commonChecking
                  : context.l10n.migrationMobileNotifyAllow,
            ),
          ),
        ],
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxHeight < 480;
          return SingleChildScrollView(
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: constraints.maxHeight),
              child: Column(
                children: [
                  SizedBox(
                    height: compact ? 190 : 280,
                    child: _MigrationNotificationIllustration(
                      size: compact ? 180 : 256,
                    ),
                  ),
                  Center(
                    child: SizedBox(
                      width: 310,
                      child: Text(
                        context.l10n.migrationMobileNotifyHeading,
                        textAlign: TextAlign.center,
                        style: AppTypography.displayLarge.copyWith(
                          color: const Color(0xFFFFFFFF),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Center(
                    child: SizedBox(
                      width: 320,
                      child: Text(
                        context.l10n.migrationMobileNotifyBody,
                        textAlign: TextAlign.center,
                        style: AppTypography.bodyMedium.copyWith(
                          color: const Color(0xFFFFFFFF),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.base),
                ],
              ),
            ),
          );
        },
      ),
    );
    if (!showConfirmation) return base;
    return _MigrationModalPreview(
      background: base,
      child: _MigrationNotificationConfirmationContent(
        busy: busy,
        onAllow: onAllow ?? () {},
        onContinueWithoutNotifications: () {},
      ),
    );
  }
}

class _MigrationNotificationConfirmationContent extends StatelessWidget {
  const _MigrationNotificationConfirmationContent({
    required this.busy,
    required this.onAllow,
    required this.onContinueWithoutNotifications,
  });

  final bool busy;
  final VoidCallback onAllow;
  final VoidCallback onContinueWithoutNotifications;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: AppIcon(
            AppIcons.notificationBell,
            size: 40,
            color: context.colors.icon.success,
          ),
        ),
        const SizedBox(height: AppSpacing.s),
        Center(
          child: SizedBox(
            width: 260,
            child: Text(
              context.l10n.migrationMobileNotifyConfirmTitle,
              textAlign: TextAlign.center,
              style: AppTypography.bodyLarge.copyWith(
                color: context.colors.text.accent,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Center(
          child: SizedBox(
            width: 280,
            child: Text(
              context.l10n.migrationMobileNotifyConfirmBody,
              style: AppTypography.bodyMedium.copyWith(
                color: context.colors.text.primary,
              ),
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          context.l10n.migrationMobileNotifyConfirmNote,
          style: AppTypography.bodyMedium.copyWith(
            color: context.colors.text.primary,
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        AppButton(
          expand: true,
          constrainContent: true,
          height: 50,
          onPressed: busy ? null : onAllow,
          child: Text(context.l10n.migrationMobileNotifyAllow),
        ),
        const SizedBox(height: AppSpacing.s),
        AppButton(
          expand: true,
          constrainContent: true,
          height: 50,
          variant: AppButtonVariant.ghost,
          onPressed: busy ? null : onContinueWithoutNotifications,
          child: Text(context.l10n.migrationMobileNotifyContinueWithout),
        ),
      ],
    );
  }
}

class _MigrationNotificationIllustration extends StatelessWidget {
  const _MigrationNotificationIllustration({this.size = 256});

  final double size;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SizedBox.square(
        dimension: size,
        child: Image.asset(
          'assets/illustrations/ironwood_notification_bell.webp',
          fit: BoxFit.contain,
        ),
      ),
    );
  }
}

/// Preparation preview states.
///
/// `advancing` and `backgroundTracking` are both visually "working" states —
/// they animate the ring exactly like `active` — but they answer a different
/// question: whether leaving the app right now stalls the migration. An
/// advance needs the foreground permit and must keep Vizor open; an armed
/// background tracking task does not.
enum _MigrationPreparationState {
  active,
  advancing,
  backgroundTracking,
  paused,
  syncing;

  bool get animatesRing =>
      this == active || this == advancing || this == backgroundTracking;
}

class _MigrationPreparationPreview extends StatelessWidget {
  const _MigrationPreparationPreview({
    required this.state,
    this.isKeystone = false,
    this.pausedMessage,
    this.deviceLimitMessage,
    this.onBack,
    this.onContinue,
    this.onViewSchedule,
  });

  final _MigrationPreparationState state;
  final bool isKeystone;
  final String? pausedMessage;

  /// Set when this device cannot track preparation while Vizor is closed.
  ///
  /// Outranks [pausedMessage] and the waiting default because it is the only
  /// message naming a limit the user cannot resolve from settings.
  final String? deviceLimitMessage;
  final VoidCallback? onBack;
  final VoidCallback? onContinue;
  final VoidCallback? onViewSchedule;

  @override
  Widget build(BuildContext context) {
    final paused = state == _MigrationPreparationState.paused;
    return _MigrationPreviewPage(
      navTitle: context.l10n.migrationMobilePreparingTitle,
      onBack: onBack,
      contentGap: AppSpacing.base,
      bottom: paused
          ? SizedBox(
              width: double.infinity,
              child: AppButton(
                key: const ValueKey(
                  'mobile_ironwood_preparation_continue_button',
                ),
                expand: true,
                constrainContent: true,
                height: 50,
                onPressed: onContinue,
                leading: AppIcon(
                  isKeystone ? AppIcons.qr : AppIcons.play,
                  size: 20,
                ),
                child: Text(
                  isKeystone
                      ? context.l10n.migrationMobilePrepContinueKeystone
                      : context.l10n.migrationMobilePrepContinue,
                ),
              ),
            )
          : null,
      child: Column(
        children: [
          _MigrationPreparationDial(
            state: state,
            pausedMessage: pausedMessage,
            deviceLimitMessage: deviceLimitMessage,
            onViewSchedule: onViewSchedule,
          ),
          const SizedBox(height: AppSpacing.base),
          Opacity(
            opacity: paused ? 0.4 : 1,
            child: const _MigrationPreparationInfoCard(),
          ),
        ],
      ),
    );
  }
}

class _MigrationPreparationDial extends StatelessWidget {
  const _MigrationPreparationDial({
    required this.state,
    this.pausedMessage,
    this.deviceLimitMessage,
    this.onViewSchedule,
  });

  final _MigrationPreparationState state;
  final String? pausedMessage;
  final String? deviceLimitMessage;
  final VoidCallback? onViewSchedule;

  @override
  Widget build(BuildContext context) {
    final paused = state == _MigrationPreparationState.paused;
    final syncing = state == _MigrationPreparationState.syncing;
    return SizedBox.square(
      dimension: 256,
      child: Stack(
        alignment: Alignment.center,
        children: [
          _AnimatedMigrationPreparationRing(
            key: const ValueKey('mobile_ironwood_preparation_ring'),
            animate: state.animatesRing,
            color: context.colors.border.subtle,
          ),
          SizedBox(
            width: 220,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (paused)
                  const _MigrationPauseIcon()
                else if (syncing)
                  AppIcon(
                    AppIcons.loader,
                    size: 20,
                    color: context.colors.icon.accent,
                  )
                else
                  AppIcon(
                    AppIcons.migrationTimer,
                    size: 20,
                    color: context.colors.text.accent,
                  ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  paused
                      ? deviceLimitMessage ??
                            pausedMessage ??
                            context.l10n.migrationMobilePrepPausedLeft
                      : syncing
                      ? context.l10n.migrationMobilePrepSyncingWallet
                      : switch (state) {
                          _MigrationPreparationState.advancing =>
                            context.l10n.migrationMobilePrepAdvancing,
                          _MigrationPreparationState.backgroundTracking =>
                            context.l10n.migrationMobilePrepBackgroundTracking,
                          // A waiting device that cannot track in the
                          // background must say so here too: the neutral
                          // duration copy would let the user close Vizor and
                          // silently stall the run.
                          _ =>
                            deviceLimitMessage ??
                                context.l10n.migrationMobilePrepDuration,
                        },
                  textAlign: TextAlign.center,
                  style: AppTypography.bodyMediumStrong.copyWith(
                    color: context.colors.text.accent,
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),
                _MigrationViewScheduleButton(
                  key: const ValueKey(
                    'mobile_ironwood_view_preparation_schedule_button',
                  ),
                  onTap: onViewSchedule,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _AnimatedMigrationPreparationRing extends StatefulWidget {
  const _AnimatedMigrationPreparationRing({
    super.key,
    required this.animate,
    required this.color,
  });

  final bool animate;
  final Color color;

  @override
  State<_AnimatedMigrationPreparationRing> createState() =>
      _AnimatedMigrationPreparationRingState();
}

class _AnimatedMigrationPreparationRingState
    extends State<_AnimatedMigrationPreparationRing>
    with TickerProviderStateMixin {
  static const _minimumWeight = 0.035;
  static const _maximumWeight = 0.22;
  // The nine unequal sweeps from the Figma preparation ring, normalized to 1.
  static const _initialWeights = <double>[
    45 / 342,
    45 / 342,
    18 / 342,
    23 / 342,
    72 / 342,
    42 / 342,
    45 / 342,
    16 / 342,
    36 / 342,
  ];
  static const _stepDuration = Duration(milliseconds: 390);
  static const _stepBreather = Duration(milliseconds: 105);
  static const _spinDuration = Duration(milliseconds: 1800);
  static const _restBetweenBlocks = Duration(milliseconds: 900);

  late final AnimationController _stepController = AnimationController(
    vsync: this,
    duration: _stepDuration,
  );
  late final AnimationController _spinController = AnimationController(
    vsync: this,
    duration: _spinDuration,
  );
  // Keep captures and motion tests reproducible while the sequence stays varied.
  final math.Random _random = math.Random(697244909);

  late List<double> _weights = List.of(_initialWeights);
  late List<double> _fromWeights = List.of(_initialWeights);
  late List<double> _toWeights = List.of(_initialWeights);
  double _baseRotation = 0;
  bool _reducedMotion = false;
  bool _loopRunning = false;
  bool _initialDelayPending = true;
  int _generation = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reducedMotion = MediaQuery.disableAnimationsOf(context);
    _syncMotion();
  }

  @override
  void didUpdateWidget(covariant _AnimatedMigrationPreparationRing oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animate != widget.animate) {
      _syncMotion();
    }
  }

  void _syncMotion() {
    if (widget.animate && !_reducedMotion) {
      _startLoop();
      return;
    }
    _stopLoop(resetToInitial: _reducedMotion);
  }

  void _startLoop() {
    if (_loopRunning) return;
    _loopRunning = true;
    final generation = ++_generation;
    unawaited(_runLoop(generation));
  }

  void _stopLoop({required bool resetToInitial}) {
    if (!_loopRunning &&
        !_stepController.isAnimating &&
        !_spinController.isAnimating &&
        !resetToInitial) {
      return;
    }
    _generation++;
    _loopRunning = false;
    if (resetToInitial) {
      _weights = List.of(_initialWeights);
      _fromWeights = List.of(_initialWeights);
      _toWeights = List.of(_initialWeights);
      _baseRotation = 0;
    } else {
      final easedStep = Curves.easeOutBack.transform(_stepController.value);
      _weights = List.generate(
        _fromWeights.length,
        (index) =>
            _fromWeights[index] +
            (_toWeights[index] - _fromWeights[index]) * easedStep,
      );
      _fromWeights = List.of(_weights);
      _toWeights = List.of(_weights);
      _baseRotation =
          (_baseRotation +
              Curves.easeInOutCubic.transform(_spinController.value)) %
          1;
    }
    _stepController.stop();
    _spinController.stop();
    _stepController.value = 0;
    _spinController.value = 0;
  }

  bool _shouldContinue(int generation) {
    return mounted &&
        generation == _generation &&
        widget.animate &&
        !_reducedMotion;
  }

  Future<void> _runLoop(int generation) async {
    try {
      if (_initialDelayPending) {
        _initialDelayPending = false;
        await Future<void>.delayed(const Duration(milliseconds: 400));
        if (!_shouldContinue(generation)) return;
      }
      while (_shouldContinue(generation)) {
        for (var cycle = 0; cycle < 3; cycle++) {
          await _adjustSegments(generation);
          if (!_shouldContinue(generation)) return;
          await _spinController.forward(from: 0).orCancel;
          if (!_shouldContinue(generation)) return;
          setState(() {
            _baseRotation = (_baseRotation + 1) % 1;
            _spinController.value = 0;
          });
        }
        await Future<void>.delayed(_restBetweenBlocks);
      }
    } on TickerCanceled {
      // The screen paused, reduced motion was enabled, or the widget disposed.
    } finally {
      if (generation == _generation) {
        _loopRunning = false;
      }
    }
  }

  Future<void> _adjustSegments(int generation) async {
    final stepCount = 3 + _random.nextInt(3);
    for (var step = 0; step < stepCount; step++) {
      if (!_shouldContinue(generation)) return;
      final first = _random.nextInt(_weights.length);
      var second = _random.nextInt(_weights.length - 1);
      if (second >= first) second++;

      final canGive = _weights[first] - _minimumWeight;
      final canTake = _maximumWeight - _weights[first];
      final giveRoom = math.min(canGive, _maximumWeight - _weights[second]);
      final takeRoom = math.min(canTake, _weights[second] - _minimumWeight);
      final give = giveRoom >= takeRoom;
      final room = give ? giveRoom : takeRoom;
      if (room <= 0.005) continue;
      final amount = room * (0.4 + _random.nextDouble() * 0.6);

      setState(() {
        _fromWeights = List.of(_weights);
        _toWeights = List.of(_weights);
        _toWeights[first] += give ? -amount : amount;
        _toWeights[second] += give ? amount : -amount;
      });
      await _stepController.forward(from: 0).orCancel;
      if (!_shouldContinue(generation)) return;
      setState(() {
        _weights = List.of(_toWeights);
        _fromWeights = List.of(_weights);
        _toWeights = List.of(_weights);
        _stepController.value = 0;
      });
      await Future<void>.delayed(_stepBreather);
    }
  }

  @override
  void dispose() {
    _generation++;
    _stepController.dispose();
    _spinController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([_stepController, _spinController]),
      builder: (context, _) {
        final easedStep = Curves.easeOutBack.transform(_stepController.value);
        final weights = List.generate(
          _fromWeights.length,
          (index) =>
              _fromWeights[index] +
              (_toWeights[index] - _fromWeights[index]) * easedStep,
        );
        final rotation =
            _baseRotation +
            Curves.easeInOutCubic.transform(_spinController.value);
        return CustomPaint(
          key: const ValueKey('mobile_ironwood_preparation_idle_ring'),
          size: const Size.square(256),
          painter: _MigrationPreparationIdleRingPainter(
            weights: weights,
            rotation: rotation,
            color: widget.color,
          ),
        );
      },
    );
  }
}

class _MigrationPreparationIdleRingPainter extends CustomPainter {
  const _MigrationPreparationIdleRingPainter({
    required this.weights,
    required this.rotation,
    required this.color,
  });

  final List<double> weights;
  final double rotation;
  final Color color;
  final double visibleSegmentGap = 4;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = math.min(size.width, size.height) / 2 - 7;
    final rect = Rect.fromCircle(center: center, radius: radius);
    const strokeWidth = 12.0;
    final gap = (strokeWidth + visibleSegmentGap) / radius;
    final sweepBudget = math.pi * 2 - weights.length * gap;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = strokeWidth
      ..color = color;

    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(rotation * math.pi * 2);
    canvas.translate(-center.dx, -center.dy);

    var cursor = -math.pi / 2;
    for (final weight in weights) {
      final sweep = math.max(0.01, weight * sweepBudget);
      canvas.drawArc(rect, cursor + gap / 2, sweep, false, paint);
      cursor += sweep + gap;
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_MigrationPreparationIdleRingPainter oldDelegate) {
    return color != oldDelegate.color ||
        rotation != oldDelegate.rotation ||
        visibleSegmentGap != oldDelegate.visibleSegmentGap ||
        !_sameWeights(weights, oldDelegate.weights);
  }

  static bool _sameWeights(List<double> first, List<double> second) {
    if (first.length != second.length) return false;
    for (var index = 0; index < first.length; index++) {
      if (first[index] != second[index]) return false;
    }
    return true;
  }
}

class _MigrationPauseIcon extends StatelessWidget {
  const _MigrationPauseIcon();

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 20,
      height: 20,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          for (var index = 0; index < 2; index++) ...[
            if (index > 0) const SizedBox(width: 4),
            Container(
              width: 5,
              height: 18,
              decoration: BoxDecoration(
                color: context.colors.icon.accent,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _MigrationPreparationInfoCard extends StatelessWidget {
  const _MigrationPreparationInfoCard();

  @override
  Widget build(BuildContext context) {
    return _MigrationPreviewCard(
      child: Column(
        children: [
          _MigrationIconTextRow(
            icon: AppIcons.wallet,
            text: context.l10n.migrationPreparationTipOrganizing,
          ),
          const SizedBox(height: AppSpacing.sm),
          _MigrationIconTextRow(
            icon: AppIcons.history,
            text: context.l10n.migrationMobilePrepInfoThenBegin,
          ),
        ],
      ),
    );
  }
}

enum _MigrationProgressState {
  syncing,
  waitingNotificationsOn,
  waitingNotificationsOff,
  needsInput,
  readyToSubmit,
  broadcasting,
  confirming,
}

const _migrationPreviewPartsPerBatch = 8;

class _MigrationProgressPreview extends StatelessWidget {
  const _MigrationProgressPreview({
    required this.state,
    this.privacyModeEnabled = false,
    this.isHardware = false,
    this.showPreparationCompleteModal = false,
    this.completedParts,
    this.totalParts = 24,
    this.completedBatches,
    this.totalBatches,
    this.currentBatchNumber = 1,
    this.completedRingSegments,
    this.awaitingRingSegments,
    this.currentSigningPartIndices = const {},
    this.segmentValuesZatoshi,
    this.migratedAmountText,
    this.totalAmountText,
    this.availableAmountText,
    this.leftToMigrateText,
    this.completionEstimateText,
    this.nextActionPresentation,
    this.nextActionText,
    this.statusValueOverride,
    this.actionMessage,
    this.actionLabel,
    this.actionBatchLabel,
    this.actionBatchValue,
    this.onAction,
    this.onViewSchedule,
    this.actionRunning = false,
    this.onBack,
    this.onPreparationCompleteDone,
  });

  final _MigrationProgressState state;

  /// Previews pass sample text and leave this off; the live status masks the
  /// strings it passes and sets this for the amount formatted here.
  final bool privacyModeEnabled;
  final bool isHardware;
  final bool showPreparationCompleteModal;
  final int? completedParts;
  final int totalParts;
  final int? completedBatches;
  final int? totalBatches;
  final int currentBatchNumber;
  final Set<int>? completedRingSegments;
  final Set<int>? awaitingRingSegments;
  final Set<int> currentSigningPartIndices;
  final List<BigInt>? segmentValuesZatoshi;
  final String? migratedAmountText;
  final String? totalAmountText;
  final String? availableAmountText;
  final String? leftToMigrateText;
  final String? completionEstimateText;
  final MigrationNextActionPresentation? nextActionPresentation;
  final String? nextActionText;
  final String? statusValueOverride;
  final String? actionMessage;
  final String? actionLabel;
  final String? actionBatchLabel;
  final String? actionBatchValue;
  final VoidCallback? onAction;
  final VoidCallback? onViewSchedule;
  final bool actionRunning;
  final VoidCallback? onBack;
  final VoidCallback? onPreparationCompleteDone;

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).height < 650;
    final resolvedCompletedParts =
        completedParts ??
        (state == _MigrationProgressState.broadcasting ? 1 : 0);
    final resolvedTotalBatches =
        totalBatches ??
        math.max(
          1,
          (math.max(1, totalParts) + _migrationPreviewPartsPerBatch - 1) ~/
              _migrationPreviewPartsPerBatch,
        );
    final resolvedCompletedBatches =
        completedBatches ??
        (resolvedCompletedParts >= totalParts
            ? resolvedTotalBatches
            : resolvedCompletedParts ~/ _migrationPreviewPartsPerBatch);
    final resolvedCompletedRingSegments =
        completedRingSegments ??
        {
          for (
            var index = 0;
            index < resolvedCompletedParts.clamp(0, totalParts);
            index++
          )
            index,
        };
    final resolvedSegmentWeights = _normalizedMigrationRingWeights(
      segments: math.max(1, totalParts),
      valuesZatoshi: segmentValuesZatoshi,
    );
    final resolvedNextActionPresentation =
        nextActionPresentation ??
        MigrationNextActionPresentation(
          label: context.l10n.migrationNextActionLabelNext,
          amountZatoshi: BigInt.from(2_000_000_000_000),
          detail: 'at',
          scheduledHeight: 3_428_143,
        );
    final backdropGlow = switch (state) {
      _MigrationProgressState.syncing => _MigrationBackdropGlow.neutral,
      _MigrationProgressState.needsInput => null,
      _ => _MigrationBackdropGlow.positive,
    };
    final body = _MigrationPreviewPage(
      navTitle: context.l10n.migrationFlowTitle,
      onBack: onBack,
      contentGap: AppSpacing.md,
      scrollableContent: state != _MigrationProgressState.syncing,
      backdropGlow: backdropGlow,
      child: state == _MigrationProgressState.syncing
          ? _MigrationSyncingContent(
              compact: compact,
              segmentWeights: resolvedSegmentWeights,
              onViewSchedule: onViewSchedule,
            )
          : Column(
              children: [
                _MigrationBatchDial(
                  state: state,
                  privacyModeEnabled: privacyModeEnabled,
                  completedBatches: resolvedCompletedBatches,
                  totalBatches: resolvedTotalBatches,
                  totalParts: totalParts,
                  completedSegments: resolvedCompletedRingSegments,
                  awaitingSegments:
                      awaitingRingSegments?.difference(
                        resolvedCompletedRingSegments,
                      ) ??
                      const {},
                  highlightedSegments:
                      state == _MigrationProgressState.needsInput
                      ? currentSigningPartIndices
                      : const {},
                  segmentWeights: resolvedSegmentWeights,
                  dimension: compact ? 192 : 256,
                  migratedAmountText: migratedAmountText,
                  totalAmountText: totalAmountText,
                  nextActionPresentation: resolvedNextActionPresentation,
                  onViewSchedule: onViewSchedule,
                ),
                SizedBox(height: compact ? AppSpacing.sm : AppSpacing.md),
                _MigrationProgressSummary(
                  completedParts: resolvedCompletedParts,
                  state: state,
                  availableAmountText: availableAmountText,
                  leftToMigrateText:
                      leftToMigrateText ??
                      '142.23 ZEC', // l10n-ignore: preview fixture
                  completionEstimateText:
                      completionEstimateText ??
                      'in ~4.5 hours', // l10n-ignore: preview fixture
                  statusValueOverride: statusValueOverride,
                ),
                const Spacer(),
                if (state == _MigrationProgressState.needsInput)
                  _MigrationNeedsInputCard(
                    message: actionMessage,
                    actionLabel: actionLabel,
                    batchLabel: actionBatchLabel,
                    batchValue: actionBatchValue,
                    onAction: onAction,
                    actionRunning: actionRunning,
                  )
                else
                  _MigrationProgressStatus(
                    state: state,
                    isHardware: isHardware,
                    currentBatchNumber: currentBatchNumber,
                    bodyOverride: nextActionText,
                  ),
              ],
            ),
    );
    if (!showPreparationCompleteModal) return body;
    return _MigrationModalPreview(
      background: body,
      animateEntry: true,
      child: _PreparationCompleteModalBody(onDone: onPreparationCompleteDone),
    );
  }
}

class _MigrationBatchDial extends StatelessWidget {
  const _MigrationBatchDial({
    required this.state,
    required this.privacyModeEnabled,
    required this.completedBatches,
    required this.totalBatches,
    required this.totalParts,
    required this.completedSegments,
    this.awaitingSegments = const {},
    required this.highlightedSegments,
    required this.segmentWeights,
    this.dimension = 256,
    this.migratedAmountText,
    this.totalAmountText,
    this.nextActionPresentation,
    this.onViewSchedule,
  });

  final _MigrationProgressState state;
  final bool privacyModeEnabled;
  final int completedBatches;
  final int totalBatches;
  final int totalParts;
  final Set<int> completedSegments;
  final Set<int> awaitingSegments;
  final Set<int> highlightedSegments;
  final List<double> segmentWeights;
  final double dimension;
  final String? migratedAmountText;
  final String? totalAmountText;
  final MigrationNextActionPresentation? nextActionPresentation;
  final VoidCallback? onViewSchedule;

  @override
  Widget build(BuildContext context) {
    final presentation = nextActionPresentation;
    final migrated = migratedAmountText?.replaceFirst(RegExp(r'\s+ZEC$'), '');
    final total = totalAmountText ?? '100 ZEC'; // l10n-ignore: preview fixture
    final combinedAmount = migrated == null
        ? '0/100 ZEC' // l10n-ignore: amount format
        : '$migrated/$total'; // l10n-ignore: preview fixture
    final amountStyle = AppTypography.headlineSmall.copyWith(
      color: context.colors.text.accent,
    );
    final amountPainter = TextPainter(
      text: TextSpan(text: combinedAmount, style: amountStyle),
      maxLines: 1,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final splitAmount =
        amountPainter.width > dimension * 0.75 || combinedAmount.length >= 18;
    return SizedBox.square(
      dimension: dimension,
      child: Stack(
        alignment: Alignment.center,
        children: [
          _AnimatedMigrationAttentionRing(
            dimension: dimension,
            segmentWeights: segmentWeights,
            completedSegments: completedSegments,
            awaitingSegments: awaitingSegments,
            highlightedSegments: highlightedSegments,
          ),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                presentation?.label ??
                    context.l10n.migrationNextActionLabelNext,
                style: AppTypography.bodyMedium.copyWith(
                  color: context.colors.text.accent,
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
              SizedBox(
                width: dimension * 0.68,
                child: presentation != null
                    ? FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          '${hideIfPrivacyMode(_migrationDisplayZec(presentation.amountZatoshi), privacyModeEnabled: privacyModeEnabled)} ZEC', // l10n-ignore: amount format
                          maxLines: 1,
                          style: amountStyle,
                        ),
                      )
                    : splitAmount
                    ? Column(
                        children: [
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              migrated ?? '777.888',
                              maxLines: 1,
                              style: amountStyle,
                            ),
                          ),
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              '/$total',
                              maxLines: 1,
                              style: amountStyle,
                            ),
                          ),
                        ],
                      )
                    : FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          combinedAmount,
                          maxLines: 1,
                          style: amountStyle,
                        ),
                      ),
              ),
              const SizedBox(height: AppSpacing.xs),
              if (presentation != null)
                SizedBox(
                  width: dimension * 0.78,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: _MigrationNextActionDetail(
                      presentation: presentation,
                    ),
                  ),
                )
              else
                Text(
                  context.l10n.migrationMobileBatchProgress(
                    completedBatches,
                    totalBatches,
                  ),
                  style: AppTypography.bodyMedium.copyWith(
                    color: context.colors.text.accent,
                  ),
                ),
              const SizedBox(height: AppSpacing.xxs),
              _MigrationViewScheduleButton(
                key: const ValueKey('mobile_ironwood_view_schedule_button'),
                onTap: onViewSchedule,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MigrationNextActionDetail extends StatelessWidget {
  const _MigrationNextActionDetail({required this.presentation});

  final MigrationNextActionPresentation presentation;

  @override
  Widget build(BuildContext context) {
    final style = AppTypography.bodyMedium.copyWith(
      color: context.colors.text.accent,
    );
    final scheduledHeight = presentation.scheduledHeight;
    if (scheduledHeight == null) {
      return Text(
        presentation.detail,
        maxLines: 1,
        textAlign: TextAlign.center,
        style: style,
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(presentation.detail, style: style),
        const SizedBox(width: AppSpacing.xxs),
        AppIcon(AppIcons.block, size: 16, color: context.colors.icon.success),
        const SizedBox(width: AppSpacing.xxs),
        Text(formatGroupedInteger(scheduledHeight), style: style),
      ],
    );
  }
}

class _MigrationViewScheduleButton extends StatelessWidget {
  const _MigrationViewScheduleButton({required this.onTap, super.key});

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 156,
      height: 28,
      child: AppButton(
        onPressed: onTap ?? () {},
        variant: AppButtonVariant.ghost,
        size: AppButtonSize.small,
        contentPadding: EdgeInsets.zero,
        child: SizedBox(
          width: 130,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Semantics(
              label: context.l10n.migrationMobileViewSchedule,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    context.l10n.migrationMobileViewSchedule,
                    style: AppTypography.labelLarge.copyWith(
                      color: context.colors.text.accent,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xxs),
                  AppIcon(
                    AppIcons.chevronForward,
                    size: 16,
                    color: context.colors.icon.regular,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MigrationSyncingContent extends StatelessWidget {
  const _MigrationSyncingContent({
    required this.compact,
    required this.segmentWeights,
    this.onViewSchedule,
  });

  final bool compact;
  final List<double> segmentWeights;
  final VoidCallback? onViewSchedule;

  @override
  Widget build(BuildContext context) {
    final dialDimension = compact ? 192.0 : 256.0;
    return Column(
      children: [
        SizedBox.square(
          dimension: dialDimension,
          child: Stack(
            alignment: Alignment.center,
            children: [
              CustomPaint(
                key: const ValueKey(
                  'mobile_ironwood_migration_sync_progress_ring',
                ),
                size: Size.square(dialDimension),
                painter: _MigrationRingPainter(
                  trackColor: context.colors.border.subtle,
                  activeColor: context.colors.border.subtle,
                  segmentWeights: segmentWeights,
                ),
              ),
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    context.l10n.migrationNextActionLabelNext,
                    style: AppTypography.bodyMedium.copyWith(
                      color: context.colors.text.secondary,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  const _MigrationSkeletonBar(width: 90, height: 18),
                  const SizedBox(height: AppSpacing.xs),
                  const _MigrationSkeletonBar(width: 110, height: 16),
                  const SizedBox(height: AppSpacing.xxs),
                  _MigrationViewScheduleButton(
                    key: const ValueKey('mobile_ironwood_view_schedule_button'),
                    onTap: onViewSchedule,
                  ),
                ],
              ),
            ],
          ),
        ),
        SizedBox(height: compact ? AppSpacing.sm : AppSpacing.md),
        _MigrationSummaryRows(
          first: _MigrationSkeletonValueRow(
            label: context.l10n.migrationSummaryLeftToMigrate,
            valueWidth: 90,
            accented: true,
          ),
          second: _MigrationSkeletonValueRow(
            label: context.l10n.migrationSummaryEstCompletion,
            valueWidth: 184,
          ),
        ),
        const Spacer(),
        Padding(
          padding: EdgeInsets.symmetric(
            vertical: compact ? AppSpacing.s : AppSpacing.base,
          ),
          child: Column(
            children: [
              AppIcon(
                AppIcons.loader,
                size: 24,
                color: context.colors.text.accent,
              ),
              SizedBox(height: compact ? AppSpacing.s : AppSpacing.md),
              Text(
                context.l10n.migrationMobileSyncingProgress,
                textAlign: TextAlign.center,
                style: AppTypography.bodyMedium.copyWith(
                  color: context.colors.text.accent,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _MigrationSkeletonValueRow extends StatelessWidget {
  const _MigrationSkeletonValueRow({
    required this.label,
    required this.valueWidth,
    this.accented = false,
  });

  final String label;
  final double valueWidth;
  final bool accented;

  @override
  Widget build(BuildContext context) {
    final labelStyle = AppTypography.labelLarge.copyWith(
      color: accented
          ? context.colors.text.accent
          : context.colors.text.primary,
      fontWeight: FontWeight.w400,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        const minimumBarWidth = 48.0;
        final labelPainter = TextPainter(
          text: TextSpan(
            text: label,
            style: withLocaleFontFallback(context, labelStyle),
          ),
          maxLines: 1,
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout();
        final maxLabelWidth = math.max(
          0.0,
          constraints.maxWidth - minimumBarWidth,
        );
        final labelWidth = math.min(labelPainter.width, maxLabelWidth);
        final barWidth = math.min(
          valueWidth,
          math.max(0.0, constraints.maxWidth - labelWidth),
        );
        return SizedBox(
          height: math.max(20, labelPainter.height),
          child: Row(
            children: [
              SizedBox(
                width: labelWidth,
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: labelStyle,
                ),
              ),
              const Spacer(),
              _MigrationSkeletonBar(width: barWidth, height: 16),
            ],
          ),
        );
      },
    );
  }
}

class _MigrationSkeletonBar extends StatefulWidget {
  const _MigrationSkeletonBar({required this.width, required this.height});

  final double width;
  final double height;

  @override
  State<_MigrationSkeletonBar> createState() => _MigrationSkeletonBarState();
}

class _MigrationSkeletonBarState extends State<_MigrationSkeletonBar>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    )..repeat();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller
        ..stop()
        ..value = 0;
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final base = context.colors.background.ground;
    final highlight = context.colors.border.subtle;
    final highlightWidth = widget.width * 0.45;
    return SizedBox(
      width: widget.width,
      height: widget.height,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadii.full),
        child: DecoratedBox(
          decoration: BoxDecoration(color: base),
          child: AnimatedBuilder(
            animation: _controller,
            builder: (context, _) {
              final left =
                  -highlightWidth +
                  _controller.value * (widget.width + highlightWidth);
              return Stack(
                fit: StackFit.expand,
                children: [
                  Positioned(
                    left: left,
                    top: 0,
                    bottom: 0,
                    width: highlightWidth,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: [
                            highlight.withValues(alpha: 0),
                            highlight,
                            highlight.withValues(alpha: 0),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _MigrationProgressSummary extends StatelessWidget {
  const _MigrationProgressSummary({
    required this.completedParts,
    required this.state,
    this.availableAmountText,
    this.leftToMigrateText,
    this.completionEstimateText,
    this.statusValueOverride,
  });

  final int completedParts;
  final _MigrationProgressState state;
  final String? availableAmountText;
  final String? leftToMigrateText;
  final String? completionEstimateText;
  final String? statusValueOverride;

  @override
  Widget build(BuildContext context) {
    return _MigrationSummaryRows(
      first: _MigrationValueRow(
        label: context.l10n.migrationSummaryLeftToMigrate,
        value:
            leftToMigrateText ??
            availableAmountText ??
            (completedParts == 0
                ? '100 ZEC' // l10n-ignore: amount format
                : '60 ZEC'), // l10n-ignore: preview fixture
        accented: true,
      ),
      second: _MigrationValueRow(
        label: context.l10n.migrationSummaryEstCompletion,
        value:
            statusValueOverride ??
            completionEstimateText ??
            switch (state) {
              _MigrationProgressState.syncing => context.l10n.commonSyncing,
              _MigrationProgressState.broadcasting =>
                context.l10n.migrationStatusDefaultButton,
              _MigrationProgressState.confirming =>
                context.l10n.migrationNextActionDetailWaitingForConfirmations,
              _MigrationProgressState.needsInput =>
                context.l10n.migrationMobileProgressYourConfirmation,
              _MigrationProgressState.readyToSubmit =>
                context.l10n.migrationMobileProgressScheduledReady,
              _ => context.l10n.migrationMobileProgressNextStep,
            },
      ),
    );
  }
}

class _MigrationSummaryRows extends StatelessWidget {
  const _MigrationSummaryRows({required this.first, required this.second});

  final Widget first;
  final Widget second;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
      child: Column(
        children: [
          first,
          const SizedBox(height: AppSpacing.sm),
          second,
        ],
      ),
    );
  }
}

class _MigrationProgressStatus extends StatelessWidget {
  const _MigrationProgressStatus({
    required this.state,
    required this.isHardware,
    required this.currentBatchNumber,
    this.bodyOverride,
  });

  final _MigrationProgressState state;
  final bool isHardware;
  final int currentBatchNumber;
  final String? bodyOverride;

  @override
  Widget build(BuildContext context) {
    final (icon, title, body) = switch (state) {
      _MigrationProgressState.syncing => (
        AppIcons.loader,
        context.l10n.migrationMobileProgressSyncingTitle,
        context.l10n.migrationMobileProgressSyncingBody,
      ),
      _MigrationProgressState.waitingNotificationsOn => (
        AppIcons.notificationBell,
        '~2 hrs 15 mins', // l10n-ignore: preview fixture
        context.l10n.migrationMobileProgressWaitingWindowBody,
      ),
      _MigrationProgressState.waitingNotificationsOff => (
        AppIcons.warningCircle,
        context.l10n.migrationMobileProgressNextStep,
        context.l10n.migrationMobileNextNotificationsOffBlock(
          123456, // l10n-ignore: preview fixture
          '~1 hr 30 mins', // l10n-ignore: preview fixture
        ),
      ),
      _MigrationProgressState.readyToSubmit => (
        AppIcons.migrationTimer,
        context.l10n.migrationMobileProgressReadyNow,
        context.l10n.migrationMobileNextReadyAuto,
      ),
      _MigrationProgressState.broadcasting => (
        AppIcons.notificationBell,
        isHardware
            ? context.l10n.migrationMobileProgressAllClearBatch(
                currentBatchNumber,
              )
            : context.l10n.migrationMobileProgressAllClear,
        '${context.l10n.migrationMobileNextExpectedIn('~2 hrs 15 mins')}\n' // l10n-ignore: preview fixture
            '${context.l10n.migrationMobileNextNotificationsOnLeave}',
      ),
      _MigrationProgressState.confirming => (
        AppIcons.migrationTimer,
        context.l10n.migrationNextActionDetailWaitingForConfirmations,
        context.l10n.migrationMobileNextConfirmationsArriving,
      ),
      _MigrationProgressState.needsInput => (
        AppIcons.migrationSign,
        context.l10n.migrationMobileProgressYourConfirmation,
        context.l10n.migrationMobileProgressBatchReady(1),
      ),
    };
    final waitingWithNotifications =
        state == _MigrationProgressState.waitingNotificationsOn;
    final notificationsOff =
        state == _MigrationProgressState.waitingNotificationsOff;
    final broadcasting = state == _MigrationProgressState.broadcasting;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.base),
      child: Column(
        children: [
          SizedBox.square(
            dimension: 24,
            child: Center(
              child: AppIcon(
                icon,
                size: notificationsOff ? 20 : 24,
                color: context.colors.icon.success,
              ),
            ),
          ),
          SizedBox(height: broadcasting ? AppSpacing.sm : AppSpacing.md),
          if (waitingWithNotifications) ...[
            Text(
              _migrationTimingFromBody(bodyOverride) ?? title,
              textAlign: TextAlign.center,
              style: AppTypography.bodyLarge.copyWith(
                color: context.colors.text.accent,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            Text(
              body,
              textAlign: TextAlign.center,
              style: AppTypography.bodyMedium.copyWith(
                color: context.colors.text.accent,
              ),
            ),
          ] else if (notificationsOff)
            Text(
              bodyOverride ?? body,
              textAlign: TextAlign.center,
              style: AppTypography.bodyMedium.copyWith(
                color: context.colors.text.accent,
              ),
            )
          else if (broadcasting) ...[
            Text(
              title,
              textAlign: TextAlign.center,
              style: AppTypography.labelLarge.copyWith(
                color: context.colors.text.accent,
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              bodyOverride ?? body,
              textAlign: TextAlign.center,
              style: AppTypography.bodyMediumStrong.copyWith(
                color: context.colors.text.accent,
              ),
            ),
          ] else ...[
            Text(
              title,
              textAlign: TextAlign.center,
              style: AppTypography.labelLarge.copyWith(
                color: context.colors.text.accent,
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              bodyOverride ?? body,
              textAlign: TextAlign.center,
              style: AppTypography.bodyMedium.copyWith(
                color: context.colors.text.secondary,
              ),
            ),
          ],
        ],
      ),
    );
  }

  String? _migrationTimingFromBody(String? value) {
    if (value == null || value.isEmpty) return null;
    final firstLine = value.split('\n').first.trim();
    return firstLine.replaceFirst(RegExp(r'\.$'), '');
  }
}

class _MigrationNeedsInputCard extends StatelessWidget {
  const _MigrationNeedsInputCard({
    this.message,
    this.actionLabel,
    this.batchLabel,
    this.batchValue,
    this.onAction,
    this.actionRunning = false,
  });

  final String? message;
  final String? actionLabel;
  final String? batchLabel;
  final String? batchValue;
  final VoidCallback? onAction;
  final bool actionRunning;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (message != null) ...[
          Text(
            message!,
            textAlign: TextAlign.center,
            style: AppTypography.bodyMedium.copyWith(
              color: context.colors.text.secondary,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
        ],
        if (batchLabel != null || batchValue != null) ...[
          _MigrationPreviewCard(
            child: _MigrationValueRow(
              icon: AppIcons.checkCircle,
              label: batchLabel ?? context.l10n.migrationMobileActionBatch(1),
              value:
                  batchValue ?? '40 ZEC (30%)', // l10n-ignore: preview fixture
              emphasized: true,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
        ] else if (actionLabel == null) ...[
          _MigrationPreviewCard(
            child: _MigrationValueRow(
              icon: AppIcons.checkCircle,
              label: context.l10n.migrationMobileActionBatch(1),
              value: '40 ZEC (30%)', // l10n-ignore: preview fixture
              emphasized: true,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
        ],
        AppButton(
          key: const ValueKey('mobile_ironwood_keystone_batch_sign_button'),
          expand: true,
          constrainContent: true,
          height: 50,
          onPressed: actionRunning ? null : onAction ?? () {},
          leading: actionRunning
              ? AppIcon(
                  AppIcons.loader,
                  semanticLabel: context.l10n.migrationMobileActionInProgress,
                )
              : null,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              actionLabel ?? context.l10n.migrationMobileActionSignBatch(1),
            ),
          ),
        ),
      ],
    );
  }
}

class _PreparationCompleteModalBody extends StatelessWidget {
  const _PreparationCompleteModalBody({this.onDone});

  final VoidCallback? onDone;

  @override
  Widget build(BuildContext context) {
    final contentHeight = (MediaQuery.sizeOf(context).height - 112).clamp(
      420.0,
      470.0,
    );
    return SizedBox(
      height: contentHeight,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            context.l10n.migrationMobilePrepDoneTitle,
            textAlign: TextAlign.center,
            style: AppTypography.headlineLarge.copyWith(
              color: context.colors.text.accent,
            ),
          ),
          const SizedBox(height: AppSpacing.s),
          Text(
            context.l10n.migrationMobilePrepDoneBody,
            textAlign: TextAlign.center,
            style: AppTypography.bodyMedium.copyWith(
              color: context.colors.text.secondary,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          const Expanded(
            child: Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: _AnimatedMigrationWaitLoop(),
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          AppButton(
            expand: true,
            height: 50,
            onPressed: onDone ?? () {},
            child: Text(context.l10n.commonDone),
          ),
        ],
      ),
    );
  }
}

class _AnimatedMigrationWaitLoop extends StatefulWidget {
  const _AnimatedMigrationWaitLoop();

  @override
  State<_AnimatedMigrationWaitLoop> createState() =>
      _AnimatedMigrationWaitLoopState();
}

class _AnimatedMigrationWaitLoopState extends State<_AnimatedMigrationWaitLoop>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 30),
    )..repeat();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.stop();
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: 298,
      child: Stack(
        fit: StackFit.expand,
        children: [
          RotationTransition(
            key: const ValueKey('mobile_ironwood_preparation_complete_orbit'),
            turns: _controller,
            child: CustomPaint(
              painter: _MigrationWaitLoopPainter(
                lineColor: context.colors.text.accent,
                successColor: context.colors.icon.success,
                labelStyle: AppTypography.bodyLarge.copyWith(
                  fontWeight: FontWeight.w600,
                ),
                waitHighlight: context.l10n.migrationMobileWaitLoopWait,
                waitLine: context.l10n.migrationMobileWaitLoopWaitLine(
                  context.l10n.migrationMobileWaitLoopWait,
                ),
                signHighlight: context.l10n.migrationMobileWaitLoopSign,
                signLine: context.l10n.migrationMobileWaitLoopSignLine(
                  context.l10n.migrationMobileWaitLoopSign,
                ),
              ),
            ),
          ),
          Center(
            key: const ValueKey('mobile_ironwood_preparation_complete_center'),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                AppIcon(
                  AppIcons.history,
                  size: 24,
                  color: context.colors.text.secondary,
                ),
                const SizedBox(height: AppSpacing.s),
                SizedBox(
                  width: 177,
                  child: Text(
                    context.l10n.migrationMobileWaitLoopCaption,
                    textAlign: TextAlign.center,
                    style: AppTypography.bodyMedium.copyWith(
                      color: context.colors.text.secondary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The amount shown on a finished migration.
///
/// Single rule on purpose. The dedicated completion route and the status
/// screen's completion branch both render the same result, and the completion
/// provider publishes its own total for routing — three places that could
/// otherwise disagree about what the user migrated.
String migrationCompletedAmountText(
  rust_sync.MigrationStatus status, {
  required String fallbackAmountText,
}) {
  final total = status.parts.isNotEmpty
      ? status.parts.fold<BigInt>(
          BigInt.zero,
          (sum, part) => sum + part.valueZatoshi,
        )
      : status.targetValuesZatoshi.fold<BigInt>(
          BigInt.zero,
          (sum, value) => sum + value,
        );
  final text = total > BigInt.zero
      ? ZecAmount.fromZatoshi(total).compactBalance.amountText
      : fallbackAmountText;
  return '$text ZEC'; // l10n-ignore: amount format
}

/// The finished-migration result, with the behaviour that has to accompany it.
///
/// Owns marking the completion seen so the dedicated route and the status
/// screen cannot drift apart on when a result stops being re-shown. The two
/// reach this surface under different conditions — the route because home
/// found an unseen completion, the status screen because the run it is already
/// showing finished — but once here they must behave identically.
class _MigrationCompleteSurface extends ConsumerStatefulWidget {
  const _MigrationCompleteSurface({
    required this.status,
    required this.onDone,
    required this.fallbackAmountText,
  });

  final rust_sync.MigrationStatus status;
  final VoidCallback onDone;
  final String fallbackAmountText;

  @override
  ConsumerState<_MigrationCompleteSurface> createState() =>
      _MigrationCompleteSurfaceState();
}

class _MigrationCompleteSurfaceState
    extends ConsumerState<_MigrationCompleteSurface> {
  bool _seenRecorded = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_markCompletionSeen());
    });
  }

  Future<void> _markCompletionSeen() async {
    if (_seenRecorded || !mounted) return;
    _seenRecorded = true;
    final accountUuid = ref.read(accountProvider).value?.activeAccountUuid;
    if (accountUuid == null) return;
    // Prefer the identity the completion provider itself published. Recomputing
    // it from this status can disagree with the status the provider read, and a
    // key that never matches leaves the run forever unseen, so home would route
    // back to the result on every return. Only trust it for the account on
    // screen: a reloading provider keeps serving its previous value, so right
    // after an account switch the published identity can still be the account
    // the user left.
    final publishedValue = ref.read(ironwoodMigrationCompletionProvider).value;
    final published = publishedValue?.accountUuid == accountUuid
        ? publishedValue
        : null;
    final network =
        published?.network ?? ref.read(ironwoodMigrationInputsProvider).network;
    final completionId =
        published?.completionId ?? ironwoodMigrationCompletionId(widget.status);
    try {
      await ref
          .read(ironwoodMigrationCompletionStoreProvider)
          .markSeen(
            network: network,
            accountUuid: accountUuid,
            completionId: completionId,
          );
    } catch (_) {
      return;
    }
    if (!mounted) return;
    ref.invalidate(ironwoodMigrationCompletionProvider);
  }

  @override
  Widget build(BuildContext context) {
    return _MigrationCompletePreview(
      hasRemainder:
          ref.watch(optionalOrchardMigrationProvider).asData?.value != null,
      amountText: hideAmountIfPrivacyMode(
        migrationCompletedAmountText(
          widget.status,
          fallbackAmountText: widget.fallbackAmountText,
        ),
        privacyModeEnabled: ref.watch(privacyModeProvider),
        denomination: 'ZEC', // l10n-ignore: currency ticker
      ),
      onDone: widget.onDone,
    );
  }
}

const _previewUpgradeStop = IronwoodMigrationUpgradeStop(
  migratedAmountText: '2.10 ZEC', // l10n-ignore: preview fixture
  remainingAmountText: '3.40 ZEC', // l10n-ignore: preview fixture
  completedParts: 7,
  totalParts: 20,
);

/// Result for a run the network upgrade stopped; the live status uses it too.
class _MigrationUpgradeStoppedView extends StatelessWidget {
  const _MigrationUpgradeStoppedView({
    required this.stop,
    this.completedSegments,
    this.segmentValuesZatoshi,
    this.onMoveRemaining,
    this.onBack,
  });

  final IronwoodMigrationUpgradeStop stop;
  final Set<int>? completedSegments;
  final List<BigInt>? segmentValuesZatoshi;
  final VoidCallback? onMoveRemaining;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final segments = math.max(1, stop.totalParts);
    final usesLargeText = MediaQuery.textScalerOf(context).scale(1) > 1;
    final body = Text(
      context.l10n.migrationUpgradeStopBody,
      textAlign: TextAlign.center,
      style: AppTypography.bodyMedium.copyWith(color: colors.text.secondary),
    );
    final summary = _MigrationSummaryRows(
      first: _MigrationValueRow(
        label: context.l10n.migrationUpgradeStopMovedLabel,
        value: stop.migratedAmountText,
      ),
      second: _MigrationValueRow(
        label: context.l10n.migrationUpgradeStopRemainingLabel,
        value: stop.remainingAmountText,
        accented: true,
      ),
    );
    final message = Semantics(
      liveRegion: true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AppIcon(AppIcons.warning, size: 20, color: colors.icon.warning),
          const SizedBox(height: AppSpacing.xs),
          Text(
            context.l10n.migrationUpgradeStopRingMessage,
            textAlign: TextAlign.center,
            style: AppTypography.bodyMediumStrong.copyWith(
              color: colors.text.accent,
            ),
          ),
        ],
      ),
    );
    Widget ring(double dimension) => SizedBox.square(
      dimension: dimension,
      child: Stack(
        alignment: Alignment.center,
        children: [
          _AnimatedMigrationAttentionRing(
            dimension: dimension,
            segmentWeights: _normalizedMigrationRingWeights(
              segments: segments,
              valuesZatoshi: segmentValuesZatoshi,
            ),
            completedSegments:
                completedSegments ??
                {
                  for (
                    var index = 0;
                    index < stop.completedParts.clamp(0, segments);
                    index++
                  )
                    index,
                },
            awaitingSegments: const {},
            highlightedSegments: const {},
          ),
          // Large text shrinks the message to stay inside the ring.
          if (usesLargeText)
            SizedBox.square(
              dimension: dimension * 0.7,
              child: FittedBox(fit: BoxFit.scaleDown, child: message),
            )
          else
            message,
        ],
      ),
    );
    return _MigrationPreviewPage(
      navTitle: context.l10n.migrationFlowTitle,
      onBack: onBack,
      contentGap: AppSpacing.md,
      // Large text scrolls the page rather than shrinking the ring away.
      scrollableContent: usesLargeText,
      bottom: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!usesLargeText) ...[body, const SizedBox(height: AppSpacing.md)],
          AppButton(
            key: const ValueKey('mobile_ironwood_upgrade_stop_move_remaining'),
            expand: true,
            height: 50,
            growWithContent: true,
            constrainContent: true,
            onPressed: onMoveRemaining,
            child: Text(
              context.l10n.migrationUpgradeStopMoveRemainingLabel,
              textAlign: TextAlign.center,
            ),
          ),
        ],
      ),
      child: usesLargeText
          ? Column(
              children: [
                ring(
                  math.min(
                    256.0,
                    MediaQuery.sizeOf(context).width - 2 * kMobilePageMargin,
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                summary,
                const SizedBox(height: AppSpacing.md),
                body,
              ],
            )
          : Column(
              children: [
                // The ring shrinks on short screens so the page never scrolls.
                Flexible(
                  child: LayoutBuilder(
                    builder: (context, constraints) => ring(
                      math.min(
                        256.0,
                        math.min(constraints.maxHeight, constraints.maxWidth),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                summary,
              ],
            ),
    );
  }
}

class _MigrationCompletePreview extends StatelessWidget {
  const _MigrationCompletePreview({
    required this.amountText,
    this.onDone,
    this.hasRemainder = false,
  });

  final bool hasRemainder;

  /// Required, and never empty. A placeholder default here would be a sample
  /// amount rendered to a real user as their migration result; an empty one
  /// leaves the headline with a blank line where the total belongs. Preview
  /// call sites pass their own sample.
  final String amountText;
  final VoidCallback? onDone;

  @override
  Widget build(BuildContext context) {
    return _MigrationPreviewPage(
      navTitle: context.l10n.migrationMobileCompleteTitle,
      onBack: onDone,
      backgroundColor: const Color(0xFF007F49),
      navForegroundColor: const Color(0xFFFFFFFF),
      bottom: Semantics(
        button: true,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onDone ?? () {},
          child: Container(
            height: 50,
            decoration: BoxDecoration(
              color: const Color(0xFFF7F7F7),
              borderRadius: BorderRadius.circular(AppRadii.full),
            ),
            alignment: Alignment.center,
            child: Text(
              context.l10n.commonDone,
              style: AppTypography.labelLarge.copyWith(
                color: const Color(0xFF1B1F1F),
              ),
            ),
          ),
        ),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const SizedBox.square(
            dimension: 256,
            child: Image(
              image: AssetImage(
                'assets/illustrations/ironwood_migration_done_coins.webp',
              ),
              fit: BoxFit.contain,
            ),
          ),
          const SizedBox(height: AppSpacing.xl),
          Text(
            context.l10n.migrationMobileCompleteHeading(amountText),
            textAlign: TextAlign.center,
            style: AppTypography.displayLarge.copyWith(
              color: const Color(0xFFFFFFFF),
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            hasRemainder
                ? context.l10n.migrationCompleteRemainder
                : context.l10n.migrationMobileCompleteBody,
            textAlign: TextAlign.center,
            style: AppTypography.bodyMedium.copyWith(
              color: const Color(0xFFFFFFFF),
            ),
          ),
        ],
      ),
    );
  }
}

class _MigrationHomeAttentionPreview extends StatelessWidget {
  const _MigrationHomeAttentionPreview({
    this.showModal = false,
    this.kind = MobileIronwoodMigrationAttentionKind.signature,
    this.count = 2,
  });

  final bool showModal;
  final MobileIronwoodMigrationAttentionKind kind;
  final int count;

  @override
  Widget build(BuildContext context) {
    final background = _MigrationPreviewPage(
      navTitle: 'Wallet 1', // l10n-ignore: preview fixture
      contentGap: AppSpacing.md,
      child: Column(
        children: [
          _MigrationPreviewCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.l10n.activityBalanceIronwood,
                  style: AppTypography.labelLarge.copyWith(
                    color: context.colors.text.secondary,
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                Text(
                  r'$1,200.12', // l10n-ignore: preview fixture
                  style: AppTypography.displayLarge.copyWith(
                    color: context.colors.text.accent,
                  ),
                ),
                Text(
                  '40.01 ZEC', // l10n-ignore: preview fixture
                  style: AppTypography.bodyMedium.copyWith(
                    color: context.colors.text.secondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          MobileIronwoodMigrationBanner(
            inProgress: false,
            attentionKind: kind,
            actionNeededCount: count,
            remainingText: null,
            onTap: () {},
          ),
          const SizedBox(height: AppSpacing.md),
          Align(
            alignment: Alignment.centerLeft,
            child: Text(
              context.l10n.homeRecentActivity,
              style: AppTypography.bodyLarge.copyWith(
                color: context.colors.text.accent,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          _MigrationValueRow(
            icon: AppIcons.history,
            label: context.l10n.commonReceived,
            value: '+31.10 ZEC', // l10n-ignore: preview fixture
          ),
        ],
      ),
    );
    if (!showModal) return background;
    return _MigrationModalPreview(
      background: background,
      child: MobileIronwoodMigrationAttentionSheetBody(
        kind: kind,
        count: count,
        onOpenMigration: () {},
        onLater: () {},
      ),
    );
  }
}

class _MigrationKeystoneHelpPreview extends StatelessWidget {
  const _MigrationKeystoneHelpPreview();

  @override
  Widget build(BuildContext context) {
    final background = _MigrationPreviewPage(
      navTitle: context.l10n.commonStepOneOfTwo,
      bottom: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppButton(
            expand: true,
            height: 50,
            onPressed: () {},
            child: Text(context.l10n.commonNextStep),
          ),
          const SizedBox(height: AppSpacing.s),
          AppButton(
            expand: true,
            height: 50,
            variant: AppButtonVariant.ghost,
            onPressed: () {},
            child: Text(context.l10n.commonCancel),
          ),
        ],
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            context.l10n.commonScanWithKeystone,
            style: appSerifDisplayStyle(color: context.colors.text.accent),
          ),
          const SizedBox(height: AppSpacing.base),
          DecoratedBox(
            decoration: BoxDecoration(
              color: const Color(0xFFFFFFFF),
              borderRadius: BorderRadius.circular(AppRadii.medium),
            ),
            child: const SizedBox.square(
              dimension: 236,
              child: Center(
                child: AppIcon(
                  AppIcons.qr,
                  size: 184,
                  color: Color(0xFF000000),
                ),
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.base),
          Text(
            context.l10n.migrationMobileKeystoneHelpPrompt,
            textAlign: TextAlign.center,
            style: AppTypography.bodyMedium.copyWith(
              color: context.colors.text.primary,
            ),
          ),
        ],
      ),
    );
    return _MigrationModalPreview(
      background: background,
      child: MobileIronwoodKeystoneScanHelpBody(onConfirm: () {}),
    );
  }
}

class _MigrationModalPreview extends StatelessWidget {
  const _MigrationModalPreview({
    required this.background,
    required this.child,
    this.animateEntry = false,
  });

  final Widget background;
  final Widget child;
  final bool animateEntry;

  @override
  Widget build(BuildContext context) {
    final modal = MobileModalScaffold(
      title: '',
      showTitle: false,
      showClose: false,
      onClose: _noopMigrationPreviewAction,
      child: child,
    );
    return MobileModalOverlay(
      background: background,
      child: !animateEntry || MediaQuery.disableAnimationsOf(context)
          ? modal
          : TweenAnimationBuilder<double>(
              tween: Tween(begin: 1, end: 0),
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeOutCubic,
              builder: (context, progress, child) => Transform.translate(
                offset: Offset(0, 96 * progress),
                child: child,
              ),
              child: modal,
            ),
    );
  }
}

class _MigrationPreviewCard extends StatelessWidget {
  const _MigrationPreviewCard({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.md,
      ),
      decoration: BoxDecoration(
        color: context.colors.background.ground,
        borderRadius: BorderRadius.circular(AppRadii.large),
        border: Border.all(color: context.colors.border.subtle),
        boxShadow: mobileSurfaceShadows(context.colors),
      ),
      child: child,
    );
  }
}

class _MigrationIconTextRow extends StatelessWidget {
  const _MigrationIconTextRow({required this.icon, required this.text});

  final String icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AppIcon(icon, size: 20, color: context.colors.text.accent),
        const SizedBox(width: AppSpacing.s),
        Expanded(
          child: Text(
            text,
            style: AppTypography.bodyMedium.copyWith(
              color: context.colors.text.primary,
            ),
          ),
        ),
      ],
    );
  }
}

class _MigrationValueRow extends StatelessWidget {
  const _MigrationValueRow({
    required this.label,
    required this.value,
    this.emphasized = false,
    this.accented = false,
    this.icon,
  });

  final String? icon;
  final String label;
  final String value;
  final bool emphasized;
  final bool accented;

  @override
  Widget build(BuildContext context) {
    final style =
        (emphasized
                ? AppTypography.labelLarge
                : AppTypography.labelLarge.copyWith(
                    fontWeight: FontWeight.w400,
                  ))
            .copyWith(
              color: emphasized || accented
                  ? context.colors.text.accent
                  : context.colors.text.primary,
            );
    final labelText = Text(label, style: style);
    // Label and value share a line while they fit; with large text the value
    // wraps below the label rather than either being cut off.
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 20),
      child: Center(
        // Full width, so spaceBetween puts the value at the trailing edge.
        child: SizedBox(
          width: double.infinity,
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (icon == null)
                labelText
              else
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AppIcon(
                      icon!,
                      size: 20,
                      color: emphasized || accented
                          ? context.colors.text.accent
                          : context.colors.text.primary,
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Flexible(child: labelText),
                  ],
                ),
              Text(value, textAlign: TextAlign.end, style: style),
            ],
          ),
        ),
      ),
    );
  }
}

class _AnimatedMigrationAttentionRing extends StatefulWidget {
  const _AnimatedMigrationAttentionRing({
    required this.dimension,
    required this.segmentWeights,
    required this.completedSegments,
    required this.awaitingSegments,
    required this.highlightedSegments,
  });

  final double dimension;
  final List<double> segmentWeights;
  final Set<int> completedSegments;
  final Set<int> awaitingSegments;
  final Set<int> highlightedSegments;

  @override
  State<_AnimatedMigrationAttentionRing> createState() =>
      _AnimatedMigrationAttentionRingState();
}

class _AnimatedMigrationAttentionRingState
    extends State<_AnimatedMigrationAttentionRing>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _opacity;
  bool _reducedMotion = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
      value: 0,
    );
    _opacity = Tween<double>(
      begin: 0.68,
      end: 1,
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeInOut));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reducedMotion = MediaQuery.disableAnimationsOf(context);
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant _AnimatedMigrationAttentionRing oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncAnimation();
  }

  void _syncAnimation() {
    if (_reducedMotion || widget.highlightedSegments.isEmpty) {
      _controller.stop();
      _controller.value = 1;
      return;
    }
    if (!_controller.isAnimating) {
      _controller.value = 0;
      _controller.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _opacity,
      builder: (context, _) => CustomPaint(
        key: const ValueKey('mobile_ironwood_migration_attention_ring'),
        size: Size.square(widget.dimension),
        painter: _MigrationRingPainter(
          trackColor: context.colors.border.subtle,
          activeColor: context.colors.border.utilityPositiveStrong,
          segmentWeights: widget.segmentWeights,
          completedSegments: widget.completedSegments,
          awaitingSegments: widget.awaitingSegments,
          highlightedSegments: widget.highlightedSegments,
          highlightColor: context.colors.text.accent,
          highlightOutlineColor: context.colors.background.window,
          highlightOpacity: _reducedMotion ? 1 : _opacity.value,
        ),
      ),
    );
  }
}

/// Opacity the design uses for a broadcast part that is still confirming.
const double _awaitingSegmentOpacity = 0.5;

class _MigrationRingPainter extends CustomPainter {
  const _MigrationRingPainter({
    required this.trackColor,
    required this.activeColor,
    required this.segmentWeights,
    this.completedSegments = const {},
    this.awaitingSegments = const {},
    this.highlightedSegments = const {},
    this.highlightColor,
    this.highlightOutlineColor,
    this.highlightOpacity = 1,
  });

  final Color trackColor;
  final Color activeColor;
  final List<double> segmentWeights;
  final Set<int> completedSegments;

  /// Parts already broadcast but still waiting for their confirmations. They
  /// are past the point the user can influence, yet not final, so they read as
  /// a dimmed form of the completed colour rather than as untouched track.
  final Set<int> awaitingSegments;
  final Set<int> highlightedSegments;
  final Color? highlightColor;
  final Color? highlightOutlineColor;
  final double highlightOpacity;
  final double visibleSegmentGap = 4;
  final double highlightedSegmentOffset = 3.5;
  final double highlightedOuterOutlineWidth = 18;
  final double highlightedOutlineWidth = 16;

  int get segments => segmentWeights.length;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = math.min(size.width, size.height) / 2 - 7;
    final rect = Rect.fromCircle(center: center, radius: radius);
    final highlightedRect = Rect.fromCircle(
      center: center,
      radius: radius + highlightedSegmentOffset,
    );
    const strokeWidth = 12.0;
    final segmentPitch = math.pi * 2 / segments;
    final roundCapGap = (strokeWidth + math.max(0, visibleSegmentGap)) / radius;
    // A round cap grows the segment by half a stroke at each end, so a dense
    // ring cannot afford one without swallowing the gap. Those rings keep the
    // tighter butt-cap gap and get their corners rounded by path instead, so
    // the segments stay soft without eating into the separation.
    final useRoundCaps = segments == 1 || roundCapGap <= segmentPitch * 0.8;
    final gap = segments == 1
        ? 0.0
        : useRoundCaps
        ? roundCapGap
        : math.min(
            math.max(0, visibleSegmentGap) / radius,
            segmentPitch * 0.35,
          );
    final sweepBudget = math.max(0.0, math.pi * 2 - segments * gap);
    var cursor = -math.pi / 2;
    for (var index = 0; index < segments; index++) {
      final segmentSweep = segmentWeights[index] * sweepBudget;
      final start = cursor + gap / 2;
      final highlighted = highlightedSegments.contains(index);
      final segmentRect = highlighted ? highlightedRect : rect;
      final segmentRadius = highlighted
          ? radius + highlightedSegmentOffset
          : radius;
      if (highlighted && highlightOutlineColor != null) {
        if (highlightColor != null) {
          _paintSegment(
            canvas: canvas,
            center: center,
            rect: highlightedRect,
            radius: radius + highlightedSegmentOffset,
            strokeWidth: highlightedOuterOutlineWidth,
            startAngle: start,
            sweepAngle: segmentSweep,
            roundCaps: useRoundCaps,
            color: highlightColor!.withValues(alpha: 0.88),
          );
        }
        _paintSegment(
          canvas: canvas,
          center: center,
          rect: highlightedRect,
          radius: radius + highlightedSegmentOffset,
          strokeWidth: highlightedOutlineWidth,
          startAngle: start,
          sweepAngle: segmentSweep,
          roundCaps: useRoundCaps,
          color: highlightOutlineColor!,
        );
      }
      _paintSegment(
        canvas: canvas,
        center: center,
        rect: segmentRect,
        radius: segmentRadius,
        strokeWidth: strokeWidth,
        startAngle: start,
        sweepAngle: segmentSweep,
        roundCaps: useRoundCaps,
        color: completedSegments.contains(index)
            ? activeColor
            : awaitingSegments.contains(index)
            ? activeColor.withValues(alpha: _awaitingSegmentOpacity)
            : highlighted
            ? (highlightColor ?? activeColor).withValues(
                alpha: highlightOpacity,
              )
            : trackColor,
      );
      cursor += segmentSweep + gap;
    }
  }

  void _paintSegment({
    required Canvas canvas,
    required Offset center,
    required Rect rect,
    required double radius,
    required double strokeWidth,
    required double startAngle,
    required double sweepAngle,
    required bool roundCaps,
    required Color color,
  }) {
    if (roundCaps) {
      canvas.drawArc(
        rect,
        startAngle,
        sweepAngle,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeWidth = strokeWidth
          ..color = color,
      );
      return;
    }
    final path = _roundedSegmentPath(
      center: center,
      radius: radius,
      strokeWidth: strokeWidth,
      startAngle: startAngle,
      sweepAngle: sweepAngle,
    );
    if (path == null) {
      // Degenerate geometry (a hairline sweep) has no corner to round; drawing
      // the plain arc still keeps the segment on screen.
      canvas.drawArc(
        rect,
        startAngle,
        sweepAngle,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.butt
          ..strokeWidth = strokeWidth
          ..color = color,
      );
      return;
    }
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.fill
        ..isAntiAlias = true
        ..color = color,
    );
  }

  @override
  bool shouldRepaint(_MigrationRingPainter oldDelegate) {
    return trackColor != oldDelegate.trackColor ||
        activeColor != oldDelegate.activeColor ||
        !_sameDoubleList(segmentWeights, oldDelegate.segmentWeights) ||
        completedSegments != oldDelegate.completedSegments ||
        awaitingSegments != oldDelegate.awaitingSegments ||
        highlightedSegments != oldDelegate.highlightedSegments ||
        highlightColor != oldDelegate.highlightColor ||
        highlightOutlineColor != oldDelegate.highlightOutlineColor ||
        highlightOpacity != oldDelegate.highlightOpacity ||
        visibleSegmentGap != oldDelegate.visibleSegmentGap ||
        highlightedSegmentOffset != oldDelegate.highlightedSegmentOffset ||
        highlightedOuterOutlineWidth !=
            oldDelegate.highlightedOuterOutlineWidth ||
        highlightedOutlineWidth != oldDelegate.highlightedOutlineWidth;
  }
}

/// Builds one ring segment as a filled annular wedge with rounded corners.
///
/// A stroked arc can only be capped `round` (which extends past the arc ends by
/// half a stroke, closing the gap on a dense ring) or `butt` (which leaves hard
/// square corners). This keeps the exact footprint of the `butt` arc — the band
/// between `radius ± strokeWidth / 2` across `sweepAngle` — and rounds the four
/// corners inward, so the visible gap can only grow, never shrink.
///
/// The corner radius is the largest that fits both the stroke and the inner
/// arc, so a sparse-but-dense ring reads as a near-stadium while a very tight
/// ring degrades to a gently softened rectangle. Returns null when the wedge is
/// too degenerate to round.
Path? _roundedSegmentPath({
  required Offset center,
  required double radius,
  required double strokeWidth,
  required double startAngle,
  required double sweepAngle,
}) {
  if (!sweepAngle.isFinite || sweepAngle <= 0 || strokeWidth <= 0) return null;
  final halfStroke = strokeWidth / 2;
  final outerRadius = radius + halfStroke;
  final innerRadius = radius - halfStroke;
  if (innerRadius <= 0) return null;

  // `0.45` rather than `0.5` keeps a sliver of inner edge, so the two inner
  // corner arcs never meet and invert the path.
  final cornerRadius = math.min(halfStroke, sweepAngle * innerRadius * 0.45);
  if (cornerRadius <= 0.01) return null;

  final outerCornerAngle = cornerRadius / outerRadius;
  final innerCornerAngle = cornerRadius / innerRadius;
  final outerSweep = sweepAngle - outerCornerAngle * 2;
  final innerSweep = sweepAngle - innerCornerAngle * 2;
  if (outerSweep <= 0 || innerSweep <= 0) return null;

  final endAngle = startAngle + sweepAngle;
  final corner = Radius.circular(cornerRadius);
  Offset polar(double angle, double distance) =>
      center + Offset(math.cos(angle) * distance, math.sin(angle) * distance);

  final outerStart = polar(startAngle + outerCornerAngle, outerRadius);
  final outerEndCorner = polar(endAngle, outerRadius - cornerRadius);
  final innerEndCorner = polar(endAngle, innerRadius + cornerRadius);
  final innerEnd = polar(endAngle - innerCornerAngle, innerRadius);
  final innerStartCorner = polar(startAngle, innerRadius + cornerRadius);
  final outerStartCorner = polar(startAngle, outerRadius - cornerRadius);

  // Traced clockwise: outer arc, trailing radial edge, inner arc back, leading
  // radial edge, with a quarter-turn corner arc at each of the four joins.
  final path = Path()..moveTo(outerStart.dx, outerStart.dy);
  path.arcTo(
    Rect.fromCircle(center: center, radius: outerRadius),
    startAngle + outerCornerAngle,
    outerSweep,
    false,
  );
  path.arcToPoint(outerEndCorner, radius: corner);
  path.lineTo(innerEndCorner.dx, innerEndCorner.dy);
  path.arcToPoint(innerEnd, radius: corner);
  path.arcTo(
    Rect.fromCircle(center: center, radius: innerRadius),
    endAngle - innerCornerAngle,
    -innerSweep,
    false,
  );
  path.arcToPoint(innerStartCorner, radius: corner);
  path.lineTo(outerStartCorner.dx, outerStartCorner.dy);
  path.arcToPoint(outerStart, radius: corner);
  path.close();
  return path;
}

List<double> _normalizedMigrationRingWeights({
  required int segments,
  required List<BigInt>? valuesZatoshi,
}) {
  final safeSegments = math.max(1, segments);
  List<double> equalWeights() =>
      List<double>.filled(safeSegments, 1 / safeSegments);
  if (valuesZatoshi == null ||
      valuesZatoshi.length != safeSegments ||
      valuesZatoshi.any((value) => value <= BigInt.zero)) {
    return equalWeights();
  }
  final total = valuesZatoshi.fold<BigInt>(
    BigInt.zero,
    (sum, value) => sum + value,
  );
  if (total <= BigInt.zero) return equalWeights();
  final totalDouble = total.toDouble();
  if (!totalDouble.isFinite || totalDouble <= 0) return equalWeights();
  return [for (final value in valuesZatoshi) value.toDouble() / totalDouble];
}

bool _sameDoubleList(List<double> first, List<double> second) {
  if (first.length != second.length) return false;
  for (var index = 0; index < first.length; index++) {
    if (first[index] != second[index]) return false;
  }
  return true;
}

class _MigrationWaitLoopPainter extends CustomPainter {
  const _MigrationWaitLoopPainter({
    required this.lineColor,
    required this.successColor,
    required this.labelStyle,
    required this.waitLine,
    required this.waitHighlight,
    required this.signLine,
    required this.signHighlight,
  });

  final Color lineColor;
  final Color successColor;
  final TextStyle labelStyle;
  final String waitLine;
  final String waitHighlight;
  final String signLine;
  final String signHighlight;

  @override
  void paint(Canvas canvas, Size size) {
    final loopRect = Rect.fromCircle(
      center: size.center(Offset.zero),
      radius: 132,
    );
    const dash = 3.5;
    const gap = 4.5;
    final cycle = dash + gap;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round
      ..color = lineColor;

    void drawDashedArc(double startAngle, double sweepAngle) {
      final path = Path()..addArc(loopRect, startAngle, sweepAngle);
      final metric = path.computeMetrics().first;
      var distance = 0.0;
      while (distance < metric.length) {
        final start = distance;
        final end = math.min(metric.length, distance + dash);
        canvas.drawPath(metric.extractPath(start, end), paint);
        distance += cycle;
      }
    }

    final topSegments = _arcSegments(
      waitLine,
      waitHighlight,
      successColor,
      lineColor,
    );
    final bottomSegments = _arcSegments(
      signLine,
      signHighlight,
      successColor,
      lineColor,
    );
    const textRadius = 131.0;
    const labelClearance = 12.0;
    final clearanceAngle = labelClearance / textRadius;
    final topHalfAngle = _measureArcTextAdvance(topSegments) / textRadius / 2;
    final bottomHalfAngle =
        _measureArcTextAdvance(bottomSegments) / textRadius / 2;
    final rightArcStart = -math.pi / 2 + topHalfAngle + clearanceAngle;
    final rightArcEnd = math.pi / 2 - bottomHalfAngle - clearanceAngle;
    final leftArcStart = math.pi / 2 + bottomHalfAngle + clearanceAngle;
    final leftArcEnd = math.pi * 3 / 2 - topHalfAngle - clearanceAngle;

    // Derive the side arcs from the rendered label widths. The lower label is
    // substantially longer, so fixed angles can let its first or last glyphs
    // collide with the dashed stroke.
    drawDashedArc(rightArcStart, rightArcEnd - rightArcStart);
    drawDashedArc(leftArcStart, leftArcEnd - leftArcStart);

    void drawArrow(double angle) {
      final center = loopRect.center;
      final point = Offset(
        center.dx + math.cos(angle) * loopRect.width / 2,
        center.dy + math.sin(angle) * loopRect.height / 2,
      );
      final tangent = Offset(-math.sin(angle), math.cos(angle));
      final normal = Offset(math.cos(angle), math.sin(angle));
      final arrowPath = Path()
        ..moveTo(point.dx, point.dy)
        ..lineTo(
          point.dx - tangent.dx * 6 + normal.dx * 6,
          point.dy - tangent.dy * 6 + normal.dy * 6,
        )
        ..moveTo(point.dx, point.dy)
        ..lineTo(
          point.dx - tangent.dx * 6 - normal.dx * 6,
          point.dy - tangent.dy * 6 - normal.dy * 6,
        );
      canvas.drawPath(arrowPath, paint);
    }

    drawArrow(rightArcEnd);
    drawArrow(leftArcEnd);

    _paintArcText(
      canvas,
      center: loopRect.center,
      radius: textRadius,
      centerAngle: -math.pi / 2,
      clockwise: true,
      segments: topSegments,
    );
    _paintArcText(
      canvas,
      center: loopRect.center,
      radius: textRadius,
      centerAngle: math.pi / 2,
      clockwise: false,
      segments: bottomSegments,
    );
  }

  double _measureArcTextAdvance(List<_MigrationArcTextSegment> segments) {
    var totalAdvance = 0.0;
    for (final segment in segments) {
      for (final rune in segment.text.runes) {
        final painter = TextPainter(
          text: TextSpan(text: String.fromCharCode(rune), style: labelStyle),
          textDirection: TextDirection.ltr,
        )..layout();
        totalAdvance += painter.width;
      }
    }
    return totalAdvance;
  }

  void _paintArcText(
    Canvas canvas, {
    required Offset center,
    required double radius,
    required double centerAngle,
    required bool clockwise,
    required List<_MigrationArcTextSegment> segments,
  }) {
    final glyphs = <_MigrationArcGlyph>[];
    for (final segment in segments) {
      for (final rune in segment.text.runes) {
        final painter = TextPainter(
          text: TextSpan(
            text: String.fromCharCode(rune),
            style: labelStyle.copyWith(color: segment.color),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        glyphs.add(_MigrationArcGlyph(painter));
      }
    }

    final totalAdvance = glyphs.fold<double>(
      0,
      (sum, glyph) => sum + glyph.painter.width,
    );
    final direction = clockwise ? 1.0 : -1.0;
    var angle = centerAngle - direction * totalAdvance / radius / 2;
    for (final glyph in glyphs) {
      final advanceAngle = glyph.painter.width / radius;
      angle += direction * advanceAngle / 2;
      final position = Offset(
        center.dx + math.cos(angle) * radius,
        center.dy + math.sin(angle) * radius,
      );
      canvas
        ..save()
        ..translate(position.dx, position.dy)
        ..rotate(angle + direction * math.pi / 2);
      glyph.painter.paint(
        canvas,
        Offset(-glyph.painter.width / 2, -glyph.painter.height / 2),
      );
      canvas.restore();
      angle += direction * advanceAngle / 2;
    }
  }

  @override
  bool shouldRepaint(_MigrationWaitLoopPainter oldDelegate) {
    return lineColor != oldDelegate.lineColor ||
        successColor != oldDelegate.successColor ||
        labelStyle != oldDelegate.labelStyle;
  }
}

/// Splits a localized [line] around its [highlight], wherever the translation
/// puts it.
List<_MigrationArcTextSegment> _arcSegments(
  String line,
  String highlight,
  Color highlightColor,
  Color baseColor,
) {
  final start = line.indexOf(highlight);
  if (start < 0 || highlight.isEmpty) {
    return [_MigrationArcTextSegment(line, baseColor)];
  }
  final end = start + highlight.length;
  return [
    if (start > 0)
      _MigrationArcTextSegment(line.substring(0, start), baseColor),
    _MigrationArcTextSegment(highlight, highlightColor),
    if (end < line.length)
      _MigrationArcTextSegment(line.substring(end), baseColor),
  ];
}

class _MigrationArcTextSegment {
  const _MigrationArcTextSegment(this.text, this.color);

  final String text;
  final Color color;
}

class _MigrationArcGlyph {
  const _MigrationArcGlyph(this.painter);

  final TextPainter painter;
}
