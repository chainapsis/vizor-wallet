import 'package:flutter/widgets.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_segmented_control.dart';

/// Software Send can combine legacy and PQ coins, but never with notes.
/// Keep the native multi-pool builder for ordinary shielded payments.
typedef SendFunding = ({String? pool, bool canChoose});

SendFunding sendFunding({
  required bool pqRecipient,
  required BigInt shielded,
  required BigInt cachedIronwood,
  required BigInt quantumSafe,
  required BigInt transparent,
  required String? choice,
}) {
  final publicAvailable =
      quantumSafe > BigInt.zero || (pqRecipient && transparent > BigInt.zero);
  final shieldedAvailable = shielded > BigInt.zero;
  if (publicAvailable && shieldedAvailable) {
    return (
      pool: switch (choice) {
        'ironwood' || 'quantum_safe' => choice,
        _ => pqRecipient ? 'quantum_safe' : 'ironwood',
      },
      canChoose: true,
    );
  }
  if (publicAvailable) return (pool: 'quantum_safe', canChoose: false);
  if (!pqRecipient) return (pool: null, canChoose: false);
  // Cached notes can support a preview only if no current source is
  // available. The proposal still waits for an authoritative balance.
  return (
    pool: shieldedAvailable || cachedIronwood > BigInt.zero
        ? 'ironwood'
        : 'quantum_safe',
    canChoose: false,
  );
}

/// The two input families are exclusive. Legacy coins can join PQ coins, never notes.
class QuantumSafeFundingControl extends StatelessWidget {
  const QuantumSafeFundingControl({
    required this.value,
    required this.includesLegacy,
    required this.onChanged,
    super.key,
  });

  final String value;
  final bool includesLegacy;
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
  'quantum_safe_only' => context.l10n.poolQuantumSafe,
  _ => context.l10n.sendFundingPublic,
};
