import 'package:flutter/widgets.dart';

/// The Home card's one-pixel white inset, blurred only along the edge.
class HomeCardInset extends CustomPainter {
  const HomeCardInset(this.radius);
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final shape = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(radius),
    );
    canvas.save();
    canvas.clipRRect(shape);
    canvas.drawRRect(
      shape.inflate(0.5),
      Paint()
        ..color = const Color(0x0DFFFFFF)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(HomeCardInset oldDelegate) => oldDelegate.radius != radius;
}
