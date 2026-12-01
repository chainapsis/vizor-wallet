import 'dart:math' as math;
import 'dart:ui';

import 'keystone_qr_sizing.dart';

/// Uniform camera-facing modules, shared by the QR and shield particles.
class KeystoneQrGrid {
  KeystoneQrGrid(this.count, this.bounds, this.pixelRatio);

  final int count;
  final Rect bounds;
  final double pixelRatio;
  late final int pitch = math.max(
    0,
    (bounds.shortestSide *
                pixelRatio /
                (count + 2 * keystoneQrQuietZoneModules) +
            1e-9)
        .floor(),
  );
  late final double _left = (bounds.center.dx * pixelRatio - count * pitch / 2)
      .floorToDouble();
  late final double _top = (bounds.center.dy * pixelRatio - count * pitch / 2)
      .floorToDouble();

  Rect cell(int x, int y) => Rect.fromLTWH(
    (_left + x * pitch) / pixelRatio,
    (_top + y * pitch) / pixelRatio,
    pitch / pixelRatio,
    pitch / pixelRatio,
  );
}
