import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_modal_card.dart';
import '../../../core/widgets/app_pane_modal_overlay.dart';
import '../../../core/navigation/external_action_guard_hold.dart';
import '../../../providers/account_provider.dart';
import '../ledger_capability.dart';
import '../services/ledger_device_selection.dart';
import '../services/ledger_receive_progress.dart';
import '../services/ledger_signing_service.dart';
import 'ledger_modal_content.dart';
import 'ledger_procedure.dart';
import 'mobile/mobile_ledger_sheet_content.dart';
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
    final progress = ref.watch(ledgerReceiveProgressProvider);
    final account = request == null && progress == null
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
          _surface(request, account, null, request.cancel)
        else if (progress != null && account?.uuid == progress.accountUuid)
          _surface(
            null,
            account!,
            progress.step,
            progress.step == LedgerReceiveStep.approving
                ? () async {
                    if (ref.read(ledgerReceiveProgressProvider) != progress) {
                      return;
                    }
                    await ref.read(ledgerOperationCancellerProvider)();
                  }
                : null,
          ),
      ],
    );
  }

  Widget _surface(
    LedgerDeviceSelectionRequest? request,
    AccountInfo account,
    LedgerReceiveStep? step,
    VoidCallback? close,
  ) {
    final mobile = kAppFormFactor == AppFormFactor.mobile;
    final content = step != null
        ? _AddressProcedure(step: step, onClose: close)
        : mobile
        ? MobileLedgerAccessContent(
            key: ObjectKey(request),
            account: account,
            selectionRequest: request,
            onRetry: null,
            onClose: close,
          )
        : LedgerAccessRecoveryModal(
            key: ObjectKey(request),
            account: account,
            selectionRequest: request,
            onRetry: null,
            onClose: close,
          );
    final surface = ExternalActionGuardHold(
      key: ValueKey(account.uuid),
      child: mobile
          ? MobileLedgerSigningSurface(
              canLeave: close != null,
              onBack: close ?? () {},
              child: content,
            )
          : content,
    );
    if (mobile) return surface;
    return AppPaneModalOverlay(
      borderRadius: BorderRadius.zero,
      barrierDismissible: close != null,
      onDismiss: close ?? () {},
      child: Material(type: MaterialType.transparency, child: surface),
    );
  }
}

class _AddressProcedure extends StatelessWidget {
  const _AddressProcedure({required this.step, required this.onClose});
  final LedgerReceiveStep step;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final approving = step == LedgerReceiveStep.approving;
    const mobile = kAppFormFactor == AppFormFactor.mobile;
    final procedure = LedgerProcedure(
      topPadding: 0,
      currentStep: approving ? 2 : 3,
      steps: [
        LedgerStep(l.commonConnectLedger),
        LedgerStep(l.ledgerStepOpenApp(kLedgerZcashTestAppName)),
        LedgerStep(
          l.receiveHardwareApprove,
          message: approving ? l.receiveHardwareApproveDesktop : null,
          requiresDeviceAction: approving,
          busy: approving,
        ),
        LedgerStep(
          l.receivePrepareAddress,
          message: approving ? null : l.ledgerSigningKeepLedgerConnected,
          busy: !approving,
        ),
      ],
    );
    if (mobile) {
      return MobileLedgerSheetContent(
        title: l.keystoneBonsaiAddressTitle,
        onClose: onClose,
        children: [procedure],
      );
    }
    return LedgerModalContent(
      title: l.keystoneBonsaiAddressTitle,
      footer: onClose == null
          ? null
          : Center(
              child: AppButton(
                size: AppButtonSize.mediumLarge,
                variant: AppButtonVariant.ghost,
                minWidth: kAppModalButtonMinWidth,
                onPressed: onClose,
                child: Text(l.commonCancel),
              ),
            ),
      child: procedure,
    );
  }
}
