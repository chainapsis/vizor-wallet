import 'dart:math' as math;
import 'package:flutter/widgets.dart';
import '../../../core/layout/app_form_factor.dart';

/// The vault rim moves; foreground content is never rebuilt by its clock.
/// A fixed phase makes screenshots deterministic without changing production.
class PostQuantumVaultBackground extends StatefulWidget {
  const PostQuantumVaultBackground({required this.dark, this.phase, super.key});
  final bool dark;
  final double? phase;
  @override
  State<PostQuantumVaultBackground> createState() => _BackgroundState();
}

class _BackgroundState extends State<PostQuantumVaultBackground>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _clock = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 12),
  );
  bool _foreground = true;
  @override
  void initState() {
    super.initState();
    _foreground =
        WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updateClock();
  }

  @override
  void didUpdateWidget(PostQuantumVaultBackground old) {
    super.didUpdateWidget(old);
    _updateClock();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _updateClock();
  }

  void _updateClock() {
    final enabled =
        _foreground &&
        widget.phase == null &&
        TickerMode.valuesOf(context).enabled &&
        !MediaQuery.disableAnimationsOf(context);
    if (enabled && !_clock.isAnimating) {
      _clock.repeat();
    }
    if (!enabled) {
      _clock.stop();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: RepaintBoundary(
      child: CustomPaint(
        painter: _VaultPainter(_clock, widget.dark, widget.phase),
        size: Size.infinite,
      ),
    ),
  );
}

class _VaultPainter extends CustomPainter {
  _VaultPainter(this.clock, this.dark, this.phase)
    : super(repaint: phase == null ? clock : null);
  final Animation<double> clock;
  final bool dark;
  final double? phase;
  @override
  void paint(Canvas canvas, Size size) {
    const mobile = kAppFormFactor == AppFormFactor.mobile;
    final center = Offset(size.width / 2, size.height / 2 + (mobile ? -4 : 14));
    final width = mobile
        ? math.max(455.0, size.width * 1.17)
        : math.min(560.0, size.width * .86);
    final height = mobile
        ? math.min(444.0, size.height * .78)
        : math.min(500.0, size.height * .80);
    final rect = Rect.fromCenter(center: center, width: width, height: height);
    final points = [
      Offset(rect.left + width * .22, rect.top),
      Offset(rect.right - width * .22, rect.top),
      Offset(rect.right, center.dy),
      Offset(rect.right - width * .22, rect.bottom),
      Offset(rect.left + width * .22, rect.bottom),
      Offset(rect.left, center.dy),
    ];
    // Quadratic corners keep the clipped mobile hex soft like the reference.
    final path = Path();
    for (var i = 0; i < points.length; i++) {
      final previous = points[(i + 5) % 6],
          point = points[i],
          next = points[(i + 1) % 6];
      final incoming = Offset.lerp(point, previous, .13)!,
          outgoing = Offset.lerp(point, next, .13)!;
      if (i == 0) {
        path.moveTo(incoming.dx, incoming.dy);
      } else {
        path.lineTo(incoming.dx, incoming.dy);
      }
      path.quadraticBezierTo(point.dx, point.dy, outgoing.dx, outgoing.dy);
    }
    path.close();
    final angle = (phase ?? clock.value) * math.pi * 2;
    final gradient = SweepGradient(
      colors: const [
        Color(0x00276CDB),
        Color(0xFFB3A7E9),
        Color(0x206D90A8),
        Color(0xFFB6A9EB),
        Color(0x00276CDB),
      ],
      stops: const [0, .22, .48, .72, 1],
      transform: GradientRotation(angle),
    ).createShader(rect);
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = mobile ? 26 : 30
        ..shader = gradient
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 24),
    );
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = mobile ? 5 : 7
        ..shader = gradient
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8),
    );
    canvas.drawPath(
      path,
      Paint()..color = dark ? const Color(0xFF101218) : const Color(0xFFF4F4F8),
    );
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = (dark ? const Color(0xFFC5CAE1) : const Color(0xFFFFFFFF))
            .withValues(alpha: .12),
    );
  }

  @override
  bool shouldRepaint(_VaultPainter old) =>
      dark != old.dark || phase != old.phase || clock != old.clock;
}
