import 'package:flutter/material.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';

/// Asks before showing the account's Quantum-Safe address again once it has
/// been paid. An account has one such address (ZIP 333), so anyone can see
/// that every payment to it belongs with the earlier ones.
class QuantumSafeReuseConsent extends StatelessWidget {
  const QuantumSafeReuseConsent({required this.onShowAddress, super.key});

  final VoidCallback onShowAddress;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    return Column(
      key: const ValueKey('receive_quantum_safe_reuse_consent'),
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          l10n.receiveQuantumSafeReuseTitle,
          textAlign: TextAlign.center,
          style: AppTypography.bodyMedium.copyWith(
            color: colors.text.accent,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          l10n.receiveQuantumSafeReuseBody,
          textAlign: TextAlign.center,
          style: AppTypography.bodyMedium.copyWith(
            color: colors.text.secondary,
          ),
        ),
        const SizedBox(height: AppSpacing.s),
        AppButton(
          key: const ValueKey('receive_quantum_safe_reuse_confirm'),
          variant: AppButtonVariant.secondary,
          growWithContent: true,
          onPressed: onShowAddress,
          child: Text(l10n.receiveQuantumSafeReuseConfirm),
        ),
      ],
    );
  }
}
