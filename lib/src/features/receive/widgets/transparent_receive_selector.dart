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
    this.frameBuilder,
    super.key,
  });

  final double? width;

  /// Keeps the Figma card background and the shared label mask on one clock.
  final Widget Function(BuildContext, double position, Widget tabs)?
  frameBuilder;
  final TransparentReceiveKind selected;
  final ValueChanged<TransparentReceiveKind> onChanged;

  static double preferredHeight(BuildContext context, double width) {
    final style = AppTypography.labelLarge.copyWith(
      fontWeight: FontWeight.w400,
    );
    var height = kAppFormFactor == AppFormFactor.mobile ? 50.0 : 37.0;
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
    builder: (context, position, _) {
      final tabs = AppSegmentedControl<TransparentReceiveKind>(
        key: const ValueKey('receive_transparent_kind_tabs'),
        indicatorKey: const ValueKey('receive_transparent_kind_indicator'),
        width: width ?? (kAppFormFactor == AppFormFactor.mobile ? 288 : 232),
        backgroundColor: const Color(0x00000000),
        indicatorPadding: 0,

        height: preferredHeight(
          context,
          width ?? (kAppFormFactor == AppFormFactor.mobile ? 288 : 232),
        ),
        selected: selected,
        onChanged: onChanged,
        selectedBackground: const Color(0x00000000),
        selectedForeground: context.colors.text.accent,
        unselectedForeground: context.colors.text.accent.withValues(alpha: .5),
        position: position,
        indicatorBorder: BorderSide.none,
        labelStyle: AppTypography.labelLarge,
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
      );
      return frameBuilder?.call(context, position, tabs) ?? tabs;
    },
  );
}
