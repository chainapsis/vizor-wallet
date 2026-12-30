import 'dart:math' as math;
import 'dart:ui' show PathMetric;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_icon.dart';
import '../models/pool_crossing.dart';
import 'pool_migration_text.dart';

/// The introduction's picture as the diagram of the move: the name and amount
/// of each side stand under its side of the picture.
class PoolMigrationScene extends ConsumerWidget {
  const PoolMigrationScene({
    required this.crossing,
    required this.amount,
    this.aspectRatio = 16 / 9,
    super.key,
  });

  final PoolCrossing crossing;

  /// The amount with its ticker, already masked in privacy mode.
  final String amount;

  /// The picture's; a wider one crops its top and bottom.
  final double aspectRatio;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final colors = context.colors;
    final sides = crossing.sides(l10n, vault: watchEndsInVault(ref, crossing));
    Widget side(String name, Color color, CrossAxisAlignment align) => Flexible(
      child: Column(
        crossAxisAlignment: align,
        children: [
          Text(name, style: AppTypography.labelLarge.copyWith(color: color)),
          const SizedBox(height: 2),
          Text(
            amount,
            style: AppTypography.labelLarge.copyWith(
              color: colors.text.accent,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadii.xLarge),
      child: ColoredBox(
        color: colors.background.ground,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Stack(
              clipBehavior: Clip.none,
              alignment: Alignment.bottomCenter,
              children: [
                AspectRatio(
                  aspectRatio: aspectRatio,
                  child: _TravellingLight(
                    path: crossing.scene!.light,
                    child: Image.asset(
                      crossing.scene!.picture,
                      fit: BoxFit.cover,
                      excludeFromSemantics: true,
                    ),
                  ),
                ),
                const Positioned(bottom: -14, child: _MigrationChip()),
              ],
            ),
            Padding(
              padding: const EdgeInsets.all(AppSpacing.sm),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  side(
                    sides.source,
                    colors.text.secondary,
                    CrossAxisAlignment.start,
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  side(
                    sides.destination,
                    colors.text.positiveStrong,
                    CrossAxisAlignment.end,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MigrationChip extends StatelessWidget {
  const _MigrationChip();

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.icon.success,
        borderRadius: BorderRadius.circular(AppRadii.xSmall),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.xs,
          vertical: AppSpacing.xxs,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            AppIcon(
              AppIcons.shieldKeyhole,
              size: 20,
              color: colors.icon.inverse,
            ),
            const SizedBox(width: AppSpacing.xxs),
            Text(
              context.l10n.migrationStageMigration,
              style: AppTypography.bodyMediumStrong.copyWith(
                color: colors.text.inverse,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Lights that follow [path] over a 16:9 picture drawn with [BoxFit.cover].
/// Under reduced motion the picture stands still.
class _TravellingLight extends StatefulWidget {
  const _TravellingLight({required this.path, required this.child});

  final List<Offset> path;
  final Widget child;

  @override
  State<_TravellingLight> createState() => _TravellingLightState();
}

class _TravellingLightState extends State<_TravellingLight>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 3600),
  );
  bool _still = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = MediaQuery.disableAnimationsOf(context);
    if (_still) {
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
  Widget build(BuildContext context) => RepaintBoundary(
    child: CustomPaint(
      foregroundPainter: _still
          ? null
          : _TravellingLightPainter(widget.path, _controller),
      child: SizedBox.expand(child: widget.child),
    ),
  );
}

class _TravellingLightPainter extends CustomPainter {
  _TravellingLightPainter(this.path, this.progress) : super(repaint: progress);

  final List<Offset> path;
  final Animation<double> progress;

  static const _count = 3;
  static const _pictureRatio = 16 / 9;
  final _core = Paint()..color = const Color(0xFFF4FFF8);
  final _glow = Paint()
    ..color = const Color(0xE696FFCD)
    ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4);

  Size? _measured;
  late PathMetric _metric;

  @override
  void paint(Canvas canvas, Size size) {
    if (_measured != size) {
      _measured = size;
      final width = math.max(size.width, size.height * _pictureRatio);
      final picture = Size(width, width / _pictureRatio);
      final corner = (size - picture as Offset) / 2;
      _metric =
          (Path()..addPolygon([
                for (final point in path)
                  corner + point.scale(picture.width, picture.height),
              ], false))
              .computeMetrics()
              .single;
    }
    for (var i = 0; i < _count; i++) {
      final t = (progress.value + i / _count) % 1;
      // In and out of sight at the ends, where the light starts and arrives.
      final shown = math.min(1.0, math.min(t / 0.12, (1 - t) / 0.15));
      final at = _metric.getTangentForOffset(_metric.length * t)!.position;
      canvas
        ..drawCircle(
          at,
          6,
          _glow..color = _glow.color.withValues(alpha: 0.9 * shown),
        )
        ..drawCircle(
          at,
          3,
          _core..color = _core.color.withValues(alpha: shown),
        );
    }
  }

  @override
  bool shouldRepaint(_TravellingLightPainter oldDelegate) =>
      oldDelegate.path != path;
}

/// The end of the picture the light runs to, fading into the page below it.
class PoolMigrationArrival extends StatelessWidget {
  const PoolMigrationArrival({required this.scene, super.key});

  final PoolCrossingScene scene;

  @override
  Widget build(BuildContext context) => ShaderMask(
    blendMode: BlendMode.dstIn,
    shaderCallback: (bounds) => const LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      stops: [0.66, 1],
      colors: [Color(0xFFFFFFFF), Color(0x00FFFFFF)],
    ).createShader(bounds),
    child: SizedBox.expand(
      child: Image.asset(
        scene.picture,
        fit: BoxFit.cover,
        alignment: scene.arrival,
        excludeFromSemantics: true,
      ),
    ),
  );
}
