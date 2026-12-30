part of 'mobile_ironwood_migration_flow_screen.dart';

enum _MigrationProgressState {
  syncing,
  waitingNotificationsOn,
  waitingNotificationsOff,
  needsInput,
  readyToSubmit,
  broadcasting,
  confirming,
}

const _migrationPartsPerBatch = 8;

class _MigrationProgressView extends StatelessWidget {
  const _MigrationProgressView({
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
          (math.max(1, totalParts) + _migrationPartsPerBatch - 1) ~/
              _migrationPartsPerBatch,
        );
    final resolvedCompletedBatches =
        completedBatches ??
        (resolvedCompletedParts >= totalParts
            ? resolvedTotalBatches
            : resolvedCompletedParts ~/ _migrationPartsPerBatch);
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
    final body = _MigrationPage(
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
    return _MigrationModal(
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
          _MigrationCard(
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
          _MigrationCard(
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
