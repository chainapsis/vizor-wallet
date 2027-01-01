import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../main.dart' show log;
import '../../../core/storage/wallet_paths.dart';
import '../../../providers/rpc_endpoint_failover_provider.dart';
import '../../../providers/sync_provider.dart';
import '../../../rust/api/sync.dart' as rust_sync;
import '../../../rust/api/vault_send.dart';
import '../../send/services/sapling_params.dart';
import '../../send/services/send_flow.dart' show discardSendProposal;
import '../../send/widgets/vault_sign_dialog.dart' show VaultPaymentOpener;
import '../models/swap_hardware_broadcast_result.dart';
import '../models/swap_intent.dart';
import 'swap_deposit_resend.dart';
import 'swap_hardware_signing_service.dart' show createSwapZecDeposit;

final swapVaultDepositServiceProvider = Provider<SwapVaultDepositService>(
  (ref) => RustSwapVaultDepositService(ref),
);

/// A ZEC deposit proposal waiting for Vizor Vault to sign it.
class SwapVaultDeposit {
  const SwapVaultDeposit({
    required this.accountUuid,
    required this.proposalId,
    required this.sendFlowId,
    required this.needsSaplingParams,
  });

  final String accountUuid;
  final BigInt proposalId;
  final String sendFlowId;
  final bool needsSaplingParams;
}

/// Swap and Pay deposits for Vizor Vault accounts. Vault reviews the deposit
/// as an ordinary payment to an external transparent address.
abstract interface class SwapVaultDepositService {
  /// Proposes the deposit for [intent]. The caller owns the proposal and
  /// must sign it or [release] it.
  Future<SwapVaultDeposit> propose({
    required String accountUuid,
    required SwapIntent intent,
  });

  /// The owner factory for `signWithVault`.
  VaultPaymentOpener opener(
    SwapVaultDeposit deposit, {
    required String intentId,
  });

  /// Releases an unsigned deposit's proposal and refreshes the balance.
  /// Returns false when the release did not complete; the caller must not
  /// treat the deposit as cancelled then.
  Future<bool> release(SwapVaultDeposit deposit, {VaultPayment? payment});

  /// The transaction id of the deposit [payment] signed, known before it is
  /// sent.
  Future<String> depositTxid(VaultPayment payment);

  /// Broadcasts a signed deposit for swap intent [intentId]. Rust recorded it
  /// against the intent, and retained its inputs, when Vault signed it; from
  /// then on only [attempt] decides whether the intent may sign again. A
  /// failure Rust still marks retryable after a few resends leaves the
  /// attempt open. Any other failure means the deposit never left: Rust closed
  /// its attempt, and [payment] is cancelled.
  Future<SwapHardwareBroadcastResult> broadcast({
    required SwapVaultDeposit deposit,
    required VaultPayment payment,
    required String intentId,
    SaplingParamsStatus? saplingParams,
  });

  /// Rust's answer for [intentId]: closed (it may sign), pending, or a
  /// broadcast result to record and then [acknowledge].
  Future<VaultDepositAttempt> attempt(String intentId);

  /// Marks the result recorded without permitting a replacement deposit.
  Future<void> acknowledge(String intentId, String txid);
}

class RustSwapVaultDepositService implements SwapVaultDepositService {
  RustSwapVaultDepositService(this._ref);

  final Ref _ref;

  @override
  Future<SwapVaultDeposit> propose({
    required String accountUuid,
    required SwapIntent intent,
  }) async {
    // The same deposit proposal Keystone and Ledger sign, without a PCZT:
    // Vault builds its originals from the proposal.
    final draft = await createSwapZecDeposit(
      _ref,
      accountUuid: accountUuid,
      intent: intent,
      signerLabel: 'Vizor Vault', // l10n-ignore: device name
      pczt: false,
    );
    return SwapVaultDeposit(
      accountUuid: draft.accountUuid,
      proposalId: draft.proposalId,
      sendFlowId: draft.sendFlowId,
      needsSaplingParams: draft.needsSaplingParams,
    );
  }

  @override
  VaultPaymentOpener opener(
    SwapVaultDeposit deposit, {
    required String intentId,
  }) => (profile) async {
    final endpoint = _ref.read(rpcEndpointFailoverProvider).current;
    return prepareVaultPayment(
      dbPath: await getWalletDbPath(),
      lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
      network: endpoint.networkName,
      accountUuid: deposit.accountUuid,
      proposalId: deposit.proposalId,
      sendFlowId: deposit.sendFlowId,
      qrProfile: profile,
      depositIntentId: intentId,
    );
  };

  @override
  Future<bool> release(SwapVaultDeposit deposit, {VaultPayment? payment}) =>
      // The release every signer uses: retried, then the balance refreshed.
      // Idempotent: a cancelled Vault owner already released it, and a
      // checkpointed deposit keeps its inputs.
      discardSendProposal(
        payment: payment,
        proposalId: deposit.proposalId,
        sendFlowId: deposit.sendFlowId,
        logContext: 'SwapVaultDeposit',
        syncNotifier: _ref.read(syncProvider.notifier),
        accountUuid: deposit.accountUuid,
      );

  @override
  Future<String> depositTxid(VaultPayment payment) async =>
      (await payment.preparedTransactions()).single.txid;

  @override
  Future<SwapHardwareBroadcastResult> broadcast({
    required SwapVaultDeposit deposit,
    required VaultPayment payment,
    required String intentId,
    SaplingParamsStatus? saplingParams,
  }) async {
    if (deposit.needsSaplingParams && saplingParams?.complete != true) {
      await payment.cancel();
      throw StateError('Sapling parameters are missing');
    }
    final rust_sync.StoreAndBroadcastPcztsResult stored;
    try {
      // Inside the cleanup boundary: an endpoint that cannot be readied must
      // still release the signed owner and refresh the balance.
      final endpoint = await _ref
          .read(rpcEndpointFailoverProvider.notifier)
          .ensureReady();
      stored = await resendHardwareDepositWhileRetryable(
        () => payment.broadcastDeposit(
          intentId: intentId,
          lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
          spendParamsPath: deposit.needsSaplingParams
              ? saplingParams!.spendPath
              : null,
          outputParamsPath: deposit.needsSaplingParams
              ? saplingParams!.outputPath
              : null,
        ),
      );
    } catch (error) {
      log(
        'SwapVaultDeposit: broadcast failed flow=${deposit.sendFlowId}: $error',
      );
      // Never releases an attempt Rust still holds open: that one settles
      // from the chain.
      try {
        await payment.cancel();
      } catch (cancelError) {
        log('SwapVaultDeposit: release after failure failed: $cancelError');
      }
      rethrow;
    } finally {
      try {
        await _ref.read(syncProvider.notifier).refreshAfterSend();
      } catch (error) {
        log('SwapVaultDeposit: refreshAfterSend failed: $error');
      }
    }
    return SwapHardwareBroadcastResult(
      txHash: stored.txids
          .split(',')
          .map((txid) => txid.trim())
          .firstWhere((txid) => txid.isNotEmpty, orElse: () => ''),
      status: stored.status,
      message: stored.message,
      notices: stored.notices,
    );
  }

  @override
  Future<VaultDepositAttempt> attempt(String intentId) async {
    final endpoint = _ref.read(rpcEndpointFailoverProvider).current;
    return vaultDepositAttempt(
      dbPath: await getWalletDbPath(),
      lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
      network: endpoint.networkName,
      intentId: intentId,
    );
  }

  @override
  Future<void> acknowledge(String intentId, String txid) async {
    await acknowledgeVaultDeposit(
      dbPath: await getWalletDbPath(),
      network: _ref.read(rpcEndpointFailoverProvider).current.networkName,
      intentId: intentId,
      expectedTxid: txid,
    );
  }
}
