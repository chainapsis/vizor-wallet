import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/widgets/app_toast.dart';
import '../../../core/navigation/external_action_guard_provider.dart';
import '../../../providers/account_provider.dart';
import '../../home/providers/nu9_preparation_provider.dart';
import '../widgets/consolidate_notes_dialog.dart';
import 'nu9_hardware_signing.dart';

/// Home only opens a review. No proposal or signing is started by this action.
Future<void> showNu9Preparation({
  required BuildContext context,
  required WidgetRef ref,
  required String accountUuid,
}) async {
  final lease = ref.read(externalActionGuardProvider.notifier).tryProtect();
  if (lease == null) return;
  try {
    if (ref.read(nu9PreparationAccountProvider) != accountUuid) return;
    Future<bool> refreshWindow() async {
      try {
        return await ref.refresh(nu9PreparationWindowProvider.future) &&
            context.mounted &&
            ref.read(nu9PreparationAccountProvider) == accountUuid;
      } catch (_) {
        // An endpoint change or disposal invalidates the invitation.
        return false;
      }
    }

    final account = ref.read(accountProvider).asData?.value.activeAccount;
    if (account == null || account.uuid != accountUuid) return;
    final signer = account.hardwareSignerKind;
    if (signer == HardwareSignerKind.unavailable) return;

    ({int sent, int total})? submitted;
    await showConsolidateNotesModal(
      context: context,
      accountUuid: accountUuid,
      limitInfo: null,
      // Show the cancellable loading state while the observation is in flight.
      nu9Window: refreshWindow,
      onNu9Submitted: (sent, total) => submitted = (sent: sent, total: total),
      hardwareSignerKind: signer,
      onStartHardwareBatch: signer == null
          ? null
          : ({
              required proposal,
              required sendFlowId,
              required ownUnifiedAddress,
              required targetNotesMax,
              required priorPendingOutputsCount,
            }) => signNu9HardwareBatch(
              context: context,
              ref: ref,
              accountUuid: accountUuid,
              signer: signer,
              proposal: proposal,
              sendFlowId: sendFlowId,
              ownUnifiedAddress: ownUnifiedAddress,
              targetNotesMax: targetNotesMax,
              priorPendingOutputsCount: priorPendingOutputsCount,
            ),
    );
    final result = submitted;
    if (result != null &&
        context.mounted &&
        ref.context.mounted &&
        ref.read(accountProvider).asData?.value.activeAccountUuid ==
            accountUuid) {
      final l10n = context.l10n;
      showAppToast(
        context,
        result.sent == result.total
            ? l10n.sendConsolidateNu9Submitted(result.sent)
            : l10n.sendConsolidateNu9Progress(result.sent, result.total),
      );
    }
  } finally {
    lease.release();
  }
}
