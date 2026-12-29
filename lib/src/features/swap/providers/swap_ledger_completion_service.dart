import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/account_provider.dart';
import '../../ledger/services/ledger_operation_lifecycle.dart';
import '../../ledger/services/ledger_signed_operation_service.dart';
import '../models/swap_deposit_broadcast_result.dart';
import '../models/swap_hardware_broadcast_result.dart';
import '../models/swap_models.dart';
import 'swap_state_provider.dart';

typedef LedgerDepositResultPersistence =
    Future<void> Function(
      SwapIntent intent,
      SwapHardwareBroadcastResult broadcast,
    );

final ledgerDepositResultPersistenceProvider =
    Provider<LedgerDepositResultPersistence>(
      (ref) =>
          (intent, broadcast) => ref
              .read(swapStateProvider.notifier)
              .recordHardwareDepositBroadcast(
                intent: intent,
                broadcast: broadcast,
              ),
    );

final swapLedgerCompletionServiceProvider =
    Provider<SwapLedgerCompletionService>((ref) {
      return SwapLedgerCompletionService(
        lifecycle: ref.watch(ledgerOperationLifecycleProvider),
        operations: ref.watch(ledgerSignedOperationServiceProvider),
        persist: ref.watch(ledgerDepositResultPersistenceProvider),
        accountExists: (uuid) =>
            ref
                .read(accountProvider)
                .value
                ?.accounts
                .any((account) => account.uuid == uuid) ??
            false,
      );
    });

enum LedgerDepositBroadcastDisposition { accepted, expired, invalid }

/// Accepted results can be checkpointed and acknowledged, including partial
/// batches. Persistence retains their status; partial is not proof that the
/// provider deposit was funded.
LedgerDepositBroadcastDisposition classifyLedgerDepositBroadcastResult(
  LedgerSignedOperationBroadcastResult result,
) => classifyDepositBroadcast(status: result.status, txid: result.txid);

/// [classifyLedgerDepositBroadcastResult] for any hardware deposit's
/// broadcast status and transaction id; Vault deposits use it too.
LedgerDepositBroadcastDisposition classifyDepositBroadcast({
  required String status,
  required String txid,
}) {
  status = status.trim();
  if (status == 'expired') return LedgerDepositBroadcastDisposition.expired;
  final accepted = switch (status) {
    SwapDepositBroadcastStatus.partialBroadcast ||
    SwapDepositBroadcastStatus.broadcasted ||
    SwapDepositBroadcastStatus.broadcastUnknown ||
    SwapDepositBroadcastStatus.broadcastedStorageFailed => true,
    _ => false,
  };
  return accepted && txid.trim().isNotEmpty
      ? LedgerDepositBroadcastDisposition.accepted
      : LedgerDepositBroadcastDisposition.invalid;
}

/// UI callbacks are notifications only. Storage and acknowledgement stay in
/// this lease even when the initiating route or Activity panel is gone.
class SwapLedgerCompletionService {
  const SwapLedgerCompletionService({
    required this.lifecycle,
    required this.operations,
    required this.persist,
    required this.accountExists,
  });

  final LedgerOperationLifecycle lifecycle;
  final LedgerSignedOperationService operations;
  final LedgerDepositResultPersistence persist;
  final bool Function(String? uuid) accountExists;

  Future<void> complete(
    SwapIntent intent,
    LedgerSignedOperationBroadcastResult result,
  ) => lifecycle.run(() async {
    if (classifyLedgerDepositBroadcastResult(result) !=
        LedgerDepositBroadcastDisposition.accepted) {
      throw StateError('Ledger deposit result was not accepted for broadcast.');
    }
    if (!accountExists(intent.accountUuid)) {
      throw StateError('The Ledger account is no longer available.');
    }
    await persist(
      intent,
      SwapHardwareBroadcastResult(
        txHash: result.txid,
        status: result.status,
        message: result.message,
        notices: result.notices,
      ),
    );
    if (result.requiresAck) await operations.acknowledge(result.operationId);
  });
}
