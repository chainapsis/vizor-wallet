import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/theme/app_theme.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/app_security_provider.dart';
import '../../../providers/rpc_endpoint_provider.dart';
import '../../../providers/signer_capabilities.dart';
import '../../../rust/api/sync.dart' as rust_sync;
import '../screens/mobile/mobile_ledger_send_sign_screen.dart';
import '../widgets/consolidate_notes_dialog.dart';
import '../widgets/vault_sign_dialog.dart';
import 'note_consolidation_service.dart';
import 'send_flow.dart';

final nu9LedgerSigningSurfaceProvider = Provider(
  (_) =>
      (SendReviewArgs review, LedgerConsolidationSession session) =>
          MobileLedgerSendSignScreen(args: review, consolidation: session),
);

/// Both signers use exactly the transaction reserved by the consolidation
/// review. The parent owns proposal cleanup on every non-broadcast exit.
Future<ConsolidateNotesHardwareBatchResult> signNu9HardwareBatch({
  required BuildContext context,
  required WidgetRef ref,
  required String accountUuid,
  required HardwareSignerKind signer,
  required rust_sync.ConsolidationBatchProposalResult proposal,
  required String sendFlowId,
  required String ownUnifiedAddress,
  required int targetNotesMax,
  required int priorPendingOutputsCount,
}) async {
  const cancelled = ConsolidateNotesHardwareBatchResult.cancelled();
  if (!context.mounted || !ref.context.mounted) return cancelled;
  final l10n = context.l10n;
  final network = ref.read(rpcEndpointProvider).networkName;
  bool valid() {
    if (!context.mounted ||
        !ref.context.mounted ||
        !ref.read(appSecurityProvider).isUnlocked ||
        ref.read(rpcEndpointProvider).networkName != network) {
      return false;
    }
    final account = ref.read(accountProvider).asData?.value.activeAccount;
    return account != null &&
        account.uuid == accountUuid &&
        account.hardwareSignerKind == signer &&
        (signer == HardwareSignerKind.ledger ||
            SignerCapabilities.of(account, network: network).isUsableVault);
  }

  if (!valid()) return cancelled;
  final review = SendReviewArgs(
    proposalId: proposal.proposalId,
    sendFlowId: sendFlowId,
    proposalAccountUuid: accountUuid,
    address: ownUnifiedAddress,
    addressType: 'unified',
    amountZatoshi: proposal.outputZatoshi,
    feeZatoshi: proposal.feeZatoshi,
    needsSaplingParams: false,
    flowKind: SendFlowKind.consolidation,
    consolidationTargetNotesMax: targetNotesMax,
    consolidationPriorPendingOutputsCount: priorPendingOutputsCount,
    consolidationRemainingSpendable: proposal.remainingSpendableNoteCount,
    consolidationNeedsMoreBatches: proposal.needsMoreBatches,
    consolidationNeedsMoreAfterConfirmation:
        proposal.needsMoreAfterConfirmation,
  );
  ConsolidateNotesHardwareBatchResult submitted({
    required bool pending,
    String? message,
  }) => ConsolidateNotesHardwareBatchResult(
    status: ConsolidateNotesHardwareBatchStatus.broadcasted,
    inputsConsolidated: pending ? 0 : proposal.inputsCount,
    statusMessage: message,
    needsMoreBatches: proposal.needsMoreBatches,
    needsMoreAfterConfirmation: proposal.needsMoreAfterConfirmation,
    hasPendingBroadcast: pending,
  );

  final session = LedgerConsolidationSession(valid);

  // After a checkpoint, the Ledger outbox can broadcast even if the modal
  // closes. Don't release these inputs or offer another approval.
  Future<ConsolidateNotesHardwareBatchResult> interruptedCheckpoint() async {
    await retainSendProposalLockUntilExpiry(
      proposalId: proposal.proposalId,
      sendFlowId: sendFlowId,
      logContext: 'Nu9Consolidation(ledger)', // l10n-ignore: diagnostic label
    );
    // A terminal save failure gives no assurance that recovery can retry.
    if (session.checkpointTerminal) {
      return ConsolidateNotesHardwareBatchResult(
        status: ConsolidateNotesHardwareBatchStatus.failed,
        proposalConsumed: true,
        errorMessage: l10n.sendLedgerCouldNotVerifySaved,
      );
    }
    return submitted(pending: true);
  }

  final broadcast = ref.read(consolidationBroadcastProvider);
  VaultSignedReview? vault;
  LedgerBroadcastArgs? ledger;
  try {
    if (signer == HardwareSignerKind.ledger) {
      final theme = context.appTheme;
      final container = ProviderScope.containerOf(context, listen: false);
      final surface = ref.read(nu9LedgerSigningSurfaceProvider)(
        review,
        session,
      );
      ledger = await showDialog<LedgerBroadcastArgs>(
        context: context,
        barrierDismissible: false,
        barrierColor: kAppFormFactor == AppFormFactor.mobile
            ? Colors.transparent
            : context.colors.background.neutralScrim,
        useSafeArea: false,
        builder: (_) => UncontrolledProviderScope(
          container: container,
          child: AppTheme(
            data: theme,
            child: Material(type: MaterialType.transparency, child: surface),
          ),
        ),
      );
      if (ledger == null || !valid()) {
        if (session.checkpointStarted) return await interruptedCheckpoint();
        return cancelled;
      }
    } else {
      final signed = await prepareSendStatus(ref, review, signer);
      if (signed is! VaultSignedReview) return cancelled;
      vault = signed;
      if (!valid()) return cancelled;
    }
    final outcome = await broadcast(
      ref: ref,
      l10n: l10n,
      args: vault ?? review,
      ledger: ledger,
      confirmSaplingParamsDownload: () async => false,
      shouldAbort: () async => !valid(),
    );
    if (outcome.proposalConsumed) vault = null;
    switch (outcome.phase) {
      case SendBroadcastPhase.succeeded:
        return submitted(pending: false);
      case SendBroadcastPhase.pendingBroadcast:
        return submitted(pending: true, message: outcome.statusMessage);
      case SendBroadcastPhase.aborted:
        return ledger == null ? cancelled : submitted(pending: true);
      case SendBroadcastPhase.failed:
        return ConsolidateNotesHardwareBatchResult(
          status: ConsolidateNotesHardwareBatchStatus.failed,
          proposalConsumed: outcome.proposalConsumed,
          errorMessage: outcome.error ?? l10n.sendConsolidateErrorGeneric,
        );
    }
  } catch (error) {
    if (session.checkpointStarted) return interruptedCheckpoint();
    return ConsolidateNotesHardwareBatchResult.failed(
      friendlyConsolidationError(l10n, error),
    );
  } finally {
    // No Send receipt here to retain a retriable signed Vault owner. Close
    // it before the parent retries release and reconciles the balance.
    await vault?.payment.cancel();
  }
}
