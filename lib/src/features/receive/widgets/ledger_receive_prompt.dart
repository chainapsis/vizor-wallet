import 'package:flutter/widgets.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/layout/app_form_factor.dart';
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

  bool get _syncing => error is HardwareAddressSyncPending;

  // The combined import already recorded an address. Only an account
  // missing its public key needs an explicit device request here.
  bool get _missingKey => error is HardwareAddressPreparationRequired;

  Widget action(BuildContext context) {
    const mobile = kAppFormFactor == AppFormFactor.mobile;
    if (_syncing) return const SizedBox(height: 44);
    return Center(
      child: SizedBox(
        width: mobile ? 208 : 190,
        child: AppButton(
          key: ValueKey(
            _missingKey
                ? 'receive_prepare_ledger_address'
                : 'receive_quantum_safe_ledger_retry',
          ),
          height: mobile ? 44 : 40,
          onPressed: onPrepare,
          expand: true,
          growWithContent: true,
          child: Text(
            _missingKey
                ? context.l10n.receivePrepareAddress
                : context.l10n.commonRetry,
            textAlign: TextAlign.center,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final message = _syncing
        ? l.receiveSyncingAddress
        : _missingKey
        ? l.receivePrepareLedgerBody
        : ledgerFailureGuidance(l, error)?.message ??
              l.receiveAddressLoadFailed;
    final text = context.colors.text;
    return Center(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AppIcon(
              _syncing
                  ? AppIcons.loader
                  : _missingKey
                  ? AppIcons.ledger
                  : AppIcons.warningCircle,
              size: 36,
              color: text.accent,
            ),
            const SizedBox(height: 20),
            if (_missingKey) ...[
              Text(
                l.keystoneBonsaiAddressTitle,
                textAlign: TextAlign.center,
                style: AppTypography.bodyLarge.copyWith(
                  fontWeight: FontWeight.w600,
                  color: text.accent,
                ),
              ),
              const SizedBox(height: 8),
            ],
            Text(
              message,
              textAlign: TextAlign.center,
              style: AppTypography.bodyMedium.copyWith(color: text.secondary),
            ),
          ],
        ),
      ),
    );
  }
}
