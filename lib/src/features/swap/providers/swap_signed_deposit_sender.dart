import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge.dart'
    show PanicException;

import '../../../../main.dart' show log;
import '../../../rust/api/sync.dart' show BroadcastNotice;
import '../../home/services/transparent_shielding_service.dart'
    show isHardwareBroadcastRetryable;
import '../models/swap_deposit_broadcast_result.dart';
import '../models/swap_hardware_broadcast_result.dart';
import '../models/swap_models.dart';
import 'swap_ledger_completion_service.dart'
    show LedgerDepositBroadcastDisposition, classifyDepositBroadcast;
import 'swap_state_provider.dart';

/// What became of a deposit Keystone or Vizor Vault signed.
sealed class SwapSignedDepositOutcome {
  const SwapSignedDepositOutcome();
}

/// It was sent, or may have been: its order is saved.
class SwapSignedDepositSent extends SwapSignedDepositOutcome {
  const SwapSignedDepositSent(this.result);

  final SwapHardwareBroadcastResult result;
}

/// It never left, and its order is in memory only again. Either [refusal],
/// what the send answered, or [error] says why.
class SwapSignedDepositNotSent extends SwapSignedDepositOutcome {
  const SwapSignedDepositNotSent({
    this.refusal,
    this.error,
    this.released = true,
  });

  final SwapHardwareBroadcastResult? refusal;
  final Object? error;

  /// Whether the deposit's inputs are free to sign again.
  final bool released;
}

/// Whether a deposit send that threw [error] may still have reached the
/// network. Rust reports every uncertain send as a result and raises errors
/// only before submission, except these two.
bool hardwareDepositMayHaveLeft(Object error) =>
    isHardwareBroadcastRetryable(error) || error is PanicException;

final swapSignedDepositSenderProvider = Provider<SwapSignedDepositSender>(
  SwapSignedDepositSender.new,
);

/// Sends a deposit its device already signed: saves the order, sends the
/// deposit, then records the result or drops the order again. It holds no
/// widget, so the order survives its page going away. Ledger's outbox runs
/// the same steps itself (see SwapLedgerSigningOverlay).
class SwapSignedDepositSender {
  const SwapSignedDepositSender(this._ref);

  final Ref _ref;

  Future<SwapSignedDepositOutcome> send({
    required SwapIntent intent,
    required Future<String> Function() txid,
    required Future<SwapHardwareBroadcastResult> Function() broadcast,
    required Future<void> Function(SwapHardwareBroadcastResult result) record,

    /// Frees the inputs of a deposit that never left. Idempotent.
    required Future<bool> Function() release,
  }) async {
    final notifier = _ref.read(swapStateProvider.notifier);
    final String depositTxid;
    try {
      depositTxid = await txid();
      await notifier.saveHardwareDepositBeforeSending(
        intent: intent,
        txid: depositTxid,
      );
    } catch (error) {
      log(
        'SwapSignedDeposit: not sent, order not saved '
        'intent=${shortSwapLogValue(intent.id)}: $error',
      );
      return SwapSignedDepositNotSent(
        error: error,
        released: await _released(release),
      );
    }

    SwapHardwareBroadcastResult result;
    try {
      result = await broadcast();
    } catch (error) {
      log(
        'SwapSignedDeposit: broadcast failed '
        'intent=${shortSwapLogValue(intent.id)}: $error',
      );
      if (!hardwareDepositMayHaveLeft(error)) {
        await notifier.dropUnsentHardwareDeposit(
          intent: intent,
          txid: depositTxid,
        );
        return SwapSignedDepositNotSent(
          error: error,
          released: await _released(release),
        );
      }
      result = _uncertain(depositTxid);
    }
    switch (classifyDepositBroadcast(
      status: result.status,
      txid: result.txHash,
    )) {
      case LedgerDepositBroadcastDisposition.accepted:
        break;
      case LedgerDepositBroadcastDisposition.expired:
        // Refused before submission, and Rust released its inputs.
        await notifier.dropUnsentHardwareDeposit(
          intent: intent,
          txid: depositTxid,
        );
        return SwapSignedDepositNotSent(refusal: result);
      case LedgerDepositBroadcastDisposition.invalid:
        // An answer this build cannot read proves nothing.
        result = _uncertain(
          depositTxid,
          message: result.message,
          notices: result.notices,
        );
    }
    try {
      await record(result);
    } catch (error) {
      // The order is already saved as a deposit that may have been sent.
      log(
        'SwapSignedDeposit: result not recorded '
        'intent=${shortSwapLogValue(intent.id)}: $error',
      );
    } finally {
      notifier.endHardwareDepositSending(intent.id);
      notifier.clearPendingHardwareSigningIntent(intent.id);
    }
    return SwapSignedDepositSent(result);
  }

  SwapHardwareBroadcastResult _uncertain(
    String txid, {
    String? message,
    List<BroadcastNotice> notices = const [],
  }) => SwapHardwareBroadcastResult(
    txHash: txid,
    status: SwapDepositBroadcastStatus.broadcastUnknown,
    message: message,
    notices: notices,
  );

  Future<bool> _released(Future<bool> Function() release) async {
    try {
      return await release();
    } catch (error) {
      log('SwapSignedDeposit: release failed: $error');
      return false;
    }
  }
}
