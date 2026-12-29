import 'package:flutter/widgets.dart';

import '../../../core/theme/app_theme.dart';

const _skeletonPeriod = Duration(milliseconds: 1200);

/// Stands in for a Swap or Pay value while the price it needs is loading.
class SwapSkeletonBar extends StatefulWidget {
  const SwapSkeletonBar({required this.width, this.height = 12, super.key});

  final double width;
  final double height;

  @override
  State<SwapSkeletonBar> createState() => _SwapSkeletonBarState();
}

class _SwapSkeletonBarState extends State<SwapSkeletonBar>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;

  AnimationController get _activeController {
    return _controller ??= AnimationController(
      vsync: this,
      duration: _skeletonPeriod,
    );
  }

  bool get _shouldAnimate {
    if (MediaQuery.maybeOf(context)?.disableAnimations ?? false) return false;
    return TickerMode.valuesOf(context).enabled;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final controller = _controller;
    if (_shouldAnimate) {
      if (!_activeController.isAnimating) _activeController.repeat();
      return;
    }
    if (controller != null) {
      controller
        ..stop()
        ..value = 0;
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final baseColor = colors.background.overlay.withValues(alpha: 0.15);
    final highlightColor = colors.background.raised;
    return SizedBox(
      width: widget.width,
      height: widget.height,
      child: _shouldAnimate
          ? AnimatedBuilder(
              animation: _activeController,
              builder: (context, _) => CustomPaint(
                painter: _SwapSkeletonPainter(
                  progress: _activeController.value,
                  baseColor: baseColor,
                  highlightColor: highlightColor,
                ),
              ),
            )
          : CustomPaint(
              painter: _SwapSkeletonPainter(
                progress: 0,
                baseColor: baseColor,
                highlightColor: highlightColor,
                animate: false,
              ),
            ),
    );
  }
}

class _SwapSkeletonPainter extends CustomPainter {
  const _SwapSkeletonPainter({
    required this.progress,
    required this.baseColor,
    required this.highlightColor,
    this.animate = true,
  });

  final double progress;
  final Color baseColor;
  final Color highlightColor;
  final bool animate;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(rect, Radius.circular(AppRadii.full));
    if (!animate) {
      final shader = LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        colors: [highlightColor, baseColor],
      ).createShader(rect);
      canvas.drawRRect(rrect, Paint()..shader = shader);
      return;
    }

    canvas.drawRRect(rrect, Paint()..color = baseColor);
    canvas.save();
    canvas.clipRRect(rrect);
    final sweepWidth = size.width * 1.6;
    final left = -sweepWidth + progress * (size.width + sweepWidth);
    final sweepRect = Rect.fromLTWH(left, 0, sweepWidth, size.height);
    final shader = LinearGradient(
      begin: Alignment.centerLeft,
      end: Alignment.centerRight,
      colors: [
        baseColor.withValues(alpha: 0),
        highlightColor,
        baseColor.withValues(alpha: 0),
      ],
      stops: const [0, 0.5, 1],
    ).createShader(sweepRect);
    canvas.drawRect(sweepRect, Paint()..shader = shader);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _SwapSkeletonPainter oldDelegate) {
    return progress != oldDelegate.progress ||
        baseColor != oldDelegate.baseColor ||
        highlightColor != oldDelegate.highlightColor ||
        animate != oldDelegate.animate;
  }
}
