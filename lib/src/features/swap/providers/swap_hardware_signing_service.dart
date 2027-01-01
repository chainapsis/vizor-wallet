import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../main.dart' show log;
import '../../../core/storage/wallet_paths.dart';
import '../../../providers/rpc_endpoint_failover_provider.dart';
import '../../../providers/rpc_endpoint_provider.dart';
import '../../../providers/sync_provider.dart';
import '../../../rust/api/sync.dart' as rust_sync;
import '../../keystone/services/keystone_batch_signing.dart';
import '../../home/services/transparent_shielding_service.dart'
    show isHardwareBroadcastRetryable;
import '../../send/services/sapling_params.dart';
import '../../send/services/send_flow.dart';
import '../models/swap_models.dart';
import 'swap_deposit_resend.dart';
import 'swap_deposit_sender.dart' show proposeZecDeposit;

final swapHardwareSigningServiceProvider = Provider<SwapHardwareSigningService>(
  (ref) => RustSwapHardwareSigningService(ref),
);

abstract interface class SwapHardwareSigningService {
  Future<SwapHardwarePcztDraft> createZecDepositPczt({
    required String accountUuid,
    required SwapIntent intent,
  });

  Future<List<String>> encodeSigningUrParts({
    required SwapHardwarePcztDraft draft,
  });

  Future<List<int>> decodeSigningResponse({
    required SwapHardwarePcztDraft draft,
    required List<int> responseCbor,
  });

  Future<List<int>> addProofsForSigning({
    required SwapHardwarePcztDraft draft,
    String? spendParamsPath,
    String? outputParamsPath,
  });

  Future<void> discardPcztDraft({required SwapHardwarePcztDraft draft});

  /// The transaction id of a deposit, known before it is sent.
  String depositTxid(List<int> pcztWithProofsBytes);

  /// Settles the proposal lock after a separately checkpointed Ledger
  /// broadcast. A null or uncertain status keeps the lock until height expiry
  /// so retrying the durable signed operation cannot race a second spend.
  Future<void> settlePcztDraftAfterLedgerBroadcast({
    required SwapHardwarePcztDraft draft,
    required String? status,
  });

  /// Takes ownership of [draft]'s proposal lock on entry. The implementation
  /// must release it for definite completion/failure or retain it through its
  /// height expiry when broadcast acceptance is ambiguous.
  Future<rust_sync.ExtractAndBroadcastPcztResult> broadcastSignedPczt({
    required SwapHardwarePcztDraft draft,
    required List<int> pcztWithProofsBytes,
    required List<int> pcztWithSignaturesBytes,
    String? spendParamsPath,
    String? outputParamsPath,
  });
}

class SwapHardwarePcztDraft {
  const SwapHardwarePcztDraft({
    required this.accountUuid,
    required this.pcztBytes,
    required this.needsSaplingParams,
    required this.feeZatoshi,
    required this.proposalId,
    required this.sendFlowId,
  });

  final List<int> pcztBytes;
  final String accountUuid;
  final bool needsSaplingParams;
  final BigInt feeZatoshi;
  final BigInt proposalId;
  final String sendFlowId;
}

/// A deposit Keystone signed, handed from its signing surface to the deposit
/// page, which sends it. The page owns [draft]'s proposal from then on.
class SwapSignedKeystoneDeposit {
  const SwapSignedKeystoneDeposit({
    required this.draft,
    required this.pcztWithProofs,
    required this.signatures,
    this.saplingParams,
  });

  final SwapHardwarePcztDraft draft;
  final List<int> pcztWithProofs;
  final List<int> signatures;
  final SaplingParamsStatus? saplingParams;
}

class RustSwapHardwareSigningService implements SwapHardwareSigningService {
  RustSwapHardwareSigningService(this._ref);

  final Ref _ref;

  @override
  Future<SwapHardwarePcztDraft> createZecDepositPczt({
    required String accountUuid,
    required SwapIntent intent,
  }) => createSwapZecDeposit(
    _ref,
    accountUuid: accountUuid,
    intent: intent,
    signerLabel: 'Keystone', // l10n-ignore: device name
    pczt: true,
  );

  @override
  Future<List<String>> encodeSigningUrParts({
    required SwapHardwarePcztDraft draft,
  }) async {
    final request = await buildKeystoneBatchSigningRequest(
      requestId: _swapKeystoneRequestId(draft),
      pczts: [
        KeystoneBatchPcztSource(
          id: _swapKeystoneMessageId,
          pcztBytes: draft.pcztBytes,
        ),
      ],
    );
    return request.urParts;
  }

  @override
  Future<List<int>> decodeSigningResponse({
    required SwapHardwarePcztDraft draft,
    required List<int> responseCbor,
  }) async {
    final prepared = await rust_sync.preparePcztForKeystoneBatch(
      pcztBytes: draft.pcztBytes,
    );
    final request = KeystoneBatchSigningRequest(
      requestId: _swapKeystoneRequestId(draft),
      messageIds: const [_swapKeystoneMessageId],
      expectedSignatureCounts: [prepared.expectedSignatureCount],
      urParts: const [],
    );
    final signatureBlobs = await request.decodeResponse(responseCbor);
    if (signatureBlobs.length != 1) {
      throw StateError('Keystone returned an invalid swap signature count.');
    }
    return signatureBlobs.single;
  }

  @override
  Future<List<int>> addProofsForSigning({
    required SwapHardwarePcztDraft draft,
    String? spendParamsPath,
    String? outputParamsPath,
  }) async {
    return rust_sync.addProofsToPczt(
      pcztBytes: draft.pcztBytes,
      spendParamsPath: draft.needsSaplingParams ? spendParamsPath : null,
      outputParamsPath: draft.needsSaplingParams ? outputParamsPath : null,
    );
  }

  @override
  Future<void> discardPcztDraft({required SwapHardwarePcztDraft draft}) async {
    final released = await discardSendProposal(
      proposalId: draft.proposalId,
      sendFlowId: draft.sendFlowId,
      accountUuid: draft.accountUuid,
      syncNotifier: _ref.read(syncProvider.notifier),
      logContext: 'SwapHardwareSigning',
    );
    if (!released) {
      throw StateError('Could not finish cancelling. Please try again.');
    }
  }

  @override
  String depositTxid(List<int> pcztWithProofsBytes) =>
      rust_sync.getPcztTxid(pcztBytes: pcztWithProofsBytes);

  Future<void> _retainPcztDraftLockUntilExpiry({
    required SwapHardwarePcztDraft draft,
  }) async {
    try {
      await rust_sync.retainProposalLockUntilExpiry(
        proposalId: draft.proposalId,
        sendFlowId: draft.sendFlowId,
      );
      log(
        'SwapHardwareSigning: retained deposit input lock until expiry '
        'flow=${draft.sendFlowId} proposal=${draft.proposalId}',
      );
    } catch (e) {
      log(
        'SwapHardwareSigning: retain deposit proposal lock failed '
        'flow=${draft.sendFlowId} proposal=${draft.proposalId} error=$e',
      );
      rethrow;
    }
  }

  @override
  Future<void> settlePcztDraftAfterLedgerBroadcast({
    required SwapHardwarePcztDraft draft,
    required String? status,
  }) async {
    if (status == null ||
        status == 'broadcast_unknown' ||
        status == 'broadcasted_storage_failed') {
      await _retainPcztDraftLockUntilExpiry(draft: draft);
      return;
    }
    await discardPcztDraft(draft: draft);
  }

  @override
  Future<rust_sync.ExtractAndBroadcastPcztResult> broadcastSignedPczt({
    required SwapHardwarePcztDraft draft,
    required List<int> pcztWithProofsBytes,
    required List<int> pcztWithSignaturesBytes,
    String? spendParamsPath,
    String? outputParamsPath,
  }) async {
    final dbPath = await getWalletDbPath();
    final endpoint = await _ref
        .read(rpcEndpointFailoverProvider.notifier)
        .ensureReady();
    final rust_sync.StoreAndBroadcastPcztsResult stored;
    try {
      stored = await resendHardwareDepositWhileRetryable(
        () => rust_sync.storeAndBroadcastPcztsWithKeystoneSignaturesForProposal(
          dbPath: dbPath,
          lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
          network: endpoint.networkName,
          proposalId: draft.proposalId,
          sendFlowId: draft.sendFlowId,
          pcztWithProofs: [Uint8List.fromList(pcztWithProofsBytes)],
          signatureBlobs: [Uint8List.fromList(pcztWithSignaturesBytes)],
          spendParamsPath: spendParamsPath,
          outputParamsPath: outputParamsPath,
        ),
      );
    } catch (error) {
      // Rust kept the proposal, and the deposit counts as one that may have
      // been sent: its inputs stay locked until it expires.
      if (isHardwareBroadcastRetryable(error)) {
        try {
          await _retainPcztDraftLockUntilExpiry(draft: draft);
        } catch (_) {
          // Logged. The send's own error says what became of the deposit.
        }
      }
      rethrow;
    }
    final result = rust_sync.ExtractAndBroadcastPcztResult(
      txid: stored.txids
          .split(',')
          .map((txid) => txid.trim())
          .firstWhere((txid) => txid.isNotEmpty, orElse: () => ''),
      status: stored.status,
      message: stored.message,
      notices: stored.notices,
    );
    try {
      await _ref.read(syncProvider.notifier).refreshAfterSend();
    } catch (e) {
      log('SwapHardwareSigning: refreshAfterSend failed: $e');
    }
    return result;
  }
}

const _swapKeystoneMessageId = 'swap-deposit';

String _swapKeystoneRequestId(SwapHardwarePcztDraft draft) =>
    'vizor-${draft.sendFlowId}';

/// The ZEC deposit proposal every hardware signer funds a swap with.
/// Keystone and Ledger also get its PCZT. Vizor Vault builds its originals
/// from the proposal itself, so [pczt] false returns the proposal alone,
/// owned by the caller, who must sign or release it.
Future<SwapHardwarePcztDraft> createSwapZecDeposit(
  Ref ref, {
  required String accountUuid,
  required SwapIntent intent,
  required String signerLabel,
  required bool pczt,
}) async {
  if (intent.direction != SwapDirection.zecToExternal) {
    throw StateError('Only ZEC deposit swaps can create a deposit PCZT');
  }
  if (intent.privateAddress != (intent.swapRefundIndex != null) ||
      (pczt && intent.privateAddress)) {
    throw StateError('Invalid private swap deposit reservation');
  }
  final depositAddress = intent.depositAddress?.trim();
  if (depositAddress == null || depositAddress.isEmpty) {
    throw StateError('Swap deposit address is missing');
  }
  await _rejectTexDeposit(
    depositAddress,
    networkName: ref.read(rpcEndpointProvider).networkName,
    signerLabel: signerLabel,
  );
  final amountZatoshi = zecDepositAmountZatoshiForIntent(intent);
  final sendFlowId = _newSwapHardwareFlowId('deposit');
  return ref
      .read(syncProvider.notifier)
      .runWithAuthoritativeSpendable(
        accountUuid: accountUuid,
        operation: () async {
          final dbPath = await getWalletDbPath();
          final endpoint = await ref
              .read(rpcEndpointFailoverProvider.notifier)
              .ensureReady();
          BigInt? proposalId;
          var proposalConsumed = false;

          try {
            log(
              'SwapHardwareSigning: deposit propose begin flow=$sendFlowId '
              'intent=${_shortSwapValue(intent.id)} '
              'deposit=${_shortSwapValue(depositAddress)} '
              'zatoshi=$amountZatoshi',
            );
            final proposal = await proposeZecDeposit(
              refundIndex: intent.swapRefundIndex,
              dbPath: dbPath,
              network: endpoint.networkName,
              accountUuid: accountUuid,
              sendFlowId: sendFlowId,
              depositAddress: depositAddress,
              amountZatoshi: amountZatoshi,
            );
            proposalId = proposal.proposalId;
            if (!pczt) {
              proposalConsumed = true;
              log(
                'SwapHardwareSigning: deposit proposal ready '
                'flow=$sendFlowId proposal=${proposal.proposalId} '
                'needsSapling=${proposal.needsSaplingParams}',
              );
              return SwapHardwarePcztDraft(
                accountUuid: accountUuid,
                pcztBytes: const [],
                needsSaplingParams: proposal.needsSaplingParams,
                feeZatoshi: proposal.feeZatoshi,
                proposalId: proposal.proposalId,
                sendFlowId: sendFlowId,
              );
            }
            final pcztBytes = await rust_sync.createPcztFromProposal(
              dbPath: dbPath,
              lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
              network: endpoint.networkName,
              proposalId: proposal.proposalId,
              sendFlowId: sendFlowId,
            );
            proposalConsumed = true;
            log(
              'SwapHardwareSigning: deposit pczt ready flow=$sendFlowId '
              'proposal=${proposal.proposalId} '
              'needsSapling=${proposal.needsSaplingParams}',
            );
            return SwapHardwarePcztDraft(
              accountUuid: accountUuid,
              pcztBytes: pcztBytes,
              needsSaplingParams: proposal.needsSaplingParams,
              feeZatoshi: proposal.feeZatoshi,
              proposalId: proposal.proposalId,
              sendFlowId: sendFlowId,
            );
          } catch (e) {
            log(
              'SwapHardwareSigning: deposit pczt failed '
              'flow=$sendFlowId error=$e',
            );
            rethrow;
          } finally {
            if (proposalId != null && !proposalConsumed) {
              try {
                await rust_sync.discardProposal(
                  proposalId: proposalId,
                  sendFlowId: sendFlowId,
                );
              } catch (e) {
                log(
                  'SwapHardwareSigning: discard deposit proposal failed '
                  'flow=$sendFlowId proposal=$proposalId error=$e',
                );
              }
            }
          }
        },
      );
}

Future<void> _rejectTexDeposit(
  String address, {
  required String networkName,
  required String signerLabel,
}) async {
  final validation = await rust_sync.validateAddress(
    address: address,
    network: networkName,
  );
  // `isValid` already excludes a wrong-network address, which the deposit
  // proposal refuses on its own; only a payable TEX recipient is blocked here.
  if (validation.isValid && validation.addressType == 'tex') {
    throw UnsupportedError(
      '$signerLabel does not support TEX sends yet.', // l10n-ignore: diagnostic
    );
  }
}

BigInt zecDepositAmountZatoshiForIntent(SwapIntent intent) {
  if (intent.direction != SwapDirection.zecToExternal) {
    throw StateError('Only ZEC deposit swaps can create a deposit PCZT');
  }
  final zatoshi = intent.sellAmountBaseUnits;
  if (zatoshi == null || zatoshi <= BigInt.zero) {
    throw StateError('Swap intent is missing executable ZEC amount');
  }
  return zatoshi;
}

String _newSwapHardwareFlowId(String label) {
  return 'swap-hw-$label-${DateTime.now().microsecondsSinceEpoch}';
}

String _shortSwapValue(String? value) {
  if (value == null) return 'null';
  if (value.length <= 16) return value;
  return '${value.substring(0, 7)}...${value.substring(value.length - 6)}';
}
