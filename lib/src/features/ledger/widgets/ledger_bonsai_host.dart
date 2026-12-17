import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/layout/app_form_factor.dart';
import '../../../core/widgets/app_pane_modal_overlay.dart';
import '../../../core/navigation/external_action_guard_hold.dart';
import '../../../providers/account_provider.dart';
import '../services/ledger_device_selection.dart';
import 'ledger_access_recovery_modal.dart';
import 'mobile_ledger_signing_surface.dart';
import 'mobile/mobile_ledger_access_content.dart';

/// Key requests can start from Receive, Send or the vault. Keep the router
/// mounted while choosing a device. Signing hosts its own inline picker.
class LedgerBonsaiHost extends ConsumerWidget {
  const LedgerBonsaiHost({required this.child, super.key});
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final request = ref.watch(
      ledgerDeviceSelectionProvider.select(
        (pending) => pending?.useBonsaiPicker == true ? pending : null,
      ),
    );
    final account = request == null
        ? null
        : ref.watch(
            accountProvider.select((state) => state.value?.activeAccount),
          );
    return Stack(
      fit: StackFit.expand,
      children: [
        child,
        if (request != null &&
            account != null &&
            account.uuid == request.accountUuid)
          _picker(request, account),
      ],
    );
  }

  Widget _picker(LedgerDeviceSelectionRequest request, AccountInfo account) {
    final picker = ExternalActionGuardHold(
      key: ObjectKey(request),
      child: kAppFormFactor == AppFormFactor.mobile
          ? MobileLedgerSigningSurface(
              canLeave: true,
              onBack: request.cancel,
              child: MobileLedgerAccessContent(
                account: account,
                selectionRequest: request,
                onRetry: null,
                onClose: request.cancel,
              ),
            )
          : LedgerAccessRecoveryModal(
              account: account,
              selectionRequest: request,
              onRetry: null,
              onClose: request.cancel,
            ),
    );
    if (kAppFormFactor == AppFormFactor.mobile) return picker;
    return AppPaneModalOverlay(
      borderRadius: BorderRadius.zero,
      onDismiss: request.cancel,
      child: Material(type: MaterialType.transparency, child: picker),
    );
  }
}
