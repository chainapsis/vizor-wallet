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
    super.key,
  });

  final TransparentReceiveKind selected;
  final ValueChanged<TransparentReceiveKind> onChanged;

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
          width: kAppFormFactor == AppFormFactor.mobile ? 288 : 240,
          height: kAppFormFactor == AppFormFactor.mobile ? 40 : 32,
          selected: selected,
          onChanged: onChanged,
          selectedBackground: context.colors.background.overlay,
          selectedForeground: context.colors.text.accent,
          unselectedForeground: context.colors.text.secondary,
          position: position,
          indicatorBorder: BorderSide(color: context.colors.border.subtle),
          labelStyle: kAppFormFactor == AppFormFactor.mobile
              ? AppTypography.labelLarge
              : AppTypography.labelSmall,
          labelFontWeight: FontWeight.w500,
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
