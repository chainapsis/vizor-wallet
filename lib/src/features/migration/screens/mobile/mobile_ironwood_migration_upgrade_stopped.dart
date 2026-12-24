part of 'mobile_ironwood_migration_flow_screen.dart';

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
    return _MigrationPage(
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
