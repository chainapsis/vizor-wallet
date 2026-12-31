import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../main.dart' show log;
import '../../../core/storage/wallet_paths.dart';
import '../../../providers/rpc_endpoint_failover_provider.dart';
import '../../../providers/sync_provider.dart';
import '../../../rust/api/sync.dart' as rust_sync;
import '../../../rust/api/vault_send.dart';
import '../../home/services/transparent_shielding_service.dart'
    show isHardwareBroadcastRetryable;
import '../../send/services/sapling_params.dart';
import '../../send/services/send_flow.dart' show discardSendProposal;
import '../../send/widgets/vault_sign_dialog.dart' show VaultPaymentOpener;
import '../models/swap_hardware_broadcast_result.dart';
import '../models/swap_intent.dart';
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

/// A signed Vault deposit whose broadcast Rust refused until private
/// recovery catches up. Rust keeps its attempt open and its inputs reserved,
/// so the next Sign for the intent sends these signatures again instead of
/// asking Vault to sign again, as Keystone keeps its signature for Retry.
class KeptVaultDeposit {
  const KeptVaultDeposit({
    required this.deposit,
    required this.payment,
    this.saplingParams,
  });

  final SwapVaultDeposit deposit;
  final VaultPayment payment;
  final SaplingParamsStatus? saplingParams;
}

/// Thrown by [SwapVaultDepositService.broadcast] when nothing was sent and
/// the signed payment stays open for the same signatures to go again: the
/// caller keeps it ([VaultDepositRetry]) instead of releasing the deposit.
class VaultDepositKeptForRetry implements Exception {
  const VaultDepositKeptForRetry(this.cause);

  final Object cause;

  @override
  String toString() => 'Vault deposit kept for retry: $cause'; // l10n-ignore: internal retry diagnostic
}

/// Kept Vault deposits by swap intent id. Its state is the intents holding
/// one, whose deposit page offers Sign while Rust holds the attempt open.
class VaultDepositRetry extends Notifier<Set<String>> {
  final Map<String, KeptVaultDeposit> _kept = {};

  @override
  Set<String> build() {
    ref.onDispose(() {
      for (final kept in _kept.values) {
        _drop(kept);
      }
      _kept.clear();
    });
    return const {};
  }

  KeptVaultDeposit? take(String intentId) {
    final kept = _kept.remove(intentId);
    if (kept != null) _publish();
    return kept;
  }

  void keep(String intentId, KeptVaultDeposit kept) {
    final previous = _kept[intentId];
    _kept[intentId] = kept;
    _publish();
    if (previous != null && !identical(previous.payment, kept.payment)) {
      _drop(previous);
    }
  }

  /// Cancelling never releases a checkpointed attempt's inputs: the attempt
  /// still settles from the chain.
  void _drop(KeptVaultDeposit kept) => unawaited(
    kept.payment.cancel().catchError(
      (Object error) => log('SwapVaultDeposit: kept owner not closed: $error'),
    ),
  );

  void _publish() => state = Set.unmodifiable(_kept.keys);
}

final vaultDepositRetryProvider =
    NotifierProvider<VaultDepositRetry, Set<String>>(VaultDepositRetry.new);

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

  /// Broadcasts a signed deposit for swap intent [intentId]. Before the
  /// first attempt Rust records it against the intent in the wallet
  /// database and retains its inputs; from then on only [attempt] decides
  /// whether the intent may sign again. A failure Rust marks retryable
  /// keeps [payment] and throws [VaultDepositKeptForRetry]; so does a
  /// [retrying] resend that fails before reaching Rust, whose attempt Rust
  /// still holds. Any other failure cancels [payment], after Rust closed the
  /// attempt of a deposit that never left.
  Future<SwapHardwareBroadcastResult> broadcast({
    required SwapVaultDeposit deposit,
    required VaultPayment payment,
    required String intentId,
    SaplingParamsStatus? saplingParams,
    bool retrying = false,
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
  }) => (profile, _) async {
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
  Future<SwapHardwareBroadcastResult> broadcast({
    required SwapVaultDeposit deposit,
    required VaultPayment payment,
    required String intentId,
    SaplingParamsStatus? saplingParams,
    bool retrying = false,
  }) async {
    if (deposit.needsSaplingParams && saplingParams?.complete != true) {
      await payment.cancel();
      throw StateError('Sapling parameters are missing');
    }
    final rust_sync.StoreAndBroadcastPcztsResult stored;
    var reachedRust = false;
    try {
      // Inside the cleanup boundary: an endpoint that cannot be readied must
      // still release the signed owner and refresh the balance.
      final endpoint = await _ref
          .read(rpcEndpointFailoverProvider.notifier)
          .ensureReady();
      reachedRust = true;
      stored = await payment.broadcastDeposit(
        intentId: intentId,
        lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
        spendParamsPath: deposit.needsSaplingParams
            ? saplingParams!.spendPath
            : null,
        outputParamsPath: deposit.needsSaplingParams
            ? saplingParams!.outputPath
            : null,
      );
    } catch (error) {
      log(
        'SwapVaultDeposit: broadcast failed flow=${deposit.sendFlowId}: $error',
      );
      // Rust kept the attempt, its inputs and this owner: the same
      // signatures go again once the wallet catches up. A resend that never
      // reached Rust left its open attempt as it was.
      if (isHardwareBroadcastRetryable(error) || (retrying && !reachedRust)) {
        throw VaultDepositKeptForRetry(error);
      }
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
