import 'package:flutter/widgets.dart';
import 'package:pretty_qr_code/pretty_qr_code.dart';

import '../services/keystone_qr_grid.dart';

/// Integer physical pixels keep camera-facing module edges sharp at any DPR.
/// Adapted from p0mvn's whole-pixel renderer in PR #1260.
class KeystoneQrPainter extends CustomPainter {
  const KeystoneQrPainter(this.frame, this.pixelRatio);

  final QrImage frame;
  final double pixelRatio;

  @override
  void paint(Canvas canvas, Size size) {
    final count = frame.moduleCount;
    final grid = KeystoneQrGrid(count, Offset.zero & size, pixelRatio);
    if (grid.pitch < 1) return;
    final ink = Paint()
      ..color = const Color(0xFF000000)
      ..isAntiAlias = false;
    canvas.save();

    for (var row = 0; row < count; row++) {
      for (var column = 0; column < count; column++) {
        if (frame.isDark(row, column)) {
          canvas.drawRect(grid.cell(column, row), ink);
        }
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(KeystoneQrPainter oldDelegate) =>
      frame != oldDelegate.frame || pixelRatio != oldDelegate.pixelRatio;
}
