import 'package:flutter/widgets.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_segmented_control.dart';

/// A PQ recipient accepts only Ironwood for shielded funding. A unified
/// recipient can use the ordinary shielded wallet balance.
List<String> spendableFundingPools({
  required bool pqRecipient,
  required bool ledger,
  required BigInt shielded,
  required BigInt cachedIronwood,
  required BigInt quantumSafe,
  required BigInt transparent,
}) {
  final pools = <String>[
    if (shielded > BigInt.zero) 'ironwood',
    if (quantumSafe > BigInt.zero ||
        (!ledger && pqRecipient && transparent > BigInt.zero))
      'quantum_safe',
    if (ledger && pqRecipient && transparent > BigInt.zero) 'transparent',
  ];
  // While the next scan completes, keep the previous Ironwood quote usable
  // only when no current source is available. Review waits for fresh funds.
  if (pqRecipient && pools.isEmpty && cachedIronwood > BigInt.zero) {
    return const ['ironwood'];
  }
  return pools;
}

String? selectedFundingPool(
  List<String> pools,
  String? choice, {
  required bool pqRecipient,
}) {
  if (pools.contains(choice)) return choice;
  if (pqRecipient && (pools.isEmpty || pools.contains('quantum_safe'))) {
    return 'quantum_safe';
  }
  return pools.firstOrNull;
}

/// Each segment selects one supported funding route.
class QuantumSafeFundingControl extends StatelessWidget {
  const QuantumSafeFundingControl({
    required this.value,
    required this.includesLegacy,
    required this.pools,
    required this.onChanged,
    super.key,
  });

  final String value;
  final bool includesLegacy;
  final List<String> pools;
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
            if (pools.contains('ironwood'))
              AppSegment(
                value: 'ironwood',
                label: context.l10n.poolShielded,
                key: const ValueKey('send_funding_ironwood'),
              ),
            if (pools.contains('quantum_safe'))
              AppSegment(
                value: 'quantum_safe',
                label: includesLegacy
                    ? context.l10n.sendFundingPublic
                    : context.l10n.poolQuantumSafe,
                key: const ValueKey('send_funding_quantum_safe'),
              ),
            if (pools.contains('transparent'))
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
