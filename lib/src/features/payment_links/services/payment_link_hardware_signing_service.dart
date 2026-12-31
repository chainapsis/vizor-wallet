import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../main.dart' show log;
import '../../../core/storage/wallet_paths.dart';
import '../../../core/zcash/send_funding.dart';
import '../../../core/zcash/wallet_error_code.dart';
import '../../../core/config/rpc_endpoint_config.dart';
import '../../../providers/rpc_endpoint_failover_provider.dart';
import '../../../providers/sync_provider.dart';
import '../../../rust/api/keystone.dart' as rust_keystone;
import '../../../rust/api/sync.dart' as rust_sync;
import '../../../rust/api/vault_send.dart';
import '../../send/widgets/vault_sign_dialog.dart' show VaultPaymentOpener;
import '../../keystone/services/keystone_batch_signing.dart';
import '../../keystone/services/keystone_qr_config.dart';
import '../../keystone/widgets/mobile_keystone_pczt_signing_flow.dart'
    show KeystoneReplyMismatch;
import '../../quantum_safe/quantum_safe_hardware.dart';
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

/// Gift Card funding for Vizor Vault accounts.
final paymentLinkVaultFundingServiceProvider =
    Provider<PaymentLinkVaultFundingService>((ref) {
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

/// Funds Gift Cards from a Vizor Vault account. A draft here carries a
/// stored proposal and no PCZT: Vault's own owner builds the transaction.
///
/// The order of recovery markers matches the Keystone path: the prepared txid
/// is recorded when Vault's owner opens, before any QR is shown, then the
/// submission marker right before the broadcast.
abstract interface class PaymentLinkVaultFundingService {
  Future<PaymentLinkHardwarePcztDraft> createVaultFundingDraft({
    required BigInt amountZatoshi,
    required String sourceAccountUuid,
    PaymentLinkPresentation? presentation,
    PaymentLinkFundingQuote? expectedQuote,
  });

  Future<PaymentLinkHardwarePcztDraft> createVaultBatchFundingDraft(
    PaymentLinkBatchDraft batch,
  );

  /// The owner factory for `signWithVault`. It records the prepared txid and
  /// expiry before returning the owner.
  VaultPaymentOpener vaultOpener(PaymentLinkHardwarePcztDraft draft);

  /// Releases an unsigned draft: its proposal and its recovery drafts.
  Future<void> discardPcztDraft({required PaymentLinkHardwarePcztDraft draft});

  /// Broadcasts a signed Vault payment. [onSubmissionStarted] has the same
  /// meaning as for [PaymentLinkHardwareSigningService.broadcastSignedPczt].
  Future<PaymentLinkHardwareFundingResult> broadcastVaultPayment({
    required PaymentLinkHardwarePcztDraft draft,
    required VaultPayment payment,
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
    this.keystoneRequest,
  });

  final VizorPaymentLink link;

  /// Empty when Vault or [keystoneRequest] builds the transaction.
  final List<int> pcztBytes;

  /// What a Keystone answers to fund the card from the account's new keys.
  /// Rust proves and builds that transaction after the Keystone approves it,
  /// so the recovery draft has no transaction id until it was sent.
  final Uint8List? keystoneRequest;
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
    implements
        PaymentLinkHardwareSigningService,
        PaymentLinkVaultFundingService {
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
  ) => _createBatchDraft(batch, pczt: true);

  @override
  Future<PaymentLinkHardwarePcztDraft> createVaultBatchFundingDraft(
    PaymentLinkBatchDraft batch,
  ) => _createBatchDraft(batch, pczt: false);

  Future<PaymentLinkHardwarePcztDraft> _createBatchDraft(
    PaymentLinkBatchDraft batch, {
    required bool pczt,
  }) async {
    final endpoint = _ref.read(rpcEndpointFailoverProvider).current;
    if (batch.links.any((link) => link.network != endpoint.networkName)) {
      throw StateError('The Gift Card network changed.');
    }
    final reserve =
        batch.quote.claimFeeReserveZatoshi ~/ BigInt.from(batch.quote.count);
    try {
      return await _createPczt(
        accountUuid: batch.quote.sourceAccountUuid,
        links: batch.links,
        batch: batch,
        propose: (dbPath, sendFlowId) async {
          await _paymentLinkService.validateFundingReserve(
            reserve,
            fundingFeeZatoshi: batch.quote.fundingFeeZatoshi,
            network: endpoint.networkName,
          );
          return rust_sync.proposePaymentLinkBatch(
            dbPath: dbPath,
            network: endpoint.networkName,
            accountUuid: batch.quote.sourceAccountUuid,
            sendFlowId: sendFlowId,
            addresses: [for (final link in batch.links) link.address],
            amountZatoshi: paymentLinkFundingAmountZatoshi(
              batch.quote.recipientAmountZatoshi,
              claimFeeReserveZatoshi: reserve,
            ),
          );
        },
        checkProposal: (proposal) {
          if (proposal.feeZatoshi != batch.quote.fundingFeeZatoshi) {
            throw const PaymentLinkBatchQuoteChanged();
          }
        },
        // The group's drafts belong to its quote, so a retry can reuse them.
        // Leaving the signer abandons them.
        removeDrafts: null,
        pczt: pczt,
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
  }) => _createSingleDraft(
    amountZatoshi: amountZatoshi,
    sourceAccountUuid: sourceAccountUuid,
    presentation: presentation,
    expectedQuote: expectedQuote,
    pczt: true,
  );

  @override
  Future<PaymentLinkHardwarePcztDraft> createVaultFundingDraft({
    required BigInt amountZatoshi,
    required String sourceAccountUuid,
    PaymentLinkPresentation? presentation,
    PaymentLinkFundingQuote? expectedQuote,
  }) => _createSingleDraft(
    amountZatoshi: amountZatoshi,
    sourceAccountUuid: sourceAccountUuid,
    presentation: presentation,
    expectedQuote: expectedQuote,
    pczt: false,
  );

  Future<PaymentLinkHardwarePcztDraft> _createSingleDraft({
    required BigInt amountZatoshi,
    required String sourceAccountUuid,
    PaymentLinkPresentation? presentation,
    PaymentLinkFundingQuote? expectedQuote,
    required bool pczt,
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
      propose: (dbPath, sendFlowId) async {
        await _paymentLinkService.validateFundingReserve(
          fundingAmount - amountZatoshi,
          fundingFeeZatoshi: expectedQuote?.fundingFeeZatoshi ?? BigInt.zero,
          network: link.network,
        );
        return rust_sync.proposeSend(
          fundingPool: kShieldedOnlyFundingPool,
          dbPath: dbPath,
          network: _ref.read(rpcEndpointFailoverProvider).current.networkName,
          accountUuid: sourceAccountUuid,
          sendFlowId: sendFlowId,
          toAddress: link.address,
          amountZatoshi: fundingAmount,
        );
      },
      checkProposal: (proposal) {
        if (expectedQuote != null &&
            proposal.feeZatoshi != expectedQuote.fundingFeeZatoshi) {
          throw const PaymentLinkBatchQuoteChanged();
        }
      },
      removeDrafts: () =>
          _recoveryStore.removeUnsubmittedDraft(address: link.address),
      pczt: pczt,
    );
  }

  /// Proposes funding for [links] and, with [pczt], turns it into an
  /// unsigned PCZT. Without it the stored proposal is the draft's, for Vault
  /// to consume. A proposal that never became a draft is discarded, and any
  /// failure runs [removeDrafts] on the still-unsubmitted drafts.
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
    required bool pczt,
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
                final keystoneRequest =
                    pczt && _ref.read(bonsaiHardwareEnabledProvider)
                    ? await rust_sync.bonsaiKeystoneSignRequest(
                        dbPath: dbPath,
                        lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
                        proposalId: proposal.proposalId,
                        sendFlowId: sendFlowId,
                      )
                    : null;
                final pcztBytes = pczt && keystoneRequest == null
                    ? await rust_sync.createPcztFromProposal(
                        dbPath: dbPath,
                        lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
                        network: endpoint.networkName,
                        proposalId: proposal.proposalId,
                        sendFlowId: sendFlowId,
                      )
                    : const <int>[];
                consumed = true;
                return PaymentLinkHardwarePcztDraft(
                  link: links.first,
                  sourceAccountUuid: accountUuid,
                  batch: batch,
                  pcztBytes: pcztBytes,
                  keystoneRequest: keystoneRequest,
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
    if (draft.keystoneRequest case final request?) {
      return rust_keystone.encodePcztUrParts(
        pcztBytes: request,
        maxFragmentLen: BigInt.from(keystoneQrFragmentLength),
      );
    }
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
    if (draft.keystoneRequest != null) {
      final reply = await rust_keystone.decodePcztFromCbor(cbor: responseCbor);
      try {
        await rust_sync.bonsaiKeystoneCheckReply(
          proposalId: draft.proposalId,
          sendFlowId: draft.sendFlowId,
          reply: reply,
        );
      } catch (error) {
        throw KeystoneReplyMismatch(error);
      }
      return reply;
    }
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
    if (draft.keystoneRequest != null) return const [];
    final pcztWithProofs = await rust_sync.addProofsToPczt(
      pcztBytes: draft.pcztBytes,
      spendParamsPath: draft.needsSaplingParams ? spendParamsPath : null,
      outputParamsPath: draft.needsSaplingParams ? outputParamsPath : null,
    );
    await _markPrepared(
      draft,
      txid: rust_sync.getPcztTxid(pcztBytes: pcztWithProofs),
      expiryHeight: rust_sync.getPcztExpiryHeight(pcztBytes: pcztWithProofs),
    );
    return pcztWithProofs;
  }

  Future<void> _markPrepared(
    PaymentLinkHardwarePcztDraft draft, {
    required String txid,
    required int expiryHeight,
  }) async {
    if (draft.batch case final batch?) {
      await _recoveryStore.markBatchPrepared(
        batchId: batch.id,
        fundingTxid: txid,
        expiryHeight: expiryHeight,
      );
      unawaited(_paymentLinkService.registerBatchObservers(batch));
    } else {
      await _recoveryStore.markPrepared(
        address: draft.link.address,
        fundingTxid: txid,
        expiryHeight: expiryHeight,
      );
    }
  }

  @override
  VaultPaymentOpener vaultOpener(PaymentLinkHardwarePcztDraft draft) =>
      (profile, _) async {
        final dbPath = await getWalletDbPath();
        final endpoint = await _ref
            .read(rpcEndpointFailoverProvider.notifier)
            .ensureReady();
        if (endpoint.networkName != draft.link.network) {
          throw StateError('Vault funding network changed');
        }
        final payment = await prepareVaultPayment(
          dbPath: dbPath,
          lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
          network: endpoint.networkName,
          accountUuid: draft.sourceAccountUuid!,
          proposalId: draft.proposalId,
          sendFlowId: draft.sendFlowId,
          qrProfile: profile,
        );
        try {
          final prepared = await payment.preparedTransactions();
          if (prepared.length != 1) {
            throw StateError('A Gift Card funding is one transaction.');
          }
          await _markPrepared(
            draft,
            txid: prepared.single.txid,
            expiryHeight: prepared.single.expiryHeight,
          );
          return payment;
        } catch (_) {
          await payment.cancel();
          rethrow;
        }
      };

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
  }) => _submitFunding(
    draft: draft,
    onSubmissionStarted: onSubmissionStarted,
    send: (dbPath, endpoint) => draft.keystoneRequest != null
        ? _finishFromNewKeys(
            draft,
            dbPath: dbPath,
            lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
            reply: Uint8List.fromList(pcztWithSignaturesBytes),
          )
        : rust_sync.storeAndBroadcastPcztsWithKeystoneSignaturesForProposal(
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

  /// Proves, stores and broadcasts the funding that the Keystone approved with
  /// [reply]. Rust keeps it if new blocks have to be scanned first, so this
  /// syncs and tries once more. After a failure nothing was sent, and the
  /// reserved notes are free again.
  Future<rust_sync.StoreAndBroadcastPcztsResult> _finishFromNewKeys(
    PaymentLinkHardwarePcztDraft draft, {
    required String dbPath,
    required String lightwalletdUrl,
    required Uint8List reply,
  }) async {
    Future<rust_sync.ExecuteProposalResult> finish() =>
        rust_sync.bonsaiKeystoneFinish(
          dbPath: dbPath,
          lightwalletdUrl: lightwalletdUrl,
          proposalId: draft.proposalId,
          sendFlowId: draft.sendFlowId,
          signedPczt: reply,
        );
    try {
      rust_sync.ExecuteProposalResult sent;
      try {
        sent = await finish();
      } catch (error) {
        if (walletErrorCode(error) !=
            rust_sync.ApiWalletErrorCode.retryAfterRecovery) {
          rethrow;
        }
        await _ref
            .read(syncProvider.notifier)
            .catchUpToTip(accountUuid: draft.sourceAccountUuid!);
        sent = await finish();
      }
      return rust_sync.StoreAndBroadcastPcztsResult(
        txids: sent.txids,
        status: sent.status,
        broadcastedCount: sent.broadcastedCount,
        totalCount: sent.totalCount,
        message: sent.message,
        notices: sent.notices,
        broadcastFailureKind: sent.broadcastFailureKind,
        frozenPool: sent.frozenPool,
      );
    } catch (error, stackTrace) {
      try {
        await _discardProposal(draft);
      } catch (_) {
        // Already logged; the send error is the one to show.
      }
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  @override
  Future<PaymentLinkHardwareFundingResult> broadcastVaultPayment({
    required PaymentLinkHardwarePcztDraft draft,
    required VaultPayment payment,
    String? spendParamsPath,
    String? outputParamsPath,
    FutureOr<void> Function()? onSubmissionStarted,
  }) => _submitFunding(
    draft: draft,
    onSubmissionStarted: onSubmissionStarted,
    send: (_, endpoint) => payment.broadcast(
      lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
      spendParamsPath: spendParamsPath,
      outputParamsPath: outputParamsPath,
    ),
  );

  /// Writes the submission marker, hands the signed funding to [send], and
  /// settles the recovery drafts from its result.
  Future<PaymentLinkHardwareFundingResult> _submitFunding({
    required PaymentLinkHardwarePcztDraft draft,
    required Future<rust_sync.StoreAndBroadcastPcztsResult> Function(
      String dbPath,
      RpcEndpointConfig endpoint,
    )
    send,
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
      stored = await send(dbPath, endpoint);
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
