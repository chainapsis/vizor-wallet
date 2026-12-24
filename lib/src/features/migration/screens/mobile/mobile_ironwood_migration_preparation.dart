part of 'mobile_ironwood_migration_flow_screen.dart';

/// Preparation states.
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

class _MigrationPreparationView extends StatelessWidget {
  const _MigrationPreparationView({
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
    return _MigrationPage(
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
    return _MigrationCard(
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
