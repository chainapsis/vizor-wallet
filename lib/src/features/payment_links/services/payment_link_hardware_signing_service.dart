import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../main.dart' show log;
import '../../../core/storage/wallet_paths.dart';
import '../../../core/zcash/send_funding.dart';
import '../../../providers/rpc_endpoint_failover_provider.dart';
import '../../../providers/sync_provider.dart';
import '../../../rust/api/sync.dart' as rust_sync;
import '../../keystone/services/keystone_batch_signing.dart';
import '../models/vizor_payment_link.dart';
import 'payment_link_recovery_store.dart';
import 'payment_link_service.dart';

final paymentLinkHardwareSigningServiceProvider =
    Provider<PaymentLinkHardwareSigningService>((ref) {
      return RustPaymentLinkHardwareSigningService(
        ref,
        ref.read(paymentLinkServiceProvider),
        ref.read(paymentLinkRecoveryStoreProvider),
      );
    });

final paymentLinkFundingSurfaceRegistryProvider = Provider(
  (ref) => PaymentLinkFundingSurfaceRegistry(),
);

/// Gift Card addresses whose hardware funding flow is still open in this
/// process, from PCZT creation until the draft is discarded or broadcast.
///
/// A prepared draft carries its txid while the device is still signing, so
/// recovery must not mistake an open flow for an abandoned one.
class PaymentLinkFundingSurfaceRegistry {
  final Set<String> _open = {};

  bool isOpen(String address) => _open.contains(address);

  void open(String address) => _open.add(address);

  void close(String address) => _open.remove(address);
}

abstract interface class PaymentLinkHardwareSigningService {
  Future<PaymentLinkHardwarePcztDraft> createBatchFundingPczt(
    PaymentLinkBatchDraft batch,
  );

  Future<PaymentLinkHardwarePcztDraft> createFundingPczt({
    required BigInt amountZatoshi,
    required String sourceAccountUuid,
    PaymentLinkPresentation? presentation,
    PaymentLinkFundingQuote? expectedQuote,
  });

  Future<List<String>> encodeSigningUrParts({
    required PaymentLinkHardwarePcztDraft draft,
  });

  Future<List<int>> decodeSigningResponse({
    required PaymentLinkHardwarePcztDraft draft,
    required List<int> responseCbor,
  });

  Future<List<int>> addProofsForSigning({
    required PaymentLinkHardwarePcztDraft draft,
    String? spendParamsPath,
    String? outputParamsPath,
  });

  Future<void> discardPcztDraft({required PaymentLinkHardwarePcztDraft draft});

  /// Applies [pcztWithSignaturesBytes] and broadcasts the funding transaction.
  ///
  /// [onSubmissionStarted] fires immediately before the transaction is handed
  /// to the network, after the durable submission marker is written,
  /// mirroring the software path's `runPaymentLinkFundingSubmission` marker.
  /// Once it has fired the caller must keep the recovery draft on failure:
  /// the network may already hold the transaction, and the draft carries the
  /// `markPrepared` txid the reconciler needs to settle it.
  Future<PaymentLinkHardwareFundingResult> broadcastSignedPczt({
    required PaymentLinkHardwarePcztDraft draft,
    required List<int> pcztWithProofsBytes,
    required List<int> pcztWithSignaturesBytes,
    String? spendParamsPath,
    String? outputParamsPath,
    FutureOr<void> Function()? onSubmissionStarted,
  });
}

class PaymentLinkHardwarePcztDraft {
  const PaymentLinkHardwarePcztDraft({
    required this.link,
    required this.pcztBytes,
    required this.needsSaplingParams,
    required this.feeZatoshi,
    required this.proposalId,
    required this.sendFlowId,
    this.batch,
    this.sourceAccountUuid,
  });

  final VizorPaymentLink link;
  final List<int> pcztBytes;
  final bool needsSaplingParams;
  final BigInt feeZatoshi;
  final BigInt proposalId;
  final String sendFlowId;
  final PaymentLinkBatchDraft? batch;
  final String? sourceAccountUuid;

  String get recoveryRef => batch?.id ?? link.address;

  /// Every card this PCZT funds.
  List<VizorPaymentLink> get links => batch?.links ?? [link];
}

class PaymentLinkHardwareFundingResult {
  const PaymentLinkHardwareFundingResult({
    required this.txids,
    required this.status,
    required this.fundingMetadataSaved,
    this.message,
    this.notices = const [],
  });

  final String txids;
  final String status;

  /// Rust's English result text.
  final String? message;

  /// [message] as sentences for the display language
  /// (`broadcastResultText`).
  final List<rust_sync.BroadcastNotice> notices;
  final bool fundingMetadataSaved;
}

class RustPaymentLinkHardwareSigningService
    implements PaymentLinkHardwareSigningService {
  RustPaymentLinkHardwareSigningService(
    this._ref,
    this._paymentLinkService,
    this._recoveryStore,
  );

  final Ref _ref;
  final PaymentLinkService _paymentLinkService;
  final PaymentLinkRecoveryStore _recoveryStore;

  @override
  Future<PaymentLinkHardwarePcztDraft> createBatchFundingPczt(
    PaymentLinkBatchDraft batch,
  ) async {
    final endpoint = _ref.read(rpcEndpointFailoverProvider).current;
    if (batch.links.any((link) => link.network != endpoint.networkName)) {
      throw StateError('The Gift Card network changed.');
    }
    await _paymentLinkService.validateFundingReserve(
      batch.quote.claimFeeReserveZatoshi ~/ BigInt.from(batch.quote.count),
      network: endpoint.networkName,
    );
    try {
      return await _createPczt(
        accountUuid: batch.quote.sourceAccountUuid,
        links: batch.links,
        batch: batch,
        propose: (dbPath, sendFlowId) async {
          final proposal = await rust_sync.proposePaymentLinkBatch(
            dbPath: dbPath,
            network: endpoint.networkName,
            accountUuid: batch.quote.sourceAccountUuid,
            sendFlowId: sendFlowId,
            addresses: [for (final link in batch.links) link.address],
            amountZatoshi: paymentLinkFundingAmountZatoshi(
              batch.quote.recipientAmountZatoshi,
              claimFeeReserveZatoshi:
                  batch.quote.claimFeeReserveZatoshi ~/
                  BigInt.from(batch.quote.count),
            ),
          );
          return proposal;
        },
        checkProposal: (proposal) {
          if (proposal.feeZatoshi != batch.quote.fundingFeeZatoshi) {
            throw const PaymentLinkBatchQuoteChanged();
          }
        },
        // The group's drafts belong to its quote, so a retry can reuse them.
        // Leaving the signer abandons them.
        removeDrafts: null,
      );
    } catch (error) {
      // A signer limit found at signing reads like the software path's.
      if (PaymentLinkBatchRejected.from(error) case final rejected?) {
        throw rejected;
      }
      rethrow;
    }
  }

  @override
  Future<PaymentLinkHardwarePcztDraft> createFundingPczt({
    required BigInt amountZatoshi,
    required String sourceAccountUuid,
    PaymentLinkPresentation? presentation,
    PaymentLinkFundingQuote? expectedQuote,
  }) async {
    final link = await _paymentLinkService.createFundingDraft(
      amountZatoshi: amountZatoshi,
      sourceAccountUuid: sourceAccountUuid,
      presentation: presentation,
      expectedQuote: expectedQuote,
    );
    final fundingAmount = await _paymentLinkService.fundingAmountForDraft(link);
    return _createPczt(
      accountUuid: sourceAccountUuid,
      links: [link],
      propose: (dbPath, sendFlowId) => rust_sync.proposeSend(
        fundingPool: kShieldedOnlyFundingPool,
        dbPath: dbPath,
        network: _ref.read(rpcEndpointFailoverProvider).current.networkName,
        accountUuid: sourceAccountUuid,
        sendFlowId: sendFlowId,
        toAddress: link.address,
        amountZatoshi: fundingAmount,
      ),
      checkProposal: (proposal) {
        if (expectedQuote != null &&
            proposal.feeZatoshi != expectedQuote.fundingFeeZatoshi) {
          throw const PaymentLinkBatchQuoteChanged();
        }
      },
      removeDrafts: () =>
          _recoveryStore.removeUnsubmittedDraft(address: link.address),
    );
  }

  /// Proposes funding for [links] and turns it into an unsigned PCZT. A
  /// proposal that never became a PCZT is discarded, and any failure runs
  /// [removeDrafts] on the still-unsubmitted drafts.
  Future<PaymentLinkHardwarePcztDraft> _createPczt({
    required String accountUuid,
    required List<VizorPaymentLink> links,
    required Future<rust_sync.ProposalResult> Function(
      String dbPath,
      String sendFlowId,
    )
    propose,
    required Future<void> Function()? removeDrafts,
    void Function(rust_sync.ProposalResult proposal)? checkProposal,
    PaymentLinkBatchDraft? batch,
  }) async {
    final sendFlowId =
        'payment-link-hw-${DateTime.now().microsecondsSinceEpoch}';
    for (final link in links) {
      _surfaces.open(link.address);
    }
    try {
      return await _ref
          .read(syncProvider.notifier)
          .runWithAuthoritativeSpendable(
            accountUuid: accountUuid,
            operation: () async {
              final dbPath = await getWalletDbPath();
              final endpoint = await _ref
                  .read(rpcEndpointFailoverProvider.notifier)
                  .ensureReady();
              BigInt? proposalId;
              var consumed = false;
              try {
                final proposal = await propose(dbPath, sendFlowId);
                proposalId = proposal.proposalId;
                checkProposal?.call(proposal);
                final pcztBytes = await rust_sync.createPcztFromProposal(
                  dbPath: dbPath,
                  lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
                  network: endpoint.networkName,
                  proposalId: proposal.proposalId,
                  sendFlowId: sendFlowId,
                );
                consumed = true;
                return PaymentLinkHardwarePcztDraft(
                  link: links.first,
                  sourceAccountUuid: accountUuid,
                  batch: batch,
                  pcztBytes: pcztBytes,
                  needsSaplingParams: proposal.needsSaplingParams,
                  feeZatoshi: proposal.feeZatoshi,
                  proposalId: proposal.proposalId,
                  sendFlowId: sendFlowId,
                );
              } finally {
                if (proposalId != null && !consumed) {
                  try {
                    await rust_sync.discardProposal(
                      proposalId: proposalId,
                      sendFlowId: sendFlowId,
                    );
                  } catch (error) {
                    log(
                      'PaymentLinkHardwareSigning: proposal cleanup failed '
                      'flow=$sendFlowId proposal=$proposalId error=$error',
                    );
                  }
                }
              }
            },
          );
    } catch (error, stackTrace) {
      try {
        await removeDrafts?.call();
      } catch (cleanupError) {
        log(
          'PaymentLinkHardwareSigning: failed PCZT draft cleanup '
          'flow=$sendFlowId error=$cleanupError',
        );
      }
      for (final link in links) {
        _surfaces.close(link.address);
      }
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  PaymentLinkFundingSurfaceRegistry get _surfaces =>
      _ref.read(paymentLinkFundingSurfaceRegistryProvider);

  @override
  Future<List<String>> encodeSigningUrParts({
    required PaymentLinkHardwarePcztDraft draft,
  }) async {
    final request = await buildKeystoneBatchSigningRequest(
      requestId: _paymentLinkKeystoneRequestId(draft),
      pczts: [
        KeystoneBatchPcztSource(
          id: _paymentLinkKeystoneMessageId,
          pcztBytes: draft.pcztBytes,
        ),
      ],
    );
    return request.urParts;
  }

  @override
  Future<List<int>> decodeSigningResponse({
    required PaymentLinkHardwarePcztDraft draft,
    required List<int> responseCbor,
  }) async {
    final prepared = await rust_sync.preparePcztForKeystoneBatch(
      pcztBytes: draft.pcztBytes,
    );
    final request = KeystoneBatchSigningRequest(
      requestId: _paymentLinkKeystoneRequestId(draft),
      messageIds: const [_paymentLinkKeystoneMessageId],
      expectedSignatureCounts: [prepared.expectedSignatureCount],
      urParts: const [],
    );
    final signatureBlobs = await request.decodeResponse(responseCbor);
    if (signatureBlobs.length != 1) {
      throw StateError(
        'Keystone returned an invalid Gift Card signature count.',
      );
    }
    return signatureBlobs.single;
  }

  @override
  Future<List<int>> addProofsForSigning({
    required PaymentLinkHardwarePcztDraft draft,
    String? spendParamsPath,
    String? outputParamsPath,
  }) async {
    final pcztWithProofs = await rust_sync.addProofsToPczt(
      pcztBytes: draft.pcztBytes,
      spendParamsPath: draft.needsSaplingParams ? spendParamsPath : null,
      outputParamsPath: draft.needsSaplingParams ? outputParamsPath : null,
    );
    final preparedTxid = rust_sync.getPcztTxid(pcztBytes: pcztWithProofs);
    final preparedExpiryHeight = rust_sync.getPcztExpiryHeight(
      pcztBytes: pcztWithProofs,
    );
    if (draft.batch case final batch?) {
      await _recoveryStore.markBatchPrepared(
        batchId: batch.id,
        fundingTxid: preparedTxid,
        expiryHeight: preparedExpiryHeight,
      );
      unawaited(_paymentLinkService.registerBatchObservers(batch));
    } else {
      await _recoveryStore.markPrepared(
        address: draft.link.address,
        fundingTxid: preparedTxid,
        expiryHeight: preparedExpiryHeight,
      );
    }
    return pcztWithProofs;
  }

  @override
  Future<void> discardPcztDraft({
    required PaymentLinkHardwarePcztDraft draft,
  }) async {
    await _discardProposal(draft);
    try {
      if (draft.batch case final batch?) {
        await _recoveryStore.removeUnbroadcastBatch(batch.id);
      } else {
        await _recoveryStore.removeUnbroadcastDraft(
          address: draft.link.address,
        );
      }
    } catch (error) {
      log(
        'PaymentLinkHardwareSigning: canceled funding cleanup failed '
        'address=${draft.link.address} error=$error',
      );
    } finally {
      // Recovery removes the draft later if this cleanup failed.
      for (final link in draft.links) {
        _surfaces.close(link.address);
      }
    }
  }

  Future<void> _discardProposal(PaymentLinkHardwarePcztDraft draft) async {
    Object? lastError;
    for (var attempt = 1; attempt <= 3; attempt++) {
      try {
        await rust_sync.discardProposal(
          proposalId: draft.proposalId,
          sendFlowId: draft.sendFlowId,
        );
        return;
      } catch (error) {
        lastError = error;
        if (attempt < 3) {
          await Future<void>.delayed(Duration(milliseconds: attempt * 100));
        }
      }
    }
    log(
      'PaymentLinkHardwareSigning: proposal cleanup remains pending '
      'flow=${draft.sendFlowId} proposal=${draft.proposalId} error=$lastError',
    );
    throw StateError(
      'Could not finish cancelling. Please try again.',
    ); // l10n-ignore: StateError text; overlays show their own localized copy
  }

  @override
  Future<PaymentLinkHardwareFundingResult> broadcastSignedPczt({
    required PaymentLinkHardwarePcztDraft draft,
    required List<int> pcztWithProofsBytes,
    required List<int> pcztWithSignaturesBytes,
    String? spendParamsPath,
    String? outputParamsPath,
    FutureOr<void> Function()? onSubmissionStarted,
  }) async {
    final dbPath = await getWalletDbPath();
    final endpoint = await _ref
        .read(rpcEndpointFailoverProvider.notifier)
        .ensureReady();
    final rust_sync.StoreAndBroadcastPcztsResult stored;
    try {
      // The durable marker lands before the broadcast: a draft without it
      // provably never reached the network. A missing draft aborts here.
      final chainHeight = _ref.read(syncProvider).value?.chainTipHeight ?? 0;
      if (draft.batch case final batch?) {
        await _recoveryStore.markBatchSubmissionStarted(
          batchId: batch.id,
          chainHeight: chainHeight,
        );
      } else {
        await _recoveryStore.markSubmissionStarted(
          address: draft.link.address,
          chainHeight: chainHeight,
        );
      }
      // Rust broadcasts before it stores, so from here on a throw can no
      // longer prove the network did not accept the transaction.
      await onSubmissionStarted?.call();
      stored = await rust_sync
          .storeAndBroadcastPcztsWithKeystoneSignaturesForProposal(
            dbPath: dbPath,
            lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
            network: endpoint.networkName,
            proposalId: draft.proposalId,
            sendFlowId: draft.sendFlowId,
            pcztWithProofs: [Uint8List.fromList(pcztWithProofsBytes)],
            signatureBlobs: [Uint8List.fromList(pcztWithSignaturesBytes)],
            spendParamsPath: spendParamsPath,
            outputParamsPath: outputParamsPath,
          );
    } finally {
      for (final link in draft.links) {
        _surfaces.close(link.address);
      }
    }
    if (stored.status == 'expired') {
      // Rust refused it before submission, so nothing reached the network.
      try {
        if (draft.batch case final batch?) {
          await _recoveryStore.removeTerminalBatch(batch.id);
        } else {
          await _recoveryStore.removeUnbroadcastDraft(
            address: draft.link.address,
          );
        }
      } catch (error) {
        log(
          'PaymentLinkHardwareSigning: expired funding cleanup failed: $error',
        );
      }
    }
    if (isPaymentLinkFundingBroadcastAccepted(stored.status) &&
        draft.sourceAccountUuid != null) {
      _paymentLinkService.observeActivityBroadcast(
        accountUuid: draft.sourceAccountUuid!,
        txids: stored.txids,
      );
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

    final fundingAccepted = isPaymentLinkFundingSubmitted(
      status: result.status,
      txids: result.txid,
    );
    var fundingMetadataSaved = false;
    if (fundingAccepted &&
        !isPaymentLinkFundingBroadcastAccepted(result.status)) {
      // Rust stores the transaction after this broadcast, so it may be on
      // neither the network nor the wallet. The cards stay drafts for the
      // reconciler, which their prepared txid lets settle; nothing to retry.
      try {
        if (draft.batch case final batch?) {
          await _recoveryStore.markBatchSubmitted(
            batchId: batch.id,
            fundingTxids: result.txid,
          );
        } else {
          await _recoveryStore.markSubmitted(
            address: draft.link.address,
            fundingTxids: result.txid,
          );
        }
      } catch (error) {
        log('PaymentLinkHardwareSigning: submission write failed: $error');
      }
      fundingMetadataSaved = true;
    } else if (fundingAccepted) {
      final recovery = PaymentLinkFundingRecovery(_recoveryStore);
      final funding = draft.batch == null
          ? await recovery.complete(
              transaction: result,
              address: draft.link.address,
              fundingTxids: (broadcast) => broadcast.txid,
            )
          : await recovery.completeBatch(
              transaction: result,
              batchId: draft.batch!.id,
              fundingTxids: result.txid,
            );
      fundingMetadataSaved = funding.fundingMetadataSaved;
    }
    try {
      await _ref.read(syncProvider.notifier).refreshAfterSend();
    } catch (error) {
      log('PaymentLinkHardwareSigning: refreshAfterSend failed: $error');
    }
    return PaymentLinkHardwareFundingResult(
      txids: result.txid,
      status: result.status,
      message: result.message,
      notices: result.notices,
      fundingMetadataSaved: fundingMetadataSaved,
    );
  }
}

const _paymentLinkKeystoneMessageId = 'gift-card-funding';

String _paymentLinkKeystoneRequestId(PaymentLinkHardwarePcztDraft draft) =>
    'vizor-${draft.sendFlowId}';
