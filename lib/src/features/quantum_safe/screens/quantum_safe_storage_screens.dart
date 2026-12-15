import 'package:flutter/widgets.dart';
import '../../../core/formatting/zec_amount.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/theme/app_theme.dart';
import '../quantum_safe_move_in.dart';
import 'post_quantum_vault_views.dart';
import 'quantum_vault_screens.dart';

/// Direct/restored URLs retain a small unavailable state. Visibility at entry
/// points is the activation policy; there is no upgrade-driven forced pop.
class QuantumSafeStorageScreen extends StatelessWidget {
  const QuantumSafeStorageScreen({super.key});
  @override
  Widget build(BuildContext context) => PostQuantumPageShell(
    title: context.l10n.quantumSafeStorageTitle,
    child: Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          context.l10n.quantumSafeStorageUnavailable,
          textAlign: TextAlign.center,
          style: AppTypography.bodyMedium.copyWith(
            color: context.colors.text.secondary,
          ),
        ),
      ),
    ),
  );
}

class QuantumSafeHowItWorksScreen extends StatelessWidget {
  const QuantumSafeHowItWorksScreen({super.key});
  @override
  Widget build(BuildContext context) => const PostQuantumIntroView(about: true);
}

class QuantumSafeMoveInScreen extends StatelessWidget {
  const QuantumSafeMoveInScreen({super.key});
  @override
  Widget build(BuildContext context) => const QuantumSafeStorageScreen();
}

/// Compatibility fixture for the earlier overview. Production uses the amount
/// draft route and its proposal owner in quantum_vault_flow.dart.
class QuantumSafeBeforeMoveScreen extends StatelessWidget {
  const QuantumSafeBeforeMoveScreen({required this.move, super.key});
  final QuantumSafeMoveIn move;
  @override
  Widget build(BuildContext context) => QuantumVaultBeforeMoveView(
    amountText: ZecAmount.fromZatoshi(
      move.amountZatoshi,
    ).activityDetail.amountText,
    understood: false,
  );
}
