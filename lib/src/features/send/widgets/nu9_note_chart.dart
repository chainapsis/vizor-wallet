import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../../core/formatting/sync_status_label.dart'
    show withTabularFigures;
import '../../../core/l10n/l10n.dart';
import '../../../core/theme/app_theme.dart';

/// Only counts reach the illustration. No individual note values or ordering.
class Nu9NoteChart extends StatelessWidget {
  const Nu9NoteChart({required this.before, required this.after, super.key});
  final int before;
  final int after;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    Widget group(int count, String caption, Color color) {
      final label = l10n.sendConsolidateNu9Count(count);
      return Expanded(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ExcludeSemantics(
              child: CustomPaint(
                size: const Size(104, 54),
                painter: _Notes(count, color),
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              label,
              textAlign: TextAlign.center,
              style: withTabularFigures(
                AppTypography.headlineSmall.copyWith(
                  color: colors.text.primary,
                ),
              ),
            ),
            Text(
              caption,
              textAlign: TextAlign.center,
              style: AppTypography.bodyMedium.copyWith(
                color: colors.text.secondary,
              ),
            ),
          ],
        ),
      );
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.background.neutralSubtleOpacity,
        borderRadius: BorderRadius.circular(AppRadii.large),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          vertical: AppSpacing.sm,
          horizontal: AppSpacing.xs,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            group(before, l10n.sendConsolidateNu9Now, colors.text.brandCrimson),
            ExcludeSemantics(
              child: SizedBox(
                height: 54,
                child: Center(
                  child: Text(
                    '→',
                    style: AppTypography.headlineMedium.copyWith(
                      color: colors.text.secondary,
                    ),
                  ),
                ),
              ),
            ),
            group(
              after,
              l10n.sendConsolidateNu9After,
              colors.text.positiveStrong,
            ),
          ],
        ),
      ),
    );
  }
}

class _Notes extends CustomPainter {
  const _Notes(this.count, this.color);
  final int count;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    // Bound paint work for large wallets. The labels always show exact counts.
    final dots = math.min(count, 128);
    if (dots <= 0 || size.isEmpty) return;
    final cols = math.min(dots, math.sqrt(dots * size.aspectRatio).ceil());
    final rows = (dots / cols).ceil();
    final pitch = math.min(
      14.0,
      math.min(size.width / cols, size.height / rows),
    );
    final paint = Paint()..color = color;
    for (var i = 0; i < dots; i++) {
      final row = i ~/ cols;
      final rowSize = math.min(cols, dots - row * cols);
      final x = (i % cols - (rowSize - 1) / 2) * pitch;
      final y = (row - (rows - 1) / 2) * pitch;
      canvas.drawCircle(size.center(Offset(x, y)), pitch * .345, paint);
    }
  }

  @override
  bool shouldRepaint(_Notes oldDelegate) =>
      oldDelegate.count != count || oldDelegate.color != color;
}
