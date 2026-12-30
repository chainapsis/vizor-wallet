part of 'mobile_ironwood_migration_flow_screen.dart';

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
