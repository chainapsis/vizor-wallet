import 'package:flutter/widgets.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../providers/receive_address_provider.dart';
import '../../ledger/services/ledger_failure_guidance.dart';

/// Replaces only the missing PQ QR. Sync never asks the user for device access.
class LedgerReceivePrompt extends StatelessWidget {
  const LedgerReceivePrompt({
    super.key,
    required this.error,
    required this.onPrepare,
  });
  final Object error;
  final VoidCallback onPrepare;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final pending = error is HardwareAddressSyncPending;
    final prepare = error is HardwareAddressPreparationRequired;
    final message = pending
        ? l.receiveSyncingAddress
        : prepare
        ? l.receivePrepareLedgerBody
        : ledgerFailureGuidance(l, error)?.message ??
              l.receiveAddressLoadFailed;
    return Center(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              message,
              textAlign: TextAlign.center,
              style: AppTypography.bodyMedium.copyWith(
                color: context.colors.text.secondary,
              ),
            ),
            if (!pending) ...[
              const SizedBox(height: AppSpacing.md),
              AppButton(
                key: ValueKey(
                  prepare
                      ? 'receive_prepare_ledger_address'
                      : 'receive_quantum_safe_ledger_retry',
                ),
                onPressed: onPrepare,
                constrainContent: true,
                growWithContent: true,
                child: Text(
                  prepare ? l.receivePrepareAddress : l.commonRetry,
                  textAlign: TextAlign.center,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
