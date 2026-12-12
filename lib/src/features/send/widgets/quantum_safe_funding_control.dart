import 'package:flutter/widgets.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_segmented_control.dart';

/// Each segment selects one supported funding route.
class QuantumSafeFundingControl extends StatelessWidget {
  const QuantumSafeFundingControl({
    required this.value,
    required this.includesLegacy,
    this.separateTransparent = false,
    required this.onChanged,
    super.key,
  });

  final String value;
  final bool includesLegacy;
  final bool separateTransparent;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: AppSpacing.s),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(context.l10n.sendFundingSource, style: AppTypography.labelMedium),
        const SizedBox(height: AppSpacing.xs),
        AppSegmentedControl<String>(
          key: const ValueKey('send_funding_pool'),
          segments: [
            AppSegment(
              value: 'ironwood',
              label: context.l10n.poolShielded,
              key: const ValueKey('send_funding_ironwood'),
            ),
            AppSegment(
              value: 'quantum_safe',
              label: includesLegacy
                  ? context.l10n.sendFundingPublic
                  : context.l10n.poolQuantumSafe,
              key: const ValueKey('send_funding_quantum_safe'),
            ),
            if (separateTransparent)
              AppSegment(
                value: 'transparent',
                label: context.l10n.poolTransparent,
                key: const ValueKey('send_funding_transparent'),
              ),
          ],
          selected: value,
          onChanged: onChanged,
          height: AppInputSizing.height,
        ),
      ],
    ),
  );
}

String fundingPoolLabel(BuildContext context, String pool) => switch (pool) {
  'ironwood' => context.l10n.poolShielded,
  'transparent' => context.l10n.poolTransparent,
  _ => context.l10n.sendFundingPublic,
};
