import 'dart:math' as math;
import 'package:flutter/widgets.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_segmented_control.dart';
import 'receive_selection_motion.dart';

enum TransparentReceiveKind { legacy, quantumSafe }

/// A subordinate choice within Transparent. It shares the pool selector's
/// animated indicator, semantics, haptics and reduced-motion behavior, with a
/// smaller footprint and a quiet selected surface instead of an inverse pill.
class TransparentReceiveSelector extends StatelessWidget {
  const TransparentReceiveSelector({
    required this.selected,
    required this.onChanged,
    this.width,
    super.key,
  });

  final double? width;
  final TransparentReceiveKind selected;
  final ValueChanged<TransparentReceiveKind> onChanged;

  static double preferredHeight(BuildContext context, double width) {
    final style =
        (kAppFormFactor == AppFormFactor.mobile
                ? AppTypography.labelLarge
                : AppTypography.labelSmall)
            .copyWith(fontWeight: FontWeight.w400);
    var height = kAppFormFactor == AppFormFactor.mobile ? 50.0 : 38.0;
    for (final label in [
      context.l10n.receiveLegacy,
      context.l10n.receiveBonsaiTransparent,
    ]) {
      final painter = TextPainter(
        text: TextSpan(text: label, style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout(maxWidth: math.max(1, width / 2 - 16));
      height = math.max(height, painter.height.ceilToDouble() + 18);
      painter.dispose();
    }
    return height;
  }

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(
      begin: selected.index.toDouble(),
      end: selected.index.toDouble(),
    ),
    duration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : ReceiveSelectionMotion.duration,
    curve: ReceiveSelectionMotion.curve,
    builder: (context, position, _) =>
        AppSegmentedControl<TransparentReceiveKind>(
          key: const ValueKey('receive_transparent_kind_tabs'),
          indicatorKey: const ValueKey('receive_transparent_kind_indicator'),
          width: width ?? (kAppFormFactor == AppFormFactor.mobile ? 288 : 232),
          backgroundColor: const Color(0x00000000),
          indicatorPadding: 0,
          indicatorShape: _ReceiveTabShape(position),
          height: preferredHeight(
            context,
            width ?? (kAppFormFactor == AppFormFactor.mobile ? 288 : 232),
          ),
          selected: selected,
          onChanged: onChanged,
          selectedBackground: AppTheme.of(context) == AppThemeData.dark
              ? context.colors.surface.card
              : context.colors.background.ground,
          selectedForeground: context.colors.text.accent,
          unselectedForeground: context.colors.text.secondary,
          position: position,
          indicatorBorder: BorderSide.none,
          labelStyle: kAppFormFactor == AppFormFactor.mobile
              ? AppTypography.labelLarge
              : AppTypography.labelSmall,
          labelFontWeight: FontWeight.w400,
          iconSize: 16,
          segments: [
            AppSegment(
              value: TransparentReceiveKind.legacy,
              label: context.l10n.receiveLegacy,
              key: const ValueKey('receive_transparent_kind_legacy'),
            ),
            AppSegment(
              value: TransparentReceiveKind.quantumSafe,
              label: context.l10n.receiveBonsaiTransparent,
              key: const ValueKey('receive_transparent_kind_quantum_safe'),
            ),
          ],
        ),
  );
}

/// The selected tab joins the QR card with a soft inner shoulder. Its outline
/// follows the same fractional position as the shared label-mask animation.
class _ReceiveTabShape extends ShapeBorder {
  const _ReceiveTabShape(this.position);
  final double position;
  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.zero;
  @override
  ShapeBorder scale(double t) => this;
  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) {
    final fraction = position.clamp(0.0, 1.0);
    final rightSelected = textDirection == TextDirection.rtl
        ? 1 - fraction
        : fraction;
    final leftTail = 16 * rightSelected;
    final rightTail = 16 * (1 - rightSelected);
    const radius = 20.0;
    return Path()
      ..moveTo(rect.left + radius, rect.top)
      ..lineTo(rect.right - radius, rect.top)
      ..quadraticBezierTo(rect.right, rect.top, rect.right, rect.top + radius)
      ..lineTo(rect.right, rect.bottom - 12)
      ..cubicTo(
        rect.right,
        rect.bottom - 4,
        rect.right + rightTail / 3,
        rect.bottom,
        rect.right + rightTail,
        rect.bottom,
      )
      ..lineTo(rect.left - leftTail, rect.bottom)
      ..cubicTo(
        rect.left - leftTail / 3,
        rect.bottom,
        rect.left,
        rect.bottom - 4,
        rect.left,
        rect.bottom - 12,
      )
      ..lineTo(rect.left, rect.top + radius)
      ..quadraticBezierTo(rect.left, rect.top, rect.left + radius, rect.top)
      ..close();
  }

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      getOuterPath(rect, textDirection: textDirection);
  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {}
}
