import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../providers/receive_address_provider.dart';
import '../../../providers/rpc_endpoint_provider.dart';
import '../../ledger/ledger_error_codes.dart';
import '../../ledger/services/ledger_failure_guidance.dart';
import '../../ledger/widgets/ledger_device_app_prompt.dart';

/// Replaces only the missing PQ QR. Sync never asks the user for device access.
class LedgerReceivePrompt extends ConsumerWidget {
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
    final height = mobile ? 44.0 : 36.0;
    if (_syncing) return SizedBox(height: height);
    return AppButton(
      key: ValueKey(
        _missingKey
            ? 'receive_prepare_ledger_address'
            : 'receive_quantum_safe_ledger_retry',
      ),
      height: height,
      contentPadding: const EdgeInsets.symmetric(horizontal: 8),
      constrainContent: true,
      growWithContent: true,
      onPressed: onPrepare,
      child: Text(
        _missingKey
            ? context.l10n.receivePrepareAddress
            : context.l10n.commonRetry,
        textAlign: TextAlign.center,
      ),
    );
  }

  String _message(BuildContext context, WidgetRef ref) {
    final l = context.l10n;
    if (_syncing) return l.receiveSyncingAddress;
    if (_missingKey) return l.receivePrepareLedgerBody;
    // A newer build can still lack the standalone Bonsai request.
    if (ledgerStatusWord(error) case 0x6d00 || 0x6b00) {
      return l.ledgerBonsaiUpdateRequired;
    }
    if (classifyLedgerError(error) == LedgerFailureKind.userRejected) {
      return l.ledgerMobileRequestRejected;
    }
    final guidance = ledgerFailureGuidance(
      l,
      error,
      requestKind: LedgerRequestKind.viewingKey,
    );
    if (guidance != null) return guidance.message;
    final network = ref.watch(rpcEndpointProvider.select((s) => s.networkName));
    return ledgerUsbErrorMessage(
          l,
          error,
          appInstruction: ledgerZcashAppOpenErrorInstruction(l, network),
        ) ??
        l.receiveAddressLoadFailed;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l10n;
    final message = _message(context, ref);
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
