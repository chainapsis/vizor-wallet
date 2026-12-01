import 'dart:math' as math;

import 'package:flutter/material.dart' show Scaffold;
import 'package:flutter/widgets.dart';

import '../../../../core/l10n/l10n.dart';
import '../../../../core/layout/mobile/mobile_top_nav.dart';
import '../../../../core/layout/mobile/mobile_scroll_edge_fades.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/app_icon.dart';
import '../../../../core/widgets/mobile/mobile_transaction_progress_screen.dart';
import '../voting_status_screen.dart';
import '../../../../core/l10n/locale_typography.dart';

const _referenceContentHeight = 701.0;
const _minimumContentHeight = 317.0;
const _referenceLayoutTransitionExtent = AppSpacing.xl;
const _minimumResponsiveOuterPadding = AppSpacing.xxs;
const _maximumResponsiveOuterPadding = AppSpacing.sm;

const _noticeHeight = 26.0;
const _statusBadgeHeight = 64.0;
const _titleHeight = 40.0;
const _stepsHeight = 112.0;
const _proofNoticeHeight = 75.0;

/// One step row: the 24 px indicator beside a line of [_stepLabelStyle].
const _stepRowHeight = 24.0;
const _stepConnectorHeight = 20.0;
final _stepLabelStyle = AppTypography.labelLarge.copyWith(
  fontWeight: FontWeight.w400,
  letterSpacing: -0.04,
);
final _stepLabelLineHeight =
    (AppTypography.labelLarge.height ?? 1) *
    (AppTypography.labelLarge.fontSize ?? 16);

/// How long the notice takes to fade between sentences, and the layout its
/// height drives takes to settle. Matches the progress ring's own transition.
const _noticeTransitionDuration = Duration(milliseconds: 220);

const _referenceNoticeTop = 30.0;
const _referenceStatusBadgeTop = 163.0;
const _referenceTitleTop = 291.0;
const _referenceStepsTop = 380.0;
const _referenceProofNoticeTop = 552.0;

const _noticeToStatusBadgeGap =
    _referenceStatusBadgeTop - _referenceNoticeTop - _noticeHeight;
const _statusBadgeToTitleGap =
    _referenceTitleTop - _referenceStatusBadgeTop - _statusBadgeHeight;
const _titleToStepsGap = _referenceStepsTop - _referenceTitleTop - _titleHeight;
const _stepsToProofNoticeGap =
    _referenceProofNoticeTop - _referenceStepsTop - _stepsHeight;
const _referenceBottomGap =
    _referenceContentHeight - _referenceProofNoticeTop - _proofNoticeHeight;
const _referenceInternalGapTotal =
    _noticeToStatusBadgeGap +
    _statusBadgeToTitleGap +
    _titleToStepsGap +
    _stepsToProofNoticeGap;

class MobileVotingSubmissionProgressScreen extends StatelessWidget {
  const MobileVotingSubmissionProgressScreen({
    required this.activeStep,
    this.activeStepProgress,
    this.activeStepDetail,
    this.warning,
    this.rows,
    this.activeRow,
    super.key,
  });

  final VotingSubmissionProgressStep activeStep;
  final double? activeStepProgress;
  final String? activeStepDetail;

  /// See [VotingSubmissionProgressPresentation.warning].
  final String? warning;

  /// See [VotingSubmissionProgressPresentation.rows]; null draws the vote's
  /// three steps, at [activeStep].
  final List<String>? rows;

  /// See [VotingSubmissionProgressPresentation.activeRow].
  final int? activeRow;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final warning = this.warning;
    final noticeStyle = AppTypography.bodyLarge.copyWith(
      // Same metrics either way, so the measured layout below is unaffected.
      color: warning == null ? colors.text.accent : colors.text.destructive,
      fontWeight: FontWeight.w600,
    );
    final titleStyle = AppTypography.displayLarge.copyWith(
      color: colors.text.accent,
    );
    final proofNoticeStyle = AppTypography.bodyMedium.copyWith(
      color: colors.text.primary,
    );
    // A warning outranks the step detail: it is persistent and actionable,
    // while the detail is progress chatter the step list below repeats. The
    // notice height is measured from this string, so the layout adapts.
    final noticeText =
        warning ?? activeStepDetail ?? context.l10n.votingMobileLeaveWarning;
    return PopScope<void>(
      canPop: false,
      child: Scaffold(
        backgroundColor: colors.background.window,
        // The page fades paint the window color, which would band across the
        // engraving behind the content; the content scrolls without them.
        body: MobileScrollEdgeFades.off(
          child: Stack(
            fit: StackFit.expand,
            children: [
              const Positioned.fill(
                child: Image(
                  image: mobileTransactionProgressBackgroundImage,
                  fit: BoxFit.cover,
                  alignment: Alignment.topCenter,
                  excludeFromSemantics: true,
                ),
              ),
              SafeArea(
                child: Column(
                  children: [
                    const SizedBox(height: kMobileTopNavHeight),
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final textDirection = Directionality.of(context);
                          final textScaler = MediaQuery.textScalerOf(context);
                          final contentWidth =
                              constraints.maxWidth - kMobilePageMargin * 2;
                          final noticeHeight = _measureTextHeight(
                            text: noticeText,
                            style: withLocaleFontFallback(context, noticeStyle),
                            maxWidth: contentWidth,
                            textDirection: textDirection,
                            textScaler: textScaler,
                          );
                          final titleHeight = _measureTextHeight(
                            text: context.l10n.votingMobileSubmittingTitle,
                            style: withLocaleFontFallback(context, titleStyle),
                            maxWidth: contentWidth,
                            textDirection: textDirection,
                            textScaler: textScaler,
                          );
                          final proofNoticeHeight = _measureTextHeight(
                            text: context.l10n.votingMobileProofNotice,
                            style: withLocaleFontFallback(
                              context,
                              proofNoticeStyle,
                            ),
                            maxWidth: contentWidth - 66,
                            textDirection: textDirection,
                            textScaler: textScaler,
                          );
                          final stepLabels =
                              rows ??
                              [
                                for (final step
                                    in VotingSubmissionProgressStep.values)
                                  votingSubmissionProgressStepLabel(
                                    context.l10n,
                                    step,
                                  ),
                              ];
                          final rowHeights = [
                            for (final label in stepLabels)
                              math.max(
                                _stepRowHeight,
                                _measureTextHeight(
                                      text: label,
                                      style: withLocaleFontFallback(
                                        context,
                                        _stepLabelStyle,
                                      ),
                                      maxWidth:
                                          contentWidth -
                                          _stepRowHeight -
                                          AppSpacing.s,
                                      textDirection: textDirection,
                                      textScaler: textScaler,
                                      textAlign: TextAlign.start,
                                    ) +
                                    _stepRowHeight -
                                    _stepLabelLineHeight,
                              ),
                          ];
                          final stepsHeight =
                              rowHeights.fold<double>(0, (a, b) => a + b) +
                              _stepConnectorHeight * (stepLabels.length - 1);
                          final paddedViewportHeight =
                              constraints.maxHeight - AppSpacing.s * 2;
                          final measuredFixedContentHeight =
                              noticeHeight +
                              _statusBadgeHeight +
                              titleHeight +
                              stepsHeight +
                              proofNoticeHeight;
                          final contentHeight = math.max(
                            math.max(
                              _minimumContentHeight,
                              measuredFixedContentHeight,
                            ),
                            paddedViewportHeight,
                          );
                          return _AnimatedNoticeHeight(
                            noticeHeight: noticeHeight,
                            builder: (context, animatedNoticeHeight) {
                              final positions =
                                  _VotingSubmissionPositions.forHeight(
                                    contentHeight,
                                    noticeHeight: animatedNoticeHeight,
                                    titleHeight: titleHeight,
                                    stepsHeight: stepsHeight,
                                    proofNoticeHeight: proofNoticeHeight,
                                  );
                              return SingleChildScrollView(
                                key: const ValueKey(
                                  'mobile_voting_submission_progress_scroll_view',
                                ),
                                primary: false,
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: kMobilePageMargin,
                                    vertical: AppSpacing.s,
                                  ),
                                  child: SizedBox(
                                    height: contentHeight,
                                    child: Stack(
                                      key: const ValueKey(
                                        'mobile_voting_submission_progress_content',
                                      ),
                                      fit: StackFit.expand,
                                      children: [
                                        Positioned(
                                          top: positions.noticeTop,
                                          left: 0,
                                          right: 0,
                                          child: _CrossfadedNotice(
                                            text: noticeText,
                                            style: noticeStyle,
                                          ),
                                        ),
                                        Positioned(
                                          top: positions.statusBadgeTop,
                                          left: 0,
                                          right: 0,
                                          child: Center(
                                            key: const ValueKey(
                                              'mobile_voting_submission_badge',
                                            ),
                                            child: MobileTransactionProgressBadge(
                                              phase:
                                                  MobileTransactionProgressPhase
                                                      .inProgress,
                                              inProgressCircleColor:
                                                  colors.background.inverse,
                                              inProgressIconColor:
                                                  colors.icon.inverse,
                                              progressIconKey: const ValueKey(
                                                'mobile_voting_submission_loader',
                                              ),
                                            ),
                                          ),
                                        ),
                                        Positioned(
                                          top: positions.titleTop,
                                          left: 0,
                                          right: 0,
                                          child: Text(
                                            context
                                                .l10n
                                                .votingMobileSubmittingTitle,
                                            key: const ValueKey(
                                              'mobile_voting_submission_title',
                                            ),
                                            textAlign: TextAlign.center,
                                            style: titleStyle,
                                          ),
                                        ),
                                        Positioned(
                                          top: positions.stepsTop,
                                          left: 0,
                                          right: 0,
                                          child: _VotingSubmissionSteps(
                                            key: const ValueKey(
                                              'mobile_voting_submission_steps',
                                            ),
                                            labels: stepLabels,
                                            names: rows == null
                                                ? [
                                                    for (final step
                                                        in VotingSubmissionProgressStep
                                                            .values)
                                                      step.name,
                                                  ]
                                                : null,
                                            activeIndex:
                                                activeRow ?? activeStep.index,
                                            activeStepProgress:
                                                activeStepProgress,
                                          ),
                                        ),
                                        Positioned(
                                          top: positions.proofNoticeTop,
                                          left: 33,
                                          right: 33,
                                          child: Text(
                                            context
                                                .l10n
                                                .votingMobileProofNotice,
                                            key: const ValueKey(
                                              'mobile_voting_submission_proof_notice',
                                            ),
                                            textAlign: TextAlign.center,
                                            style: proofNoticeStyle,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            },
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Animates the layout the notice's own height drives.
///
/// The notice is the top line of a measured, absolutely positioned layout, so a
/// one-line sentence becoming a two-line one moved the badge, the title and the
/// step list with it. That landed as a jolt in the middle of the submission —
/// the progress line changes several times — so the measured height is eased
/// into instead. The first build is already at the measured value, so the
/// Figma anchors are unaffected.
class _AnimatedNoticeHeight extends ImplicitlyAnimatedWidget {
  const _AnimatedNoticeHeight({
    required this.noticeHeight,
    required this.builder,
  }) : super(duration: _noticeTransitionDuration, curve: Curves.easeOutCubic);

  final double noticeHeight;
  final Widget Function(BuildContext context, double noticeHeight) builder;

  @override
  AnimatedWidgetBaseState<_AnimatedNoticeHeight> createState() =>
      _AnimatedNoticeHeightState();
}

class _AnimatedNoticeHeightState
    extends AnimatedWidgetBaseState<_AnimatedNoticeHeight> {
  Tween<double>? _noticeHeight;

  @override
  void forEachTween(TweenVisitor<dynamic> visitor) {
    _noticeHeight =
        visitor(
              _noticeHeight,
              widget.noticeHeight,
              (value) => Tween<double>(begin: value as double),
            )
            as Tween<double>?;
  }

  @override
  Widget build(BuildContext context) {
    return widget.builder(
      context,
      _noticeHeight?.evaluate(animation) ?? widget.noticeHeight,
    );
  }
}

/// The notice line, fading between sentences.
///
/// The line changes several times over a submission — proving, waiting for the
/// chain, delivering — and each change is a change of subject, so it fades
/// rather than swapping in place under the badge.
class _CrossfadedNotice extends StatelessWidget {
  const _CrossfadedNotice({required this.text, required this.style});

  final String text;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: _noticeTransitionDuration,
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeOutCubic,
      child: KeyedSubtree(
        key: ValueKey<String>(text),
        child: Text(
          text,
          key: const ValueKey('mobile_voting_submission_notice'),
          textAlign: TextAlign.center,
          style: style,
        ),
      ),
    );
  }
}

double _measureTextHeight({
  required String text,
  required TextStyle style,
  required double maxWidth,
  required TextDirection textDirection,
  required TextScaler textScaler,
  TextAlign textAlign = TextAlign.center,
}) {
  final painter = TextPainter(
    text: TextSpan(text: text, style: style),
    textAlign: textAlign,
    textDirection: textDirection,
    textScaler: textScaler,
  )..layout(maxWidth: maxWidth);
  return painter.height;
}

class _VotingSubmissionPositions {
  const _VotingSubmissionPositions({
    required this.noticeTop,
    required this.statusBadgeTop,
    required this.titleTop,
    required this.stepsTop,
    required this.proofNoticeTop,
  });

  factory _VotingSubmissionPositions.forHeight(
    double height, {
    required double noticeHeight,
    required double titleHeight,
    required double stepsHeight,
    required double proofNoticeHeight,
  }) {
    final usesReferenceMetrics =
        (noticeHeight - _noticeHeight).abs() < 0.5 &&
        (titleHeight - _titleHeight).abs() < 0.5 &&
        (stepsHeight - _stepsHeight).abs() < 0.5 &&
        (proofNoticeHeight - _proofNoticeHeight).abs() < 0.5;
    final fixedContentHeight =
        noticeHeight +
        _statusBadgeHeight +
        titleHeight +
        stepsHeight +
        proofNoticeHeight;
    final flexibleHeight = math.max(0.0, height - fixedContentHeight);
    final referenceFlexibleHeight =
        _referenceContentHeight - _minimumContentHeight;
    final outerPaddingScale = math.min(
      1.0,
      flexibleHeight / referenceFlexibleHeight,
    );
    final responsiveOuterPadding =
        _minimumResponsiveOuterPadding +
        (_maximumResponsiveOuterPadding - _minimumResponsiveOuterPadding) *
            outerPaddingScale;
    final availableInternalGap = math.max(
      0.0,
      height - fixedContentHeight - responsiveOuterPadding * 2,
    );
    final gapScale = math.min(
      1.0,
      availableInternalGap / _referenceInternalGapTotal,
    );
    final internalGapHeight = _referenceInternalGapTotal * gapScale;
    final centeredOuterGap = math.max(
      0.0,
      (flexibleHeight - internalGapHeight) / 2,
    );
    final transitionProgress = usesReferenceMetrics
        ? math.min(
            1.0,
            (height - _referenceContentHeight).abs() /
                _referenceLayoutTransitionExtent,
          )
        : 1.0;
    final blendedGaps = <double>[
      _lerpGap(_referenceNoticeTop, centeredOuterGap, transitionProgress),
      _lerpGap(
        _noticeToStatusBadgeGap,
        _noticeToStatusBadgeGap * gapScale,
        transitionProgress,
      ),
      _lerpGap(
        _statusBadgeToTitleGap,
        _statusBadgeToTitleGap * gapScale,
        transitionProgress,
      ),
      _lerpGap(
        _titleToStepsGap,
        _titleToStepsGap * gapScale,
        transitionProgress,
      ),
      _lerpGap(
        _stepsToProofNoticeGap,
        _stepsToProofNoticeGap * gapScale,
        transitionProgress,
      ),
      _lerpGap(_referenceBottomGap, centeredOuterGap, transitionProgress),
    ];
    final blendedGapTotal = blendedGaps.fold<double>(
      0,
      (sum, gap) => sum + gap,
    );
    final normalizationScale = blendedGapTotal == 0
        ? 0.0
        : flexibleHeight / blendedGapTotal;
    final normalizedGaps = [
      for (final gap in blendedGaps) gap * normalizationScale,
    ];
    final noticeTop = normalizedGaps[0];
    final statusBadgeTop = noticeTop + noticeHeight + normalizedGaps[1];
    final titleTop = statusBadgeTop + _statusBadgeHeight + normalizedGaps[2];
    final stepsTop = titleTop + titleHeight + normalizedGaps[3];
    final proofNoticeTop = stepsTop + stepsHeight + normalizedGaps[4];

    return _VotingSubmissionPositions(
      noticeTop: noticeTop,
      statusBadgeTop: statusBadgeTop,
      titleTop: titleTop,
      stepsTop: stepsTop,
      proofNoticeTop: proofNoticeTop,
    );
  }

  final double noticeTop;
  final double statusBadgeTop;
  final double titleTop;
  final double stepsTop;
  final double proofNoticeTop;
}

double _lerpGap(double reference, double responsive, double progress) =>
    reference + (responsive - reference) * progress;

class _VotingSubmissionSteps extends StatelessWidget {
  const _VotingSubmissionSteps({
    required this.labels,
    required this.names,
    required this.activeIndex,
    required this.activeStepProgress,
    super.key,
  });

  final List<String> labels;

  /// Each row's name in its widget keys; null names them `row0`, `row1`...
  final List<String>? names;
  final int activeIndex;
  final double? activeStepProgress;

  @override
  Widget build(BuildContext context) {
    String nameOf(int index) => names?[index] ?? 'row$index';
    _VotingSubmissionStepState stateOf(int index) => index < activeIndex
        ? _VotingSubmissionStepState.complete
        : index == activeIndex
        ? _VotingSubmissionStepState.active
        : _VotingSubmissionStepState.pending;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var index = 0; index < labels.length; index++) ...[
          _VotingSubmissionStepRow(
            key: ValueKey(
              'mobile_voting_submission_step_${nameOf(index)}_'
              '${stateOf(index).name}',
            ),
            label: labels[index],
            state: stateOf(index),
            progress: index == activeIndex ? activeStepProgress : null,
          ),
          if (index < labels.length - 1)
            _VotingSubmissionStepConnector(
              lineKey: ValueKey(
                'mobile_voting_submission_connector_after_${nameOf(index)}',
              ),
            ),
        ],
      ],
    );
  }
}

enum _VotingSubmissionStepState { complete, active, pending }

class _VotingSubmissionStepRow extends StatelessWidget {
  const _VotingSubmissionStepRow({
    required this.label,
    required this.state,
    required this.progress,
    super.key,
  });

  final String label;
  final _VotingSubmissionStepState state;
  final double? progress;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final activeOrComplete = state != _VotingSubmissionStepState.pending;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: _stepRowHeight),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox.square(
            dimension: 24,
            child: switch (state) {
              _VotingSubmissionStepState.complete => const Center(
                child: _CompletedStepIndicator(),
              ),
              _VotingSubmissionStepState.active => Center(
                child: _ActiveStepIndicator(progress: progress),
              ),
              _VotingSubmissionStepState.pending => Center(
                child: Container(
                  width: 20,
                  height: 20,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: colors.border.regular, width: 2),
                  ),
                ),
              ),
            },
          ),
          const SizedBox(width: AppSpacing.s),
          Expanded(
            child: Padding(
              padding: EdgeInsets.symmetric(
                vertical: (_stepRowHeight - _stepLabelLineHeight) / 2,
              ),
              child: Text(
                label,
                style: _stepLabelStyle.copyWith(
                  color: activeOrComplete
                      ? colors.text.accent
                      : colors.text.muted,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _VotingSubmissionStepConnector extends StatelessWidget {
  const _VotingSubmissionStepConnector({required this.lineKey});

  final Key lineKey;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Align(
      alignment: Alignment.centerLeft,
      child: SizedBox(
        width: 24,
        height: _stepConnectorHeight,
        child: Center(
          child: Container(
            key: lineKey,
            width: 1,
            height: 12,
            color: colors.border.regular,
          ),
        ),
      ),
    );
  }
}

class _CompletedStepIndicator extends StatelessWidget {
  const _CompletedStepIndicator();

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      width: 20,
      height: 20,
      decoration: BoxDecoration(
        color: colors.icon.success,
        shape: BoxShape.circle,
      ),
      child: Center(
        child: AppIcon(
          AppIcons.check,
          size: 12,
          color: colors.background.window,
        ),
      ),
    );
  }
}

class _ActiveStepIndicator extends StatelessWidget {
  const _ActiveStepIndicator({required this.progress});

  final double? progress;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final disabled = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    final clampedProgress = progress?.clamp(0.0, 1.0).toDouble();
    return Semantics(
      label: context.l10n.votingMobileProgressSemantics,
      value: clampedProgress == null
          ? context.l10n.commonUnknown
          : '${(clampedProgress * 100).round()}%',
      child: TweenAnimationBuilder<double>(
        tween: Tween<double>(begin: 0, end: clampedProgress ?? 0),
        duration: disabled ? Duration.zero : const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        builder: (context, animatedProgress, _) => CustomPaint(
          key: const ValueKey('mobile_voting_submission_active_step'),
          size: const Size.square(20),
          painter: _StepProgressRingPainter(
            progress: animatedProgress,
            ringColor: colors.border.regular,
            progressColor: colors.background.inverse,
          ),
        ),
      ),
    );
  }
}

class _StepProgressRingPainter extends CustomPainter {
  const _StepProgressRingPainter({
    required this.progress,
    required this.ringColor,
    required this.progressColor,
  });

  final double progress;
  final Color ringColor;
  final Color progressColor;

  static const _strokeWidth = 2.0;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final ringRadius = (size.shortestSide - _strokeWidth) / 2;
    final ringRect = Rect.fromCircle(center: center, radius: ringRadius);
    canvas.drawCircle(
      center,
      ringRadius,
      Paint()
        ..color = ringColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = _strokeWidth,
    );
    if (progress > 0) {
      canvas.drawArc(
        ringRect,
        -math.pi / 2,
        math.pi * 2 * progress,
        false,
        Paint()
          ..color = progressColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = _strokeWidth
          ..strokeCap = StrokeCap.butt,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _StepProgressRingPainter oldDelegate) =>
      progress != oldDelegate.progress ||
      ringColor != oldDelegate.ringColor ||
      progressColor != oldDelegate.progressColor;
}
