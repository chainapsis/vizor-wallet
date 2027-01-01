import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../main.dart' show log;
import '../../../core/storage/wallet_paths.dart';
import '../../../core/config/swap_feature_config.dart';
import '../../../core/config/rpc_endpoint_config.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/zcash/network_upgrade_hold.dart';
import '../../../core/zcash/send_funding.dart';
import '../../../core/zcash/wallet_error_code.dart';
import '../../ledger/ledger_capability.dart';
import '../../../providers/zec_price_change_provider.dart';
import '../../../providers/post_quantum_activation_provider.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/app_security_provider.dart';
import '../../../providers/rpc_endpoint_failover_provider.dart';
import '../../../providers/gift_card_birthday_verifier.dart';
import '../../../providers/sync_provider.dart';
import '../../../providers/pending_activity_evidence_provider.dart';
import '../../../rust/api/sync.dart' as rust_sync;
import '../../../rust/api/wallet.dart' as rust_wallet;
import '../../send/services/sapling_params.dart';
import '../models/vizor_payment_link.dart';
import '../providers/gift_card_tracking_provider.dart';
import '../providers/gift_card_check_progress_provider.dart';
import '../providers/payment_link_claim_coordinator_provider.dart';
import 'payment_link_received_store.dart';
import 'gift_claim_import_store.dart';
import 'payment_link_batch_limits.dart';
import 'payment_link_recovery_reconciler.dart';
import 'payment_link_recovery_store.dart';
import 'payment_link_sharing.dart';
import 'payment_link_transaction_matching.dart';
import 'payment_link_transaction_lookup.dart';

part 'payment_link_claim_receipt.dart';
part 'payment_link_claim_math.dart';
part 'payment_link_claim_wallet.dart';

final paymentLinkServiceProvider = Provider<PaymentLinkService>((ref) {
  return PaymentLinkService(
    ref,
    ref.read(paymentLinkRecoveryStoreProvider),
    ref.read(paymentLinkReceivedStoreProvider),
    ref.read(paymentLinkRecoveryReconcilerProvider),
  );
});

/// In-memory creation context. The synchronous guard stays attached until the
/// first durable secret write; it is never persisted with an issued card.
class GiftCardFundingBirthday {
  const GiftCardFundingBirthday({
    required this.height,
    required this.requireCurrent,
  });

  final int height;
  final void Function() requireCurrent;
}

typedef _PreparedFundingLink = ({
  VizorPaymentLink link,
  GiftCardFundingBirthday birthday,
});

/// Shared by public Review prefetch and every real funding path. Public presets
/// use a fresh agreement proof; Custom trusts only its configured server.
final giftCardFundingBirthdayGetterProvider =
    Provider<Future<GiftCardFundingBirthday> Function()>((ref) {
      return () async {
        final endpoints = ref.read(rpcEndpointFailoverProvider.notifier);
        final network = ref
            .read(rpcEndpointFailoverProvider)
            .current
            .networkName;
        final birthdayEpoch = endpoints.giftCardBirthdayEpoch;
        late final GiftCardBirthdayResult result;
        if (network == 'regtest' && kPaymentLinkRegtestEnabled) {
          result = GiftCardBirthdayResult(
            height: await endpoints.getLatestBlockHeight(),
          );
        } else {
          if (network != 'main') {
            throw StateError('Gift Cards require mainnet.');
          }
          if (isCustomRpcEndpointConfig(
            ref.read(rpcEndpointFailoverProvider).primary,
          )) {
            result = await endpoints.getGiftCardBirthday();
          } else {
            final activation = await rust_wallet.getChainUpgradeStatusAtHeight(
              network: network,
              tipHeight: BigInt.zero,
            );
            if (!ref.mounted ||
                ref.read(rpcEndpointFailoverProvider).current.networkName !=
                    network) {
              throw StateError('Gift Card network changed.');
            }
            endpoints.requireGiftCardBirthdayCurrent(
              birthdayEpoch,
              network: network,
            );
            result = await endpoints.getGiftCardBirthday(
              activationHeight: activation.nu63ActivationHeight ?? BigInt.zero,
              scannedHeight: BigInt.from(
                ref.read(syncProvider).value?.scannedHeight ?? 0,
              ),
            );
          }
        }
        final context = GiftCardFundingBirthday(
          height: result.height.toInt(),
          requireCurrent: () {
            if (!ref.mounted) throw StateError('Gift Card network changed.');
            endpoints.requireGiftCardBirthdayCurrent(
              birthdayEpoch,
              network: network,
            );
            if (result.verifiedTip case final tip?) {
              final scanned = BigInt.from(
                ref.read(syncProvider).value?.scannedHeight ?? 0,
              );
              if (tip < scanned - BigInt.from(giftCardBirthdayLookback)) {
                throw StateError(
                  'Gift Card birthday is behind the scanned wallet.',
                );
              }
            }
          },
        );
        // Sync may have advanced while peers were being checked. Fail before native
        // secret generation, and keep this same guard for the storage queue.
        context.requireCurrent();
        return context;
      };
    });

typedef WalletFeePolicyGetter =
    Future<rust_sync.WalletFeePolicy> Function({
      required String dbPath,
      required String network,
    });
final walletFeePolicyGetterProvider = Provider<WalletFeePolicyGetter>(
  (ref) => rust_sync.getWalletFeePolicy,
);

const kPaymentLinkShareConfirmationTarget = 1;
const _paymentLinkClaimMetadataWriteAttempts = 2;

class PaymentLinkFundingQuote {
  const PaymentLinkFundingQuote({
    required this.sourceAccountUuid,
    required this.recipientAmountZatoshi,
    required this.fundingFeeZatoshi,
    required this.claimFeeReserveZatoshi,
  });

  final String sourceAccountUuid;
  final BigInt recipientAmountZatoshi;
  final BigInt fundingFeeZatoshi;
  final BigInt claimFeeReserveZatoshi;

  BigInt get cardFeeZatoshi => fundingFeeZatoshi + claimFeeReserveZatoshi;

  BigInt get totalDeductedZatoshi => recipientAmountZatoshi + cardFeeZatoshi;
}

@visibleForTesting
PaymentLinkFundingQuote paymentLinkMaxFundingQuote({
  required String sourceAccountUuid,
  required BigInt maxSpendAmountZatoshi,
  required BigInt fundingFeeZatoshi,
  BigInt? claimFeeReserveZatoshi,
}) {
  final claimFeeReserve =
      claimFeeReserveZatoshi ?? BigInt.from(kPaymentLinkClaimFeeReserveZatoshi);
  if (maxSpendAmountZatoshi <= claimFeeReserve) {
    throw StateError(
      'Insufficient balance to fund a Gift Card and its claim fee.',
    );
  }
  return PaymentLinkFundingQuote(
    sourceAccountUuid: sourceAccountUuid,
    recipientAmountZatoshi: maxSpendAmountZatoshi - claimFeeReserve,
    fundingFeeZatoshi: fundingFeeZatoshi,
    claimFeeReserveZatoshi: claimFeeReserve,
  );
}

class PaymentLinkFundingProgress {
  const PaymentLinkFundingProgress({
    required this.confirmationCount,
    this.confirmationTarget = kPaymentLinkShareConfirmationTarget,
    this.broadcastAccepted = false,
  });

  final int confirmationCount;
  final int confirmationTarget;
  final bool broadcastAccepted;

  bool get isReady =>
      broadcastAccepted || confirmationCount >= confirmationTarget;

  PaymentLinkFundingProgress copyWith({bool? broadcastAccepted}) {
    return PaymentLinkFundingProgress(
      confirmationCount: confirmationCount,
      confirmationTarget: confirmationTarget,
      broadcastAccepted: broadcastAccepted ?? this.broadcastAccepted,
    );
  }
}

/// UI-facing boundary for the persisted Payment Link lifecycle.
///
/// Keeping the screen on this small surface makes transaction behavior
/// replaceable in widget tests without weakening the production service.
abstract interface class PaymentLinkOperations {
  Future<PaymentLinkFundingQuote> quoteMaxFunding({
    required String sourceAccountUuid,
  });

  Future<PaymentLinkFundingQuote> quoteFunding({
    required BigInt amountZatoshi,
    required String sourceAccountUuid,
  });

  Future<PaymentLinkFundingResult> createFundedLink({
    required BigInt amountZatoshi,
    required String sourceAccountUuid,
    PaymentLinkPresentation? presentation,
    PaymentLinkFundingQuote? expectedQuote,
  });

  Future<void> retryFundingMetadata({
    required String address,
    required String fundingTxids,
  });

  /// Reads persisted cards without cleanup, chain queries, or recovery.
  Future<List<PaymentLinkRecoveryRecord>> loadCreatedLinks();

  Future<List<PaymentLinkRecoveryRecord>> loadCreatedLinkRecoveries();

  /// Deferred management recovery, owned by the lock/reset preparation lifecycle.
  Future<List<PaymentLinkRecoveryRecord>> recoverCreatedLinks();

  Future<PaymentLinkRecoveryRecord> markCreatedLinkShared(
    VizorPaymentLink link,
  );

  Future<Map<String, PaymentLinkFundingProgress>> inspectCreatedLinkFundings(
    List<PaymentLinkRecoveryRecord> records,
  );

  Future<List<PaymentLinkReceivedRecord>> loadReceivedLinkRecoveries();

  Future<List<PaymentLinkReceivedRecord>> inspectReceivedLinkClaims(
    List<PaymentLinkReceivedRecord> records, {
    bool allowResubmit = true,
  });

  Future<PaymentLinkClaimSession> prepareClaim(
    VizorPaymentLink link, {
    bool allowLongSync = false,
  });

  /// Checks a card without creating or choosing a receiving account.
  Future<PaymentLinkClaimInspection> inspectClaim(
    VizorPaymentLink link, {
    bool allowLongSync = false,
  });

  /// Re-estimates a checked card for the explicitly selected receiving account.
  ///
  /// Uses the existing inspection database without another sync. Inspection
  /// readiness is a snapshot, not a guarantee that a later claim will succeed.
  /// See docs/onboarding.md for the handoff and the existing Received-card
  /// failure/recovery surface.
  Future<PaymentLinkClaimSession> bindClaimDestination(
    PaymentLinkClaimInspection inspection, {
    required String destinationAccountUuid,
  });

  Future<void> discardClaimInspection(PaymentLinkClaimInspection inspection);

  Future<PaymentLinkClaimResult> claimPreparedLink(
    PaymentLinkClaimSession session,
  );

  Future<void> discardClaimSession(PaymentLinkClaimSession session);

  /// Keeps a checked Card the user left before claiming: it is persisted as
  /// still-to-claim, and its scanned claim wallet is kept so the Received list
  /// can reopen it without the bearer link.
  Future<void> retainPendingClaim(PaymentLinkClaimSession session);

  /// Keeps a Card the user checked but left before any claim session existed,
  /// so a queued bearer link is not the only copy of it.
  Future<void> keepReceivedLink(VizorPaymentLink link);

  Future<void> setReceivedCardArchived(String address, bool archived);

  /// Forgets a Card another wallet claimed first, with its claim wallet.
  Future<void> removeReceivedCard(String address);
}

final paymentLinkOperationsProvider = Provider<PaymentLinkOperations>((ref) {
  return ref.watch(paymentLinkServiceProvider);
});

class PaymentLinkBatchQuote {
  const PaymentLinkBatchQuote({
    required this.sourceAccountUuid,
    required this.count,
    required this.recipientAmountZatoshi,
    required this.fundingFeeZatoshi,
    this.perCardClaimFeeReserveZatoshi,
  });

  final String sourceAccountUuid;
  final int count;
  final BigInt recipientAmountZatoshi;
  final BigInt fundingFeeZatoshi;
  final BigInt? perCardClaimFeeReserveZatoshi;

  BigInt get claimFeeReserveZatoshi =>
      BigInt.from(count) *
      (perCardClaimFeeReserveZatoshi ??
          BigInt.from(kPaymentLinkClaimFeeReserveZatoshi));
  BigInt get totalDeductedZatoshi =>
      BigInt.from(count) * recipientAmountZatoshi +
      claimFeeReserveZatoshi +
      fundingFeeZatoshi;
}

class PaymentLinkBatchDraft {
  const PaymentLinkBatchDraft({
    required this.id,
    required this.links,
    required this.quote,
  });

  final String id;
  final List<VizorPaymentLink> links;
  final PaymentLinkBatchQuote quote;
}

class PaymentLinkBatchFundingResult {
  const PaymentLinkBatchFundingResult({
    required this.draft,
    required this.txids,
    required this.broadcastAccepted,
    required this.fundingMetadataSaved,
  });

  final PaymentLinkBatchDraft draft;
  final String txids;
  final bool broadcastAccepted;
  final bool fundingMetadataSaved;
}

class PaymentLinkBatchQuoteChanged implements Exception {
  const PaymentLinkBatchQuoteChanged();
}

class PaymentLinkBatchPreSubmissionFailure implements Exception {
  const PaymentLinkBatchPreSubmissionFailure([this.hold]);

  /// Set when a later attempt can pass because of the network upgrade hold;
  /// null for the generic retry copy.
  final NetworkUpgradeHold? hold;
}

/// A batch the wallet cannot fund as asked (a signer limit or the
/// one-transaction rule). Retrying the same batch will not help.
class PaymentLinkBatchRejected implements Exception {
  const PaymentLinkBatchRejected(this.code, this.message);

  final rust_sync.ApiWalletErrorCode code;

  /// Rust's English wording, for logs.
  final String message;

  static const _codes = {
    rust_sync.ApiWalletErrorCode.paymentLinkBatchNotOneTransaction,
    rust_sync.ApiWalletErrorCode.paymentLinkBatchKeystoneSapling,
    rust_sync.ApiWalletErrorCode.paymentLinkBatchKeystoneSignatureLimit,
    rust_sync.ApiWalletErrorCode.paymentLinkBatchLedgerRecipientLimit,
    rust_sync.ApiWalletErrorCode.paymentLinkBatchLedgerSapling,
    rust_sync.ApiWalletErrorCode.paymentLinkBatchLedgerTooLarge,
    rust_sync.ApiWalletErrorCode.paymentLinkBatchVaultSapling,
    rust_sync.ApiWalletErrorCode.paymentLinkBatchVaultTooLarge,
  };

  static PaymentLinkBatchRejected? from(Object error) {
    final code = walletErrorCode(error);
    if (code == null || !_codes.contains(code)) return null;
    return PaymentLinkBatchRejected(code, error.toString());
  }

  /// What to tell the user.
  String text(AppLocalizations l10n) => switch (code) {
    rust_sync.ApiWalletErrorCode.paymentLinkBatchKeystoneSapling =>
      l10n.paymentLinkBatchRejectedKeystoneSapling,
    rust_sync.ApiWalletErrorCode.paymentLinkBatchKeystoneSignatureLimit =>
      l10n.paymentLinkBatchRejectedKeystoneSignatureLimit,
    rust_sync.ApiWalletErrorCode.paymentLinkBatchLedgerRecipientLimit =>
      l10n.paymentLinkBatchRejectedLedgerRecipientLimit(
        kLedgerMaxExternalShieldedOutputs.toString(),
      ),
    rust_sync.ApiWalletErrorCode.paymentLinkBatchLedgerSapling =>
      l10n.paymentLinkBatchRejectedLedgerSapling,
    rust_sync.ApiWalletErrorCode.paymentLinkBatchLedgerTooLarge =>
      l10n.paymentLinkBatchRejectedLedgerTooLarge,
    rust_sync.ApiWalletErrorCode.paymentLinkBatchVaultSapling =>
      l10n.paymentLinkBatchRejectedVaultSapling,
    rust_sync.ApiWalletErrorCode.paymentLinkBatchVaultTooLarge =>
      l10n.paymentLinkBatchRejectedVaultTooLarge,
    _ => l10n.paymentLinkBatchRejectedNotOneTransaction,
  };

  @override
  String toString() => message;
}

/// Whether [error] ends a group's funding before any signing: the fee moved
/// off the quote or the signer cannot fund it. Retrying the same group fails
/// the same way.
bool isPaymentLinkBatchRefusal(Object error) =>
    error is PaymentLinkBatchQuoteChanged || error is PaymentLinkBatchRejected;

abstract interface class PaymentLinkBatchOperations {
  /// [artworkIds], when given, holds one design per card in order for a mixed
  /// group; otherwise every card takes [presentation]'s design.
  Future<PaymentLinkBatchDraft> prepareBatch({
    required int count,
    required BigInt amountZatoshi,
    required String sourceAccountUuid,
    required PaymentLinkPresentation presentation,
    List<String>? artworkIds,
  });
  Future<void> abandonUnsubmittedBatch(String batchId);
  Future<PaymentLinkBatchFundingResult> fundBatch(PaymentLinkBatchDraft draft);
  Future<void> retryBatchFundingMetadata({
    required String batchId,
    required String fundingTxids,
  });
}

final paymentLinkBatchOperationsProvider = Provider<PaymentLinkBatchOperations>(
  (ref) => ref.watch(paymentLinkServiceProvider),
);

/// A scanned card with a provisional fee estimate and no receiving account.
/// Binding re-estimates for the actual destination before it can be submitted.
class PaymentLinkClaimInspection {
  const PaymentLinkClaimInspection({
    required this.link,
    required this.directory,
    required this.dbPath,
    required this.accountUuid,
    required this.totalZatoshi,
    required this.claimableZatoshi,
    required this.feeZatoshi,
    required this.fundingConfirmationCount,
    required this.waitingForFundingConfirmations,
    required this.availability,
  });

  final VizorPaymentLink link;
  final Directory directory;
  final String dbPath;
  final String accountUuid;
  final BigInt totalZatoshi;
  final BigInt claimableZatoshi;
  final BigInt feeZatoshi;
  final int fundingConfirmationCount;
  final bool waitingForFundingConfirmations;
  final PaymentLinkAvailability availability;
}

class PaymentLinkClaimSession {
  const PaymentLinkClaimSession({
    required this.link,
    required this.destinationAddress,
    required this.destinationAccountUuid,
    required this.directory,
    required this.dbPath,
    required this.accountUuid,
    required this.totalZatoshi,
    required this.claimableZatoshi,
    required this.feeZatoshi,
    this.fundingConfirmationCount = 0,
    this.waitingForFundingConfirmations = false,
    this.availability = PaymentLinkAvailability.unchecked,
    this.isSetupClaim = false,
  });

  final VizorPaymentLink link;
  final String destinationAddress;
  final String destinationAccountUuid;
  final Directory directory;
  final String dbPath;
  final String accountUuid;
  final BigInt totalZatoshi;
  final BigInt claimableZatoshi;
  final BigInt feeZatoshi;
  final int fundingConfirmationCount;
  final bool waitingForFundingConfirmations;
  final PaymentLinkAvailability availability;

  /// Setup claims stay with their saved account across active-account changes.
  final bool isSetupClaim;

  bool get canClaim =>
      claimableZatoshi > BigInt.zero && !waitingForFundingConfirmations;

  /// Whether the fee leaves another amount than the card's, which the user has
  /// to see first.
  bool get paysOtherAmount =>
      canClaim && claimableZatoshi != link.amountZatoshi;
}

@visibleForTesting
Future<VizorPaymentLink> paymentLinkWithRetainedAddress(
  VizorPaymentLink link,
  Iterable<PaymentLinkReceivedRecord> records,
) async {
  if (link.knownAddress != null) return link;
  final walletIdentity = paymentLinkClaimWalletDirectoryName(link);
  Set<String>? acceptedAddresses;
  for (final record in records) {
    if (record.network != link.network) continue;
    final retainedLink = record.claimLink;
    if (retainedLink != null) {
      // Preserve pending submissions even if share metadata was corrected.
      if (paymentLinkClaimWalletDirectoryName(retainedLink) != walletIdentity) {
        continue;
      }
    } else {
      // Completed receipts retain only the address and transaction IDs. Match
      // current, legacy, and legacy-index projections without retaining secrets.
      if (acceptedAddresses == null) {
        try {
          acceptedAddresses = (await rust_wallet.getGiftAddressVariants(
            mnemonic: link.mnemonic,
            network: link.network,
          )).toSet();
        } catch (_) {
          acceptedAddresses = const <String>{};
        }
      }
      if (!acceptedAddresses.contains(record.address.trim())) continue;
    }
    return link.withResolvedMetadata(address: record.address);
  }
  return link;
}

enum PaymentLinkClaimBroadcastStatus {
  broadcasted,
  pendingBroadcast,
  partialBroadcast,
}

/// Resolves broadcast/display transaction ids to the ids exposed by the
/// wallet's local history. Broadcast responses use protocol byte order while
/// the transaction-detail query uses the SQLite/storage representation.
@visibleForTesting
List<String> paymentLinkClaimDetailTxids({
  required String claimTxids,
  required Iterable<String> historyTxids,
}) {
  final history = historyTxids
      .map((txid) => txid.trim())
      .where((txid) => txid.isNotEmpty)
      .toList();
  return <String>{
    for (final claimTxid
        in claimTxids
            .split(',')
            .map((txid) => txid.trim())
            .where((txid) => txid.isNotEmpty))
      for (final historyTxid in history)
        if (paymentLinkTxidsMatch(claimTxid, historyTxid)) historyTxid,
  }.toList();
}

/// Exact recipient history can enrich old metadata after the claim cache is gone.
/// Missing, expired, or unresolved legs must not be inferred from another leg.
String? paymentLinkClaimDestinationPoolFromHistory({
  required String claimTxids,
  required Iterable<rust_sync.TransactionInfo> transactions,
}) {
  final txids = claimTxids
      .split(',')
      .map((id) => id.trim())
      .where((id) => id.isNotEmpty)
      .toSet();
  if (txids.isEmpty) return null;
  final history = transactions.toList();
  final pools = <String>{};
  for (final txid in txids) {
    final matches = history.where(
      (tx) =>
          (tx.txKind == 'received' || tx.txKind == 'receiving') &&
          !tx.expiredUnmined &&
          paymentLinkTxidsMatch(txid, tx.txidHex),
    );
    if (matches.isEmpty) return null;
    for (final tx in matches) {
      final pool = tx.activityPool ?? tx.displayPool;
      if (!{
        'ironwood',
        'orchard',
        'sapling',
        'transparent',
        'mixed',
      }.contains(pool)) {
        return null;
      }
      pools.add(pool);
    }
  }
  return pools.length == 1 ? pools.single : 'mixed';
}

bool paymentLinkClaimPoolNeedsEnrichment(String? pool) =>
    pool == null || pool == 'shielded' || pool == 'unknown';

/// Chooses a destination output pool only after observing every claim leg.
/// This keeps a partial/multi-leg claim from displaying a pool inferred from
/// an unrelated input or an arbitrary output.
@visibleForTesting
String? paymentLinkClaimDestinationPoolFromDetails({
  required String claimTxids,
  required Iterable<rust_sync.TransactionDetail> details,
  required String destinationAddress,
  required BigInt expectedAmountZatoshi,
  bool Function(String first, String second)? sameOrchardReceiver,
}) {
  final expectedTxids = claimTxids
      .split(',')
      .map((txid) => txid.trim())
      .where((txid) => txid.isNotEmpty)
      .toSet();
  if (expectedTxids.isEmpty) return null;
  final availableDetails = details.toList();
  final observedPools = <String>{};
  for (final txid in expectedTxids) {
    final matchingDetails = availableDetails.where(
      (detail) => paymentLinkTxidsMatch(txid, detail.txidHex),
    );
    // History and detail loading can each be incomplete after broadcast.
    // Persisting a pool from a subset would prevent later enrichment retries.
    if (matchingDetails.isEmpty) return null;
    final detail = matchingDetails.first;
    final matchingOutputs = detail.outputs.where((output) {
      final outputAddress = output.address;
      if (outputAddress == destinationAddress) return true;
      return output.usesOrchardReceiver &&
          outputAddress != null &&
          sameOrchardReceiver?.call(outputAddress, destinationAddress) == true;
    }).toList();
    if (matchingOutputs.isEmpty) return null;
    final fullAmountOutputs = matchingOutputs
        .where((output) => output.amountZatoshi == expectedAmountZatoshi)
        .toList();
    // A split claim may have no output carrying the full Card amount. In that
    // case every matching destination output contributes to the pool label.
    for (final output
        in fullAmountOutputs.isEmpty ? matchingOutputs : fullAmountOutputs) {
      final pool = (output.activityPool ?? output.pool).trim();
      if (pool.isEmpty || pool == 'unknown') return null;
      observedPools.add(pool);
    }
  }
  if (observedPools.length > 1 && observedPools.contains('shielded')) {
    return null;
  }
  return observedPools.length == 1 ? observedPools.single : 'mixed';
}

@visibleForTesting
PaymentLinkClaimBroadcastStatus paymentLinkClaimBroadcastStatusFromWire(
  String status,
) {
  return switch (status) {
    'broadcasted' => PaymentLinkClaimBroadcastStatus.broadcasted,
    'pending_broadcast' => PaymentLinkClaimBroadcastStatus.pendingBroadcast,
    'partial_broadcast' => PaymentLinkClaimBroadcastStatus.partialBroadcast,
    _ => throw StateError('Unknown payment link broadcast status: $status'),
  };
}

class PaymentLinkLongSyncConfirmationRequired implements Exception {
  const PaymentLinkLongSyncConfirmationRequired();
}

class PaymentLinkClaimDestinationChangedException implements Exception {
  const PaymentLinkClaimDestinationChangedException();

  @override
  String toString() =>
      'The gift card receiving account or address changed before claim.'; // l10n-ignore: exception text, UI branches on the type
}

class PaymentLinkClaimInFlightException implements Exception {
  const PaymentLinkClaimInFlightException();

  @override
  String toString() => 'This gift card is already being received.'; // l10n-ignore: exception text, UI branches on the type
}

/// This wallet already received the Gift Card, so nothing is left to claim.
///
/// [destinationAccountUuid] names the receiving account, which may since have
/// been removed. [address] is the Card's, which an address-free link lacks.
class PaymentLinkAlreadyReceivedException implements Exception {
  const PaymentLinkAlreadyReceivedException({
    required this.address,
    required this.destinationAccountUuid,
  });

  final String address;
  final String? destinationAccountUuid;

  @override
  String toString() => 'This gift card was already received in this wallet.'; // l10n-ignore: exception text, UI branches on the type
}

/// A pasted Gift Card belongs to a different Zcash network than the wallet.
///
/// This is a permanent property of the link, not a transient lookup failure,
/// so the redeem screen says so instead of offering a retry.
class PaymentLinkNetworkMismatchException implements Exception {
  const PaymentLinkNetworkMismatchException({
    required this.linkNetwork,
    required this.walletNetwork,
  });

  final String linkNetwork;
  final String walletNetwork;

  @override
  String toString() => 'This gift card is for a different Zcash network.'; // l10n-ignore: exception text, UI branches on the type
}

@visibleForTesting
void requireMatchingPaymentLinkClaimDestination({
  required String preparedAddress,
  required String currentAddress,
}) {
  if (preparedAddress != currentAddress) {
    throw const PaymentLinkClaimDestinationChangedException();
  }
}

class PaymentLinkClaimResult {
  const PaymentLinkClaimResult({
    required this.txids,
    required this.status,
    this.broadcastFailureKind,
  });

  final String txids;
  final PaymentLinkClaimBroadcastStatus status;
  final String? broadcastFailureKind;
}

/// A fully broadcast payment-link funding result.
///
/// When [fundingMetadataSaved] is false, the durable draft still preserves the
/// bearer secret, but callers must not offer another funding attempt as the
/// transaction already reached the network.
class PaymentLinkFundingResult {
  const PaymentLinkFundingResult({
    required this.link,
    required this.txids,
    required this.fundingMetadataSaved,
    required this.broadcastAccepted,
  });

  final VizorPaymentLink link;
  final String txids;

  /// Whether the durable recovery record advanced from draft to funded.
  /// The link remains recoverable from its draft when this is false.
  final bool fundingMetadataSaved;

  /// Whether the network explicitly accepted the funding broadcast. An
  /// uncertain hardware response falls back to one mined confirmation.
  final bool broadcastAccepted;
}

class PaymentLinkService
    implements PaymentLinkOperations, PaymentLinkBatchOperations {
  PaymentLinkService(
    this._ref,
    this._recoveryStore,
    this._receivedStore,
    this._recoveryReconciler,
  );

  final Ref _ref;
  final Set<String> _activeClaims = {};
  Future<void> _claimInspectionTail = Future<void>.value();
  Future<List<PaymentLinkRecoveryRecord>>? _createdRecoveryInFlight;
  final PaymentLinkRecoveryStore _recoveryStore;
  final PaymentLinkReceivedStore _receivedStore;
  final PaymentLinkRecoveryReconciler _recoveryReconciler;
  late final PaymentLinkClaimWallet _claimWallet = PaymentLinkClaimWallet(_ref);

  /// Decides both the keys of a new card and what it sets aside for its claim.
  /// Read it once for both.
  @visibleForTesting
  Future<rust_sync.WalletFeePolicy> fundingPolicy({String? network}) async =>
      _ref.read(walletFeePolicyGetterProvider)(
        dbPath: await getWalletDbPath(),
        network:
            network ??
            _ref.read(rpcEndpointFailoverProvider).current.networkName,
      );

  /// Checks just before funding that [reserve] still fits a card if funding it
  /// costs [fundingFeeZatoshi]. No reserve fits both old and new keys, so this
  /// also catches an upgrade since the card was made.
  Future<void> validateFundingReserve(
    BigInt reserve, {
    required BigInt fundingFeeZatoshi,
    String? network,
  }) async {
    final policy = await fundingPolicy(network: network);
    if (!_reserveFits(reserve, policy, fundingFeeZatoshi)) {
      throw const PaymentLinkBatchQuoteChanged();
    }
  }

  Future<BigInt> fundingAmountForDraft(VizorPaymentLink link) async {
    final record = (await _recoveryStore.load())
        .where((r) => r.link.address == link.address)
        .first;
    return paymentLinkFundingAmountZatoshi(
      link.amountZatoshi,
      claimFeeReserveZatoshi: record.claimFeeReserveZatoshi,
    );
  }

  /// The claim reserve of a card made under [policy] from the reviewed [quote].
  /// New keys need one, since its fee tells how many notes the card gets.
  BigInt _reviewedReserve(
    PaymentLinkFundingQuote? quote,
    String account,
    BigInt amount,
    rust_sync.WalletFeePolicy policy,
  ) {
    if (quote == null
        ? policy.newKeys
        : quote.sourceAccountUuid != account ||
              quote.recipientAmountZatoshi != amount ||
              !_reserveFits(
                quote.claimFeeReserveZatoshi,
                policy,
                quote.fundingFeeZatoshi,
              )) {
      throw const PaymentLinkBatchQuoteChanged();
    }
    return quote?.claimFeeReserveZatoshi ?? policy.minimumFeeZatoshi;
  }

  @override
  Future<PaymentLinkFundingQuote> quoteMaxFunding({
    required String sourceAccountUuid,
  }) async {
    if (sourceAccountUuid.isEmpty) {
      throw StateError('No active account.');
    }
    return _ref
        .read(syncProvider.notifier)
        .runWithAuthoritativeSpendable(
          accountUuid: sourceAccountUuid,
          operation: () async {
            final dbPath = await getWalletDbPath();
            final endpoint = _ref.read(rpcEndpointFailoverProvider).current;
            final estimateAddress = await rust_wallet.getUnifiedAddress(
              dbPath: dbPath,
              network: endpoint.networkName,
              accountUuid: sourceAccountUuid,
            );
            final policy = await fundingPolicy(network: endpoint.networkName);
            final estimate = await rust_sync.estimateSendMax(
              fundingPool: kShieldedOnlyFundingPool,
              dbPath: dbPath,
              network: endpoint.networkName,
              accountUuid: sourceAccountUuid,
              toAddress: estimateAddress,
            );
            final reserve = paymentLinkClaimFeeReserve(
              policy,
              estimate.feeZatoshi,
            );
            await validateFundingReserve(
              reserve,
              fundingFeeZatoshi: estimate.feeZatoshi,
              network: endpoint.networkName,
            );
            return paymentLinkMaxFundingQuote(
              sourceAccountUuid: sourceAccountUuid,
              maxSpendAmountZatoshi: estimate.amountZatoshi,
              fundingFeeZatoshi: estimate.feeZatoshi,
              claimFeeReserveZatoshi: reserve,
            );
          },
        );
  }

  @override
  Future<PaymentLinkFundingQuote> quoteFunding({
    required BigInt amountZatoshi,
    required String sourceAccountUuid,
  }) async {
    if (sourceAccountUuid.isEmpty) {
      throw StateError('No active account.');
    }
    return _ref
        .read(syncProvider.notifier)
        .runWithAuthoritativeSpendable(
          accountUuid: sourceAccountUuid,
          operation: () async {
            final dbPath = await getWalletDbPath();
            final endpoint = _ref.read(rpcEndpointFailoverProvider).current;
            final estimateAddress = await rust_wallet.getUnifiedAddress(
              dbPath: dbPath,
              network: endpoint.networkName,
              accountUuid: sourceAccountUuid,
            );
            final policy = await fundingPolicy(network: endpoint.networkName);
            Future<BigInt> estimateFee(BigInt reserve) => rust_sync.estimateFee(
              fundingPool: kShieldedOnlyFundingPool,
              dbPath: dbPath,
              network: endpoint.networkName,
              accountUuid: sourceAccountUuid,
              toAddress: estimateAddress,
              amountZatoshi: paymentLinkFundingAmountZatoshi(
                amountZatoshi,
                claimFeeReserveZatoshi: reserve,
              ),
              memo: null,
            );
            var fundingFee = await estimateFee(policy.minimumFeeZatoshi);
            final reserve = paymentLinkClaimFeeReserve(policy, fundingFee);
            if (reserve != policy.minimumFeeZatoshi) {
              // The larger amount can turn this into a key switch, which puts
              // one note on the card. The larger reserve still fits it.
              fundingFee = await estimateFee(reserve);
            }
            await validateFundingReserve(
              reserve,
              fundingFeeZatoshi: fundingFee,
              network: endpoint.networkName,
            );
            return PaymentLinkFundingQuote(
              sourceAccountUuid: sourceAccountUuid,
              recipientAmountZatoshi: amountZatoshi,
              fundingFeeZatoshi: fundingFee,
              claimFeeReserveZatoshi: reserve,
            );
          },
        );
  }

  @override
  Future<PaymentLinkBatchDraft> prepareBatch({
    required int count,
    required BigInt amountZatoshi,
    required String sourceAccountUuid,
    required PaymentLinkPresentation presentation,
    List<String>? artworkIds,
  }) async {
    final signer = _ref
        .read(accountProvider.notifier)
        .hardwareSignerKindForAccount(sourceAccountUuid);
    if (count < kPaymentLinkBatchMinCount ||
        count >
            paymentLinkBatchMaxCount(
              signer,
              newKeys: _ref.read(postQuantumActiveProvider),
            ) ||
        amountZatoshi <= BigInt.zero ||
        sourceAccountUuid.isEmpty ||
        (artworkIds != null && artworkIds.length != count)) {
      throw ArgumentError('Invalid Gift Card batch.');
    }
    final endpoint = _ref.read(rpcEndpointFailoverProvider).current;
    final endpoints = _ref.read(rpcEndpointFailoverProvider.notifier);
    final birthdayEpoch = endpoints.giftCardBirthdayEpoch;
    final birthday = await _ref.read(giftCardFundingBirthdayGetterProvider)();
    if (_ref.read(rpcEndpointFailoverProvider).current.networkName !=
        endpoint.networkName) {
      throw StateError('Gift Card network changed.');
    }
    endpoints.requireGiftCardBirthdayCurrent(
      birthdayEpoch,
      network: endpoint.networkName,
    );
    final policy = await fundingPolicy(network: endpoint.networkName);
    // A group is funded with one proof, so each card gets one note.
    final reserve = policy.minimumFeeZatoshi;
    final links = <VizorPaymentLink>[];
    for (var index = 0; index < count; index++) {
      links.add(
        (await _createFundingLink(
          amountZatoshi: amountZatoshi,
          sourceAccountUuid: sourceAccountUuid,
          presentation: artworkIds == null
              ? presentation
              : PaymentLinkPresentation(
                  artworkId: artworkIds[index],
                  message: presentation.message,
                  fiatSnapshot: presentation.fiatSnapshot,
                ),
          birthday: birthday,
          newKeys: policy.newKeys,
        )).link,
      );
    }
    // Quote before saving, so a quote that fails (such as an amount above the
    // balance while typing) never writes the card secrets.
    final BigInt fee;
    try {
      fee = await _ref
          .read(syncProvider.notifier)
          .runWithAuthoritativeSpendable(
            accountUuid: sourceAccountUuid,
            operation: () async => rust_sync.estimatePaymentLinkBatchFee(
              dbPath: await getWalletDbPath(),
              network: endpoint.networkName,
              accountUuid: sourceAccountUuid,
              addresses: [for (final link in links) link.address],
              amountZatoshi: paymentLinkFundingAmountZatoshi(
                amountZatoshi,
                claimFeeReserveZatoshi: reserve,
              ),
            ),
          );
    } catch (error) {
      if (PaymentLinkBatchRejected.from(error) case final rejected?) {
        throw rejected;
      }
      rethrow;
    }
    await validateFundingReserve(
      reserve,
      fundingFeeZatoshi: fee,
      network: endpoint.networkName,
    );
    final batchId = _newSendFlowId();
    endpoints.requireGiftCardBirthdayCurrent(
      birthdayEpoch,
      network: endpoint.networkName,
    );
    await _recoveryStore.saveBatchDrafts(
      batchId: batchId,
      links: links,
      sourceAccountUuid: sourceAccountUuid,
      claimFeeReserveZatoshi: reserve,
      validateCreation: birthday.requireCurrent,
    );
    return PaymentLinkBatchDraft(
      id: batchId,
      links: links,
      quote: PaymentLinkBatchQuote(
        sourceAccountUuid: sourceAccountUuid,
        count: count,
        recipientAmountZatoshi: amountZatoshi,
        fundingFeeZatoshi: fee,
        perCardClaimFeeReserveZatoshi: reserve,
      ),
    );
  }

  @override
  Future<void> abandonUnsubmittedBatch(String batchId) =>
      _recoveryStore.removeUnsubmittedBatch(batchId);

  @override
  Future<PaymentLinkBatchFundingResult> fundBatch(
    PaymentLinkBatchDraft draft,
  ) async {
    final accountUuid = draft.quote.sourceAccountUuid;
    final rust_sync.ExecuteProposalResult result;
    try {
      result = await runPaymentLinkFundingSubmission((markLocalSubmission) {
        if (_ref.read(accountProvider).value?.activeAccountUuid !=
                accountUuid ||
            _ref
                .read(accountProvider.notifier)
                .isHardwareAccount(accountUuid)) {
          throw StateError('The Gift Card source account changed.');
        }
        return _proposeAndExecute(
          fromAccountUuid: accountUuid,
          propose: (dbPath, network, sendFlowId) async {
            if (draft.links.any((link) => link.network != network)) {
              throw StateError('The Gift Card network changed.');
            }
            await validateFundingReserve(
              draft.quote.claimFeeReserveZatoshi ~/
                  BigInt.from(draft.quote.count),
              fundingFeeZatoshi: draft.quote.fundingFeeZatoshi,
              network: network,
            );
            return rust_sync.proposePaymentLinkBatch(
              dbPath: dbPath,
              network: network,
              accountUuid: accountUuid,
              sendFlowId: sendFlowId,
              addresses: [for (final link in draft.links) link.address],
              amountZatoshi: paymentLinkFundingAmountZatoshi(
                draft.quote.recipientAmountZatoshi,
                claimFeeReserveZatoshi:
                    draft.quote.claimFeeReserveZatoshi ~/
                    BigInt.from(draft.quote.count),
              ),
            );
          },
          checkProposal: (proposal) {
            if (proposal.feeZatoshi != draft.quote.fundingFeeZatoshi) {
              throw const PaymentLinkBatchQuoteChanged();
            }
          },
          onSubmissionStarted: () async {
            await _recoveryStore.markBatchSubmissionStarted(
              batchId: draft.id,
              chainHeight: _ref.read(syncProvider).value?.chainTipHeight ?? 0,
            );
            markLocalSubmission();
          },
        );
      });
    } on PaymentLinkFundingNotSubmittedException catch (failure) {
      // Nothing reached the network, so the drafts hold no funds. If removing
      // them fails, stale-draft recovery does it later; this still was not sent.
      try {
        await _recoveryStore.removeUnsubmittedBatch(
          draft.id,
          refusedAfterMarker: failure.afterSubmissionMarker,
        );
      } catch (cleanupError) {
        log('PaymentLinkService: unsent batch cleanup failed: $cleanupError');
      }
      final error = failure.error;
      if (error is PaymentLinkBatchQuoteChanged) throw error;
      throw PaymentLinkBatchRejected.from(error) ??
          PaymentLinkBatchPreSubmissionFailure(networkUpgradeHoldKind(error));
    }
    if (isPaymentLinkFundingBroadcastAccepted(result.status)) {
      observeActivityBroadcast(accountUuid: accountUuid, txids: result.txids);
    }
    final funding = await PaymentLinkFundingRecovery(_recoveryStore)
        .completeBatch(
          transaction: result,
          batchId: draft.id,
          fundingTxids: result.txids,
        );
    if (!funding.fundingMetadataSaved) {
      log(
        'PaymentLinkService: batch funding metadata needs recovery: '
        '${funding.recoveryError}',
      );
    }
    // Usage tracking re-registers missing cards on its next pass, so this
    // stays off the broadcast path.
    unawaited(registerBatchObservers(draft));
    unawaited(_refreshMainWalletAfterSend());
    return PaymentLinkBatchFundingResult(
      draft: draft,
      txids: result.txids,
      broadcastAccepted: isPaymentLinkFundingBroadcastAccepted(result.status),
      fundingMetadataSaved: funding.fundingMetadataSaved,
    );
  }

  @override
  Future<void> retryBatchFundingMetadata({
    required String batchId,
    required String fundingTxids,
  }) async {
    final recovery = await PaymentLinkFundingRecovery(_recoveryStore)
        .completeBatch(
          transaction: fundingTxids,
          batchId: batchId,
          fundingTxids: fundingTxids,
        );
    if (recovery.fundingMetadataSaved) return;
    Error.throwWithStackTrace(
      recovery.recoveryError!,
      recovery.recoveryStackTrace!,
    );
  }

  @override
  Future<PaymentLinkFundingResult> createFundedLink({
    required BigInt amountZatoshi,
    required String sourceAccountUuid,
    PaymentLinkPresentation? presentation,
    PaymentLinkFundingQuote? expectedQuote,
  }) async {
    if (_ref
        .read(accountProvider.notifier)
        .isHardwareAccount(sourceAccountUuid)) {
      throw StateError(
        'Keystone payment links require the hardware signing flow.',
      );
    }
    final policy = await fundingPolicy();
    final reserve = _reviewedReserve(
      expectedQuote,
      sourceAccountUuid,
      amountZatoshi,
      policy,
    );
    final prepared = await _createFundingLink(
      amountZatoshi: amountZatoshi,
      sourceAccountUuid: sourceAccountUuid,
      presentation: presentation,
      newKeys: policy.newKeys,
    );
    final link = prepared.link;
    // Gift Card funding uses one generated shielded UA and one transaction.
    // The current selector's multi-step TEX path cannot apply to this address.
    // The common send result still uses `txids`; that does not imply multi-tx
    // card creation support. Revisit activity and fee aggregation if this changes.
    final funding = await PaymentLinkFundingRecovery(_recoveryStore)
        .fund<rust_sync.ExecuteProposalResult>(
          claimFeeReserveZatoshi: reserve,
          validateCreation: prepared.birthday.requireCurrent,
          link: link,
          sourceAccountUuid: sourceAccountUuid,
          createTransaction: (markSubmissionStarted) async {
            await _registerObserver(link);
            return runPaymentLinkFundingSubmission(
              (markLocalSubmission) => _sendShielded(
                fromAccountUuid: sourceAccountUuid,
                toAddress: link.address,
                amountZatoshi: paymentLinkFundingAmountZatoshi(
                  amountZatoshi,
                  claimFeeReserveZatoshi: reserve,
                ),
                memo: null,
                beforePropose: () => validateFundingReserve(
                  reserve,
                  fundingFeeZatoshi:
                      expectedQuote?.fundingFeeZatoshi ?? BigInt.zero,
                  network: link.network,
                ),
                expectedFeeZatoshi: expectedQuote?.fundingFeeZatoshi,
                onSubmissionStarted: () async {
                  // The durable trace has to land before the broadcast, and
                  // the local marker only after it: a failed write leaves
                  // the submission unmarked, which classifies the failure as
                  // definitely-not-submitted and discards the inert draft.
                  await markSubmissionStarted();
                  markLocalSubmission();
                },
              ),
            );
          },
          // The in-memory sync tip, not a network round trip: this runs on the
          // broadcast path, and a height the wallet already knows is enough to
          // date the submission.
          currentChainHeight: () async =>
              _ref.read(syncProvider).value?.chainTipHeight ?? 0,
          fundingTxids: (result) => result.txids,
        );
    final fundingResult = funding.transaction;
    if (isPaymentLinkFundingBroadcastAccepted(fundingResult.status)) {
      observeActivityBroadcast(
        accountUuid: sourceAccountUuid,
        txids: fundingResult.txids,
      );
    }
    if (!funding.fundingMetadataSaved) {
      log(
        'PaymentLinkService: funding was submitted but recovery metadata '
        'could not be saved after retry: ${funding.recoveryError}\n'
        '${funding.recoveryStackTrace}',
      );
    }

    unawaited(_refreshMainWalletAfterSend());
    return PaymentLinkFundingResult(
      link: link,
      txids: fundingResult.txids,
      fundingMetadataSaved: funding.fundingMetadataSaved,
      broadcastAccepted: isPaymentLinkFundingBroadcastAccepted(
        fundingResult.status,
      ),
    );
  }

  void observeActivityBroadcast({
    required String accountUuid,
    required String txids,
  }) {
    if (!_ref.mounted || _ref.read(appSecurityProvider).requiresUnlock) return;
    if (!(_ref
            .read(accountProvider)
            .value
            ?.accounts
            .any((a) => a.uuid == accountUuid) ??
        false)) {
      return;
    }
    _ref
        .read(pendingActivityEvidenceProvider.notifier)
        .observe(accountUuid: accountUuid, txids: txids.split(','));
  }

  @override
  Future<void> retryFundingMetadata({
    required String address,
    required String fundingTxids,
  }) async {
    final recovery = await PaymentLinkFundingRecovery(_recoveryStore)
        .complete<String>(
          transaction: fundingTxids,
          address: address,
          fundingTxids: (txids) => txids,
        );
    if (recovery.fundingMetadataSaved) return;
    Error.throwWithStackTrace(
      recovery.recoveryError!,
      recovery.recoveryStackTrace!,
    );
  }

  /// Creates the bearer-secret account and persists its recovery record before
  /// any funding proposal can be signed or broadcast.
  Future<VizorPaymentLink> createFundingDraft({
    required BigInt amountZatoshi,
    required String sourceAccountUuid,
    PaymentLinkPresentation? presentation,
    PaymentLinkFundingQuote? expectedQuote,
  }) async {
    final policy = await fundingPolicy();
    final reserve = _reviewedReserve(
      expectedQuote,
      sourceAccountUuid,
      amountZatoshi,
      policy,
    );
    final prepared = await _createFundingLink(
      amountZatoshi: amountZatoshi,
      sourceAccountUuid: sourceAccountUuid,
      presentation: presentation,
      newKeys: policy.newKeys,
    );
    final link = prepared.link;
    await _recoveryStore.saveDraft(
      validateCreation: prepared.birthday.requireCurrent,
      claimFeeReserveZatoshi: reserve,
      link: link,
      sourceAccountUuid: sourceAccountUuid,
    );
    await _registerObserver(link);
    return link;
  }

  Future<void> _registerObserver(VizorPaymentLink link) async {
    try {
      final tracker = _ref.read(giftCardTrackingServiceProvider);
      final cards = await _recoveryStore.load();
      final card = cards
          .where((c) => c.link.address == link.address)
          .firstOrNull;
      if (card != null) await tracker.register(card);
    } catch (_) {
      // The durable draft is also a retryable registration intent. Observation
      // failure must never turn an accepted funding into another send attempt.
      log('Gift Card observer registration deferred');
    }
  }

  Future<void> registerBatchObservers(PaymentLinkBatchDraft batch) async {
    try {
      final records = await _recoveryStore.load();
      await _ref.read(giftCardTrackingServiceProvider).registerAll([
        for (final record in records)
          if (record.batchId == batch.id) record,
      ]);
    } catch (_) {
      log('Gift Card observer registration deferred');
    }
  }

  Future<_PreparedFundingLink> _createFundingLink({
    required BigInt amountZatoshi,
    required String sourceAccountUuid,
    PaymentLinkPresentation? presentation,
    GiftCardFundingBirthday? birthday,
    required bool newKeys,
  }) async {
    if (sourceAccountUuid.isEmpty) {
      throw StateError('No active account.');
    }
    if (amountZatoshi <= BigInt.zero) {
      throw ArgumentError.value(
        amountZatoshi,
        'amountZatoshi',
        'Payment link amount must be positive.',
      );
    }
    final endpoint = _ref.read(rpcEndpointFailoverProvider).current;
    if (!VizorPaymentLink.supportsNetwork(endpoint.networkName)) {
      throw StateError('Payment links are only available on mainnet.');
    }
    final endpoints = _ref.read(rpcEndpointFailoverProvider.notifier);
    final birthdayEpoch = endpoints.giftCardBirthdayEpoch;
    final fundingBirthday =
        birthday ?? await _ref.read(giftCardFundingBirthdayGetterProvider)();
    if (_ref.read(rpcEndpointFailoverProvider).current.networkName !=
        endpoint.networkName) {
      throw StateError('Gift Card network changed.');
    }
    endpoints.requireGiftCardBirthdayCurrent(
      birthdayEpoch,
      network: endpoint.networkName,
    );
    fundingBirthday.requireCurrent();
    final paymentAccount = await rust_wallet.generateSoftwareAccount(
      network: endpoint.networkName,
      newKeys: newKeys,
    );
    final ephemeralAddress = paymentAccount.unifiedAddress;
    if (ephemeralAddress.isEmpty) {
      throw StateError('Payment link account was created without an address.');
    }

    final link = VizorPaymentLink(
      network: endpoint.networkName,
      address: ephemeralAddress,
      amountZatoshi: amountZatoshi,
      mnemonic: paymentAccount.mnemonic,
      birthdayHeight: fundingBirthday.height,
      label: 'Payment link', // l10n-ignore: stored link label, data
      createdAt: DateTime.now(),
      presentation: presentation,
    );
    // Fail before saving or funding a draft if the selected share format cannot
    // represent it. All funding signers use this same creation path.
    await preparePaymentLinkShareUri(link);
    endpoints.requireGiftCardBirthdayCurrent(
      birthdayEpoch,
      network: endpoint.networkName,
    );
    fundingBirthday.requireCurrent();
    link.toRecoveryUri();
    return (link: link, birthday: fundingBirthday);
  }

  @override
  Future<List<PaymentLinkRecoveryRecord>> loadCreatedLinks() =>
      _recoveryStore.load();

  @override
  Future<List<PaymentLinkRecoveryRecord>> loadCreatedLinkRecoveries() =>
      _recoveryReconciler.load();

  @override
  Future<List<PaymentLinkRecoveryRecord>> recoverCreatedLinks() {
    final existing = _createdRecoveryInFlight;
    if (existing != null) return existing;
    final coordinator = _ref.read(paymentLinkClaimCoordinatorProvider);
    late final Future<List<PaymentLinkRecoveryRecord>> tracked;
    tracked = coordinator
        .trackPreparation(() async {
          final generation = coordinator.beginPreparation();
          void ensureActive() => coordinator.requirePreparation(generation);
          final unregister = coordinator.registerCheckCancellation(
            _claimWallet.cancelAllSyncs,
          );
          try {
            await _recoveryReconciler.load(
              ensureActive: ensureActive,
              loadLinkFundingHistory: (link) => _claimWallet.loadFundingHistory(
                link,
                ensureActive: ensureActive,
              ),
            );
            ensureActive();
            // A user can create/share cards while deferred chain checks run.
            // Publish the persisted result, never the pass's initial snapshot.
            final records = await _recoveryStore.load();
            ensureActive();
            return records;
          } finally {
            unregister();
          }
        })
        .whenComplete(() {
          if (identical(_createdRecoveryInFlight, tracked)) {
            _createdRecoveryInFlight = null;
          }
        });
    _createdRecoveryInFlight = tracked;
    return tracked;
  }

  @override
  Future<PaymentLinkRecoveryRecord> markCreatedLinkShared(
    VizorPaymentLink link,
  ) {
    return _recoveryStore.markShared(address: link.address);
  }

  @override
  Future<Map<String, PaymentLinkFundingProgress>> inspectCreatedLinkFundings(
    List<PaymentLinkRecoveryRecord> records,
  ) async {
    final needsHistory = records
        .where((record) => record.state == PaymentLinkRecoveryState.funded)
        .toList();
    if (needsHistory.isEmpty) {
      return {
        for (final record in records)
          record.link.address: PaymentLinkFundingProgress(
            confirmationCount: record.state == PaymentLinkRecoveryState.shared
                ? kPaymentLinkShareConfirmationTarget
                : 0,
          ),
      };
    }
    final endpoint = _ref.read(rpcEndpointFailoverProvider).current;
    final dbPath = await getWalletDbPath();
    final requested = <String, Set<String>>{};
    for (final record in needsHistory) {
      addPaymentLinkTransactionIds(
        requested,
        record.sourceAccountUuid,
        record.fundingTxids,
      );
    }
    final rowsByAccount = await loadPaymentLinkTransactionRows(
      dbPath: dbPath,
      network: endpoint.networkName,
      txidsByAccount: requested,
    );
    final transactionsByAccount = {
      for (final entry in rowsByAccount.entries)
        entry.key: PaymentLinkTransactionIndex(entry.value),
    };
    final cachedTip = _ref.read(syncProvider).value?.chainTipHeight ?? 0;
    final chainTipHeight = cachedTip > 0
        ? BigInt.from(cachedTip)
        : await _ref
              .read(rpcEndpointFailoverProvider.notifier)
              .getLatestBlockHeight();
    final expiredAddresses = <String>{};
    for (final record in needsHistory) {
      final fundingTxids = record.fundingTxids;
      if (fundingTxids == null ||
          !paymentLinkFundingExpired(
            fundingTxids: fundingTxids,
            transactions:
                transactionsByAccount[record.sourceAccountUuid]?.matching(
                  record.fundingTxids,
                ) ??
                const [],
          )) {
        continue;
      }
      await _recoveryStore.removeUnsharedExpiredFunding(
        address: record.link.address,
        fundingTxids: fundingTxids,
      );
      expiredAddresses.add(record.link.address);
    }
    return {
      for (final record in records)
        if (!expiredAddresses.contains(record.link.address))
          record.link.address: record.state == PaymentLinkRecoveryState.shared
              ? const PaymentLinkFundingProgress(
                  confirmationCount: kPaymentLinkShareConfirmationTarget,
                )
              : _fundingProgressForRecord(
                  record: record,
                  transactions:
                      transactionsByAccount[record.sourceAccountUuid]?.matching(
                        record.fundingTxids,
                      ) ??
                      const [],
                  chainTipHeight: chainTipHeight,
                ),
    };
  }

  @override
  Future<List<PaymentLinkReceivedRecord>> loadReceivedLinkRecoveries() {
    return _receivedStore.load();
  }

  @override
  Future<List<PaymentLinkReceivedRecord>> inspectReceivedLinkClaims(
    List<PaymentLinkReceivedRecord> _, {
    bool allowResubmit = true,
  }) async {
    // Manual checks and background recovery share a queue, while retaining
    // their own retransmission policy. Each reads the latest persisted attempt.
    final result = _claimInspectionTail.then(
      (_) => _inspectReceivedLinkClaims(allowResubmit: allowResubmit),
    );
    _claimInspectionTail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<List<PaymentLinkReceivedRecord>> _inspectReceivedLinkClaims({
    required bool allowResubmit,
  }) async {
    // The screen can optimistically render Receiving before the broadcast
    // result returns. Always reconcile from the persisted copy, which owns
    // the destination account UUID and claim txids needed for history lookup.
    var persistedRecords = (await _receivedStore.load())
        .where((record) => !_activeClaims.contains(record.address))
        .toList();
    final endpoint = _ref.read(rpcEndpointFailoverProvider).current;
    final dbPath = await getWalletDbPath();
    if (persistedRecords.any(
      (record) =>
          record.network == endpoint.networkName &&
          (record.destinationAccountUuid != null ||
              (record.status == PaymentLinkReceivedStatus.readyToClaim &&
                  record.setupAccountUuid != null)),
    )) {
      // Account removal drains this coordinator before deleting wallet rows.
      // Once resumed, use the DB rather than a possibly stale UI account list
      // before syncing or rebroadcasting any retained claim wallet.
      final accounts = await rust_wallet.listAccounts(
        dbPath: dbPath,
        network: endpoint.networkName,
      );
      persistedRecords = await discardPaymentLinkClaimsForDeletedAccounts(
        records: persistedRecords,
        network: endpoint.networkName,
        accountUuids: {for (final account in accounts) account.uuid},
        store: _receivedStore,
        deleteRetainedWallet: _claimWallet.deleteRetained,
      );
    }
    final submitting = persistedRecords
        .where(
          (record) =>
              record.needsClaimMetadataRecovery &&
              record.network == endpoint.networkName,
        )
        .toList();
    await Future.wait(
      submitting.map((record) async {
        try {
          await _recoverClaimMetadata(
            record: record,
            network: endpoint.networkName,
          );
        } catch (error, stackTrace) {
          log(
            'PaymentLinkService: retained claim metadata recovery failed for '
            '${record.address}: $error\n$stackTrace',
          );
        }
      }),
    );
    if (submitting.isNotEmpty) {
      final eligibleAddresses = persistedRecords
          .map((record) => record.address)
          .toSet();
      persistedRecords = (await _receivedStore.load())
          .where((record) => eligibleAddresses.contains(record.address))
          .toList();
    }
    final receiving = persistedRecords
        .where(
          (record) =>
              (record.status == PaymentLinkReceivedStatus.receiving ||
                  record.status == PaymentLinkReceivedStatus.received &&
                      (record.needsClaimRecovery ||
                          paymentLinkClaimPoolNeedsEnrichment(
                            record.claimDestinationPool,
                          ))) &&
              record.destinationAccountUuid != null &&
              record.claimTxids != null &&
              record.claimTxids!.trim().isNotEmpty,
        )
        .toList();
    if (receiving.isEmpty) return _receivedStore.load();

    final currentNetworkRecords = receiving
        .where((record) => record.network == endpoint.networkName)
        .toList();
    if (currentNetworkRecords.isEmpty) return _receivedStore.load();

    final retryableAddresses = <String>{};
    await Future.wait(
      currentNetworkRecords.map((record) async {
        if (record.status == PaymentLinkReceivedStatus.received &&
            !record.needsClaimRecovery) {
          return;
        }
        try {
          if (record.claimRecoveryConfirmed) {
            await reconcileObservedPaymentLinkClaimReceipt(
              record: record,
              confirmationCount: 6,
              store: _receivedStore,
              deleteRetainedWallet: _claimWallet.deleteRetained,
            );
            retryableAddresses.add(record.address);
            return;
          }
          final outcome = await _claimWallet.syncRetained(
            record: record,
            network: endpoint.networkName,
            allowResubmit: allowResubmit,
          );
          if (outcome != null) {
            await _receivedStore.markReadyToClaim(
              address: record.address,
              expected: record,
              availability: outcome,
            );
            retryableAddresses.add(record.address);
          }
        } catch (error, stackTrace) {
          log(
            'PaymentLinkService: retained claim wallet sync failed for '
            '${record.address}: $error\n$stackTrace',
          );
        }
      }),
    );
    final awaitingReceipt = currentNetworkRecords
        .where((record) => !retryableAddresses.contains(record.address))
        .toList();
    if (awaitingReceipt.isEmpty) return _receivedStore.load();

    // Detail can legitimately be unavailable immediately after broadcast
    // while the retained wallet is still catching up. Retry only the
    // display enrichment on later foreground reconciliations; a missing pool
    // must never alter the claim's lifecycle status.
    await Future.wait(
      awaitingReceipt
          .where(
            (record) => paymentLinkClaimPoolNeedsEnrichment(
              record.claimDestinationPool,
            ),
          )
          .map((record) async {
            try {
              final retainedPool = await _loadRetainedClaimDestinationPool(
                record: record,
                network: endpoint.networkName,
              );
              final pool = paymentLinkClaimPoolNeedsEnrichment(retainedPool)
                  ? await _loadRecipientClaimDestinationPool(
                          record: record,
                          dbPath: dbPath,
                          network: endpoint.networkName,
                        ) ??
                        retainedPool
                  : retainedPool;
              if (pool == null || pool == record.claimDestinationPool) return;
              await _receivedStore.updateClaimDestinationPool(
                address: record.address,
                claimDestinationPool: pool,
              );
            } catch (error, stackTrace) {
              log(
                'PaymentLinkService: claim pool metadata write failed for '
                '${record.address}: $error\n$stackTrace',
              );
            }
          }),
    );

    final legacyAwaitingReceipt = <PaymentLinkReceivedRecord>[];
    for (final record in awaitingReceipt) {
      if (record.status == PaymentLinkReceivedStatus.received &&
          !record.needsClaimRecovery) {
        continue;
      }
      int? confirmations;
      try {
        final link = record.claimLink;
        if (link == null) {
          legacyAwaitingReceipt.add(record);
          continue;
        }
        final location = await _claimWallet.locate(link);
        if (!await File(location.dbPath).exists()) {
          // Lost legacy/local cache can still settle from authoritative inbound
          // recipient history. Never infer failure from the missing file.
          legacyAwaitingReceipt.add(record);
          continue;
        }
        confirmations = await rust_sync.getPaymentLinkClaimConfirmations(
          dbPath: location.dbPath,
          claimTxids: record.claimTxids!,
        );
      } catch (error, stackTrace) {
        log(
          'PaymentLinkService: receipt observation failed for '
          '${record.address}: $error\n$stackTrace',
        );
        // An unreadable retained cache has the same recovery path as a
        // missing legacy cache: verify the saved txids in recipient history.
        legacyAwaitingReceipt.add(record);
        continue;
      }
      if (confirmations == null) {
        legacyAwaitingReceipt.add(record);
      } else if (confirmations >= 0) {
        try {
          await reconcileObservedPaymentLinkClaimReceipt(
            record: record,
            confirmationCount: confirmations,
            store: _receivedStore,
            deleteRetainedWallet: _claimWallet.deleteRetained,
          );
        } catch (error, stackTrace) {
          // Persistence/cleanup failures retry their own checkpoint. They
          // must not be mistaken for observer read failures.
          log(
            'PaymentLinkService: observed receipt reconciliation failed for '
            '${record.address}: $error\n$stackTrace',
          );
        }
      }
    }
    if (legacyAwaitingReceipt.isEmpty) return _receivedStore.load();

    final requested = <String, Set<String>>{};
    for (final record in legacyAwaitingReceipt) {
      addPaymentLinkTransactionIds(
        requested,
        record.destinationAccountUuid!,
        record.claimTxids,
      );
    }
    final rowsByAccount = await loadPaymentLinkTransactionRows(
      dbPath: dbPath,
      network: endpoint.networkName,
      txidsByAccount: requested,
    );
    final transactionsByAccount = {
      for (final entry in rowsByAccount.entries)
        entry.key: PaymentLinkTransactionIndex(entry.value),
    };
    final syncState = _ref.read(syncProvider).value;
    // A polled tip can advance before the main wallet DB has scanned it. In
    // particular, after a reorg the DB can still expose a transaction's old
    // mined height while chainTipHeight already describes the replacement
    // branch. Only confirmations covered by both heights are safe for the
    // destructive retained-wallet cleanup boundary.
    final chainTipHeight = paymentLinkVerifiedChainHeight(
      scannedHeight: syncState?.scannedHeight ?? 0,
      chainTipHeight: syncState?.chainTipHeight ?? 0,
    );

    for (final record in legacyAwaitingReceipt) {
      await reconcilePaymentLinkClaimReceipt(
        record: record,
        transactions:
            transactionsByAccount[record.destinationAccountUuid!]?.matching(
              record.claimTxids,
            ) ??
            const [],
        verifiedHeight: chainTipHeight,
        store: _receivedStore,
        deleteRetainedWallet: _claimWallet.deleteRetained,
      );
    }
    return _receivedStore.load();
  }

  PaymentLinkFundingProgress _fundingProgressForRecord({
    required PaymentLinkRecoveryRecord record,
    required List<rust_sync.TransactionInfo> transactions,
    required BigInt chainTipHeight,
  }) {
    final rawTxids = record.fundingTxids;
    if (record.state == PaymentLinkRecoveryState.draft ||
        rawTxids == null ||
        rawTxids.trim().isEmpty) {
      return const PaymentLinkFundingProgress(confirmationCount: 0);
    }
    final fundingTxids = rawTxids
        .split(',')
        .map(normalizePaymentLinkTxid)
        .where((txid) => txid.isNotEmpty)
        .toSet();
    if (fundingTxids.isEmpty) {
      return const PaymentLinkFundingProgress(confirmationCount: 0);
    }
    final minedHeights = <String, BigInt>{};
    for (final transaction in transactions) {
      final txid = normalizePaymentLinkTxid(transaction.txidHex);
      if (transaction.minedHeight <= BigInt.zero) continue;
      for (final fundingTxid in fundingTxids) {
        if (paymentLinkTxidsMatch(fundingTxid, txid)) {
          minedHeights[fundingTxid] = transaction.minedHeight;
        }
      }
    }
    final allFundingTransactionsMined = minedHeights.keys.toSet().containsAll(
      fundingTxids,
    );
    final minedHeight = allFundingTransactionsMined
        ? minedHeights.values.reduce(
            (latest, height) => height > latest ? height : latest,
          )
        : BigInt.zero;
    return PaymentLinkFundingProgress(
      confirmationCount: paymentLinkConfirmationCount(
        minedHeight: minedHeight,
        chainTipHeight: chainTipHeight,
      ),
    );
  }

  @override
  Future<PaymentLinkClaimSession> prepareClaim(
    VizorPaymentLink link, {
    bool allowLongSync = false,
  }) async {
    return _ref
        .read(paymentLinkClaimCoordinatorProvider)
        .trackPreparation(
          () => _prepareClaim(link, allowLongSync: allowLongSync),
        );
  }

  Future<PaymentLinkClaimSession> _prepareClaim(
    VizorPaymentLink link, {
    required bool allowLongSync,
  }) async {
    final coordinator = _ref.read(paymentLinkClaimCoordinatorProvider);
    final generation = coordinator.beginPreparation();
    _requireWalletUnlocked();
    final records = await _receivedStore.load();
    coordinator.requirePreparation(generation);
    final saved = records
        .where(
          (record) =>
              record.address == link.knownAddress ||
              record.claimLink?.hasSameCanonicalPayload(link) == true,
        )
        .firstOrNull;
    _requireWalletUnlocked();
    final setupAccountUuid = saved?.setupAccountUuid;
    if (setupAccountUuid != null) {
      link = await paymentLinkWithRetainedAddress(link, [saved!]);
      coordinator.requirePreparation(generation);
      return _ref
          .read(paymentLinkClaimCoordinatorProvider)
          .prepareSetupClaim(
            link,
            destinationAccountUuid: setupAccountUuid,
            allowLongSync: allowLongSync,
            prepare: () async {
              final inspection = await inspectClaim(
                link,
                allowLongSync: allowLongSync,
              );
              try {
                return await bindClaimDestination(
                  inspection,
                  destinationAccountUuid: setupAccountUuid,
                );
              } catch (error, stackTrace) {
                try {
                  await discardClaimInspection(inspection);
                } catch (_) {
                  // Keep the binding error; the saved Card owns its claim wallet.
                }
                Error.throwWithStackTrace(error, stackTrace);
              }
            },
          );
    }
    final receiverAccountUuid = _ref
        .read(accountProvider)
        .value
        ?.activeAccountUuid;
    if (receiverAccountUuid == null) {
      throw StateError('No active receive account.');
    }
    // An account switch can publish its UUID even when its address lookup
    // fails. Resolve the destination by UUID on every preparation/retry so a
    // cached address from another account cannot become a claim destination.
    final endpoint = _ref.read(rpcEndpointFailoverProvider).current;
    final receiverAddress = await rust_wallet.getUnifiedAddress(
      dbPath: await getWalletDbPath(),
      network: endpoint.networkName,
      accountUuid: receiverAccountUuid,
    );
    // Locking preserves the active UUID but clears its address. Do not restore
    // that sensitive state from a lookup that completed after the wallet locked.
    _requireWalletUnlocked();
    coordinator.requirePreparation(generation);
    if (_ref.read(accountProvider).value?.activeAccountUuid !=
        receiverAccountUuid) {
      throw const PaymentLinkClaimDestinationChangedException();
    }
    if (receiverAddress.isEmpty) {
      throw StateError('No active receive address.');
    }
    _ref
        .read(accountProvider.notifier)
        .updateActiveAddressForAccount(receiverAccountUuid, receiverAddress);
    await _requireShieldedAddress(receiverAddress);
    // Existing claims estimate once, directly against their receiving account.
    final inspection = await _inspectClaim(
      link,
      allowLongSync: allowLongSync,
      estimateDestinationAddress: receiverAddress,
      preparationGeneration: generation,
    );
    return _sessionFromInspection(
      inspection,
      destinationAddress: receiverAddress,
      destinationAccountUuid: receiverAccountUuid,
      claimableZatoshi: inspection.claimableZatoshi,
      feeZatoshi: inspection.feeZatoshi,
    );
  }

  @override
  Future<PaymentLinkClaimInspection> inspectClaim(
    VizorPaymentLink link, {
    bool allowLongSync = false,
  }) async {
    return _ref.read(paymentLinkClaimCoordinatorProvider).trackPreparation(() {
      _requireWalletUnlocked();
      return _inspectClaim(link, allowLongSync: allowLongSync);
    });
  }

  @override
  Future<PaymentLinkClaimSession> bindClaimDestination(
    PaymentLinkClaimInspection inspection, {
    required String destinationAccountUuid,
  }) async {
    _requireWalletUnlocked();
    final endpoint = _ref.read(rpcEndpointFailoverProvider).current;
    if (inspection.link.network != endpoint.networkName) {
      throw PaymentLinkNetworkMismatchException(
        linkNetwork: inspection.link.network,
        walletNetwork: endpoint.networkName,
      );
    }
    final destinationAddress = await rust_wallet.getUnifiedAddress(
      dbPath: await getWalletDbPath(),
      network: endpoint.networkName,
      accountUuid: destinationAccountUuid,
    );
    _requireWalletUnlocked();
    if (destinationAddress.isEmpty) {
      throw const PaymentLinkClaimDestinationChangedException();
    }
    await _requireShieldedAddress(destinationAddress);
    final saved = await _receivedStore.find(inspection.link.address);
    if (saved?.isClaimInFlight ?? false) {
      throw const PaymentLinkClaimInFlightException();
    }
    _requireSetupClaimDestination(saved, destinationAccountUuid);
    // Intentionally do not resync here: account setup can outlast the preview,
    // but binding does not add another scan to that path. Re-estimation uses
    // the cached card state; submission can fail or still require confirmations.
    // Once a claim is started, its saved card remains in My gift cards > Received
    // for existing failure/recovery handling. Binding alone does not save it.
    final estimate = await _estimateClaim(
      dbPath: inspection.dbPath,
      network: inspection.link.network,
      accountUuid: inspection.accountUuid,
      toAddress: destinationAddress,
    );
    _requireWalletUnlocked();
    return _sessionFromInspection(
      inspection,
      destinationAddress: destinationAddress,
      destinationAccountUuid: destinationAccountUuid,
      claimableZatoshi: paymentLinkClaimableAmountZatoshi(
        recipientAmountZatoshi: inspection.link.amountZatoshi,
        maxSpendableZatoshi: estimate?.amountZatoshi ?? BigInt.zero,
        feeZatoshi: estimate?.feeZatoshi ?? BigInt.zero,
      ),
      feeZatoshi: estimate?.feeZatoshi ?? BigInt.zero,
      isSetupClaim: saved?.setupAccountUuid != null,
    );
  }

  PaymentLinkClaimSession _sessionFromInspection(
    PaymentLinkClaimInspection inspection, {
    required String destinationAddress,
    required String destinationAccountUuid,
    required BigInt claimableZatoshi,
    required BigInt feeZatoshi,
    bool isSetupClaim = false,
  }) => PaymentLinkClaimSession(
    link: inspection.link,
    destinationAddress: destinationAddress,
    destinationAccountUuid: destinationAccountUuid,
    directory: inspection.directory,
    dbPath: inspection.dbPath,
    accountUuid: inspection.accountUuid,
    totalZatoshi: inspection.totalZatoshi,
    claimableZatoshi: claimableZatoshi,
    feeZatoshi: feeZatoshi,
    isSetupClaim: isSetupClaim,
    fundingConfirmationCount: inspection.fundingConfirmationCount,
    waitingForFundingConfirmations: inspection.waitingForFundingConfirmations,
    availability: claimableZatoshi > BigInt.zero
        ? PaymentLinkAvailability.available
        : inspection.availability == PaymentLinkAvailability.claimedElsewhere
        ? PaymentLinkAvailability.claimedElsewhere
        : PaymentLinkAvailability.noBalance,
  );

  Future<rust_sync.SendMaxEstimateResult?> _estimateClaim({
    required String dbPath,
    required String network,
    required String accountUuid,
    required String toAddress,
  }) async {
    try {
      return await rust_sync.estimatePaymentLinkClaimMax(
        dbPath: dbPath,
        network: network,
        accountUuid: accountUuid,
        toAddress: toAddress,
      );
    } catch (error) {
      if (!error.toString().toLowerCase().contains('insufficient balance')) {
        rethrow;
      }
      return null;
    }
  }

  Future<PaymentLinkClaimInspection> _inspectClaim(
    VizorPaymentLink link, {
    required bool allowLongSync,
    String? estimateDestinationAddress,
    int? preparationGeneration,
  }) async {
    final coordinator = _ref.read(paymentLinkClaimCoordinatorProvider);
    final generation = preparationGeneration ?? coordinator.beginPreparation();
    void requirePreparation() => coordinator.requirePreparation(generation);
    requirePreparation();
    log('PaymentLinkClaim: preparation started');
    final endpoint = _ref.read(rpcEndpointFailoverProvider).current;
    if (link.network != endpoint.networkName) {
      throw PaymentLinkNetworkMismatchException(
        linkNetwork: link.network,
        walletNetwork: endpoint.networkName,
      );
    }
    log('PaymentLinkClaim: endpoint validated');

    final currentTipHeight = await _ref
        .read(rpcEndpointFailoverProvider.notifier)
        .getLatestBlockHeight();
    requirePreparation();
    final claimBirthdayHeight = validatePaymentLinkClaimBirthday(
      advertisedBirthdayHeight: link.birthdayHeight,
      currentTipHeight: currentTipHeight.toInt(),
    );
    log('PaymentLinkClaim: birthday validated');
    final retainedRecords = await _receivedStore.load();
    requirePreparation();
    link = await paymentLinkWithRetainedAddress(link, retainedRecords);

    requirePreparation();
    final tempWallet = await _claimWallet.createOrOpen(link);
    log('PaymentLinkClaim: temporary wallet opened');
    var deleteOnError = !tempWallet.existed;
    try {
      requirePreparation();
      final String importedAccountUuid;
      if (tempWallet.existed) {
        List<rust_wallet.AccountInfo>? accounts;
        try {
          accounts = await rust_wallet.listAccounts(
            dbPath: tempWallet.dbPath,
            network: endpoint.networkName,
          );
        } catch (e, st) {
          log(
            'PaymentLinkService: reopening payment-link claim wallet failed; '
            'recreating it: $e\n$st',
          );
        }
        requirePreparation();
        if (accounts == null ||
            !await _claimWallet.matchesLink(
              link: link,
              accounts: accounts,
              dbPath: tempWallet.dbPath,
            )) {
          requirePreparation();
          if (accounts != null) {
            log(
              'PaymentLinkService: recreating incomplete payment-link claim '
              'wallet with ${accounts.length} account(s)',
            );
          }
          deleteOnError = true;
          await _claimWallet.resetDb(tempWallet.directory);
          requirePreparation();
          final imported = await _claimWallet.importClaimAccount(
            link: link,
            birthdayHeight: claimBirthdayHeight,
            dbPath: tempWallet.dbPath,
            network: endpoint.networkName,
          );
          importedAccountUuid = imported.accountUuid;
        } else {
          importedAccountUuid = accounts.single.uuid;
        }
      } else {
        final imported = await _claimWallet.importClaimAccount(
          link: link,
          birthdayHeight: claimBirthdayHeight,
          dbPath: tempWallet.dbPath,
          network: endpoint.networkName,
        );
        importedAccountUuid = imported.accountUuid;
      }
      requirePreparation();
      final advertisedAddress = link.knownAddress;
      if (advertisedAddress != null) {
        try {
          await rust_wallet.validateGiftAddress(
            mnemonic: link.mnemonic,
            network: link.network,
            address: advertisedAddress,
          );
        } catch (_) {
          throw const FormatException(
            'Payment link address does not match its recovery phrase.',
          );
        }
      }
      requirePreparation();
      // An old address names a received card even if its funds are at the new
      // one, since the claim wallet can show either.
      final names = await rust_wallet.getGiftAddressVariants(
        mnemonic: link.mnemonic,
        network: link.network,
      );
      requirePreparation();
      link = link.withResolvedMetadata(
        address: names.contains(advertisedAddress)
            ? advertisedAddress
            : names.first,
      );
      final existingRecord = await _receivedStore.find(link.address);
      requirePreparation();
      if (existingRecord?.isClaimInFlight ?? false) {
        throw const PaymentLinkClaimInFlightException();
      }
      // This wallet already took the balance; a scan could only report an
      // empty Card, so say where it went instead.
      if (existingRecord?.status == PaymentLinkReceivedStatus.received) {
        throw PaymentLinkAlreadyReceivedException(
          address: link.address,
          destinationAccountUuid: existingRecord!.destinationAccountUuid,
        );
      }
      log('PaymentLinkClaim: recovery address validated');

      final check = await _claimWallet.runClaimCheck(
        link: link,
        dbPath: tempWallet.dbPath,
      );
      log('PaymentLinkClaim: independent check completed');
      // Before wallet setup, use the card's own receiver only for the preview
      // estimate. This address is never used as a submitted claim destination.
      requirePreparation();
      final estimate = await _estimateClaim(
        dbPath: tempWallet.dbPath,
        network: endpoint.networkName,
        accountUuid: importedAccountUuid,
        toAddress: estimateDestinationAddress ?? link.address,
      );
      requirePreparation();
      final claimableZatoshi = paymentLinkClaimableAmountZatoshi(
        recipientAmountZatoshi: link.amountZatoshi,
        maxSpendableZatoshi: estimate?.amountZatoshi ?? BigInt.zero,
        feeZatoshi: estimate?.feeZatoshi ?? BigInt.zero,
      );

      final transactions = await rust_sync.getTransactionHistory(
        dbPath: tempWallet.dbPath,
        network: endpoint.networkName,
        accountUuid: importedAccountUuid,
        limit: null,
      );
      requirePreparation();
      link = resolvePaymentLinkCreatedAt(
        link: link,
        transactions: transactions,
      );
      if (!link.isCreatedAtProvisional) {
        await _receivedStore.resolveProvisionalCreatedAt(
          address: link.address,
          createdAt: link.createdAt,
        );
      }
      requirePreparation();
      final fundingConfirmationCount = check.fundingHeight > 0
          ? (check.checkedHeight - check.fundingHeight + 1).clamp(
              0,
              kPaymentLinkClaimConfirmationTarget,
            )
          : paymentLinkFundingConfirmationCountForClaim(
              recipientAmountZatoshi: link.amountZatoshi,
              transactions: transactions,
              chainTipHeight: currentTipHeight,
            );
      final evidence = await rust_sync.getPaymentLinkSpendEvidence(
        dbPath: tempWallet.dbPath,
        accountUuid: importedAccountUuid,
        claimTxids: existingRecord?.claimTxids ?? '',
      );
      requirePreparation();
      final availability = claimableZatoshi > BigInt.zero
          ? PaymentLinkAvailability.available
          : evidence.allFundsSpentElsewhere
          ? PaymentLinkAvailability.claimedElsewhere
          : PaymentLinkAvailability.noBalance;
      // An automatic setup inspection is a preview until the coordinator
      // commits its outcome. A pause must not turn a retryable Card into
      // noBalance before retainPendingClaim gets a chance to run.
      if (existingRecord != null &&
          !(existingRecord.status == PaymentLinkReceivedStatus.readyToClaim &&
              existingRecord.setupAccountUuid != null)) {
        await _receivedStore.setAvailability(link.address, availability);
      }
      requirePreparation();
      final waitingForFundingConfirmations = paymentLinkShouldWaitForFunding(
        recipientAmountZatoshi: link.amountZatoshi,
        totalZatoshi: check.unspentZatoshi,
        fundingConfirmationCount: fundingConfirmationCount,
        birthdayHeight: claimBirthdayHeight,
        currentTipHeight: currentTipHeight.toInt(),
      );

      log(
        'PaymentLinkClaim: balance checked '
        'claimable=${claimableZatoshi > BigInt.zero} '
        'confirmations=$fundingConfirmationCount',
      );

      return PaymentLinkClaimInspection(
        link: link,
        directory: tempWallet.directory,
        dbPath: tempWallet.dbPath,
        accountUuid: importedAccountUuid,
        totalZatoshi: check.unspentZatoshi,
        claimableZatoshi: claimableZatoshi,
        feeZatoshi: estimate?.feeZatoshi ?? BigInt.zero,
        fundingConfirmationCount: fundingConfirmationCount,
        waitingForFundingConfirmations: waitingForFundingConfirmations,
        availability: availability,
      );
    } catch (_) {
      if (deleteOnError) {
        await _claimWallet.deleteDb(tempWallet.directory);
      }
      rethrow;
    }
  }

  @override
  Future<PaymentLinkClaimResult> claimPreparedLink(
    PaymentLinkClaimSession session,
  ) async {
    if (!_activeClaims.add(session.link.address)) {
      throw const PaymentLinkClaimInFlightException();
    }
    try {
      return await _claimPreparedLink(session);
    } finally {
      _activeClaims.remove(session.link.address);
    }
  }

  Future<PaymentLinkClaimResult> _claimPreparedLink(
    PaymentLinkClaimSession session,
  ) async {
    // Freeze the available preview price before the first await. Submission
    // never waits for pricing or changes its saved value after a late response.
    final claimFiatSnapshot = _availableClaimFiatSnapshot(
      session.claimableZatoshi,
    );
    _requireWalletUnlocked();
    _requireSetupClaimDestination(
      await _receivedStore.find(session.link.address),
      session.destinationAccountUuid,
    );
    _requireWalletUnlocked();
    // Checking a Gift Card is a read-only preview. Persist it only after the
    // user explicitly starts a claim, before any broadcast can occur, so an
    // interrupted submission remains recoverable without making previews look
    // received.
    await _receivedStore.saveReady(session.link);
    final priorEvidence = await rust_sync.getPaymentLinkSpendEvidence(
      dbPath: session.dbPath,
      accountUuid: session.accountUuid,
      claimTxids: '',
    );
    final startedRecord = await _receivedStore.markClaimStarted(
      address: session.link.address,
      destinationAccountUuid: session.destinationAccountUuid,
      priorTxids: priorEvidence.localClaimTxids,
      claimedZatoshi: session.claimableZatoshi,
      fiatSnapshot: claimFiatSnapshot,
    );
    var submissionStarted = false;
    try {
      final result = await _broadcastPreparedSpend(
        session,
        onSubmissionStarted: () => submissionStarted = true,
      );
      if (result.status == PaymentLinkClaimBroadcastStatus.broadcasted) {
        observeActivityBroadcast(
          accountUuid: session.destinationAccountUuid,
          txids: result.txids,
        );
      }
      // The local claim wallet is authoritative for the destination output
      // pool. Enrichment is deliberately best-effort: a successful broadcast
      // must remain recoverable even when detail lookup is temporarily
      // unavailable.
      final claimTxids = paymentLinkBroadcastTxidsToProtocolOrder(result.txids);
      final claimSubmittedAt = startedRecord.claimSubmittedAt!;
      final claimDestinationPool = await _loadClaimDestinationPool(
        dbPath: session.dbPath,
        network: session.link.network,
        accountUuid: session.accountUuid,
        destinationAddress: session.destinationAddress,
        claimTxids: claimTxids,
        expectedAmountZatoshi: session.claimableZatoshi,
      );
      final metadataSaved = await _saveClaimMetadata(
        session: session,
        claimTxids: claimTxids,
        claimSubmittedAt: claimSubmittedAt,
        claimDestinationPool: claimDestinationPool,
      );
      if (metadataSaved &&
          result.status != PaymentLinkClaimBroadcastStatus.broadcasted) {
        await _receivedStore.setAvailability(
          session.link.address,
          result.broadcastFailureKind == 'rejected'
              ? PaymentLinkAvailability.rejected
              : PaymentLinkAvailability.checking,
        );
      }
      if (!metadataSaved) {
        log(
          'PaymentLinkService: claim was submitted but receiving metadata '
          'could not be saved after retry; retaining the claim wallet',
        );
      }
      // Keep the claim database for rebroadcast/reorg recovery. Reconciliation
      // deletes it only after every claim transaction reaches six confirmations.
      return result;
    } catch (error) {
      // Rust raises the upgrade hold before it builds the claim, so the card
      // is still ready even after the submission marker.
      if (!submissionStarted || networkUpgradeHoldKind(error) != null) {
        await _receivedStore.markReadyToClaim(
          address: session.link.address,
          expected: startedRecord,
        );
      }
      rethrow;
    }
  }

  PaymentLinkFiatSnapshot? _availableClaimFiatSnapshot(BigInt amountZatoshi) {
    if (!_ref.read(swapFeatureEnabledProvider) ||
        !_ref.exists(zecHomeMarketDataStateProvider)) {
      return null;
    }
    final marketData = _ref.read(zecHomeMarketDataStateProvider);
    final fetchedAt = marketData.fetchedAt;
    if (fetchedAt == null) return null;
    final age = _ref.read(zecMarketDataNowProvider)().difference(fetchedAt);
    // Match the shared loader's normal refresh cadence. Older display-cache
    // values and unavailable prices leave the card's enclosed fiat value intact.
    if (age.isNegative || age >= zecMarketDataRefreshInterval) return null;
    return PaymentLinkFiatSnapshot.capture(
      amountZatoshi: amountZatoshi,
      zecUsdUnitPrice: marketData.liveData?.usdPrice,
    );
  }

  Future<PaymentLinkClaimResult> _broadcastPreparedSpend(
    PaymentLinkClaimSession session, {
    FutureOr<void> Function()? onSubmissionStarted,
  }) async {
    if (!session.canClaim) {
      throw StateError('Payment link has no spendable shielded balance yet.');
    }
    final endpoint = _ref.read(rpcEndpointFailoverProvider).current;
    if (session.link.network != endpoint.networkName) {
      throw StateError(
        'Payment link is for ${session.link.network}, but this wallet is '
        'using ${endpoint.networkName}.',
      );
    }
    await _claimWallet.runClaimCheck(
      link: session.link,
      dbPath: session.dbPath,
    );
    _requireWalletUnlocked();
    final estimate = await rust_sync.estimatePaymentLinkClaimMax(
      dbPath: session.dbPath,
      network: endpoint.networkName,
      accountUuid: session.accountUuid,
      toAddress: session.destinationAddress,
    );
    // The fee can change after the preview. Send only the amount it showed.
    if (paymentLinkClaimableAmountZatoshi(
          recipientAmountZatoshi: session.link.amountZatoshi,
          maxSpendableZatoshi: estimate.amountZatoshi,
          feeZatoshi: estimate.feeZatoshi,
        ) !=
        session.claimableZatoshi) {
      throw StateError(
        'Payment link does not have the spendable shielded balance shown.',
      );
    }
    _requireWalletUnlocked();
    final sendResult = await _sendShielded(
      dbPath: session.dbPath,
      fromAccountUuid: session.accountUuid,
      toAddress: session.destinationAddress,
      amountZatoshi: session.claimableZatoshi,
      memo: null,
      mnemonic: session.link.mnemonic,
      paymentLinkClaim: true,
      beforeExecute: () => _revalidateClaimDestination(session),
      onSubmissionStarted: onSubmissionStarted,
    );
    final claimResult = PaymentLinkClaimResult(
      txids: sendResult.txids,
      status: paymentLinkClaimBroadcastStatusFromWire(sendResult.status),
      broadcastFailureKind: sendResult.broadcastFailureKind,
    );
    unawaited(_refreshMainWalletAfterSend());
    return claimResult;
  }

  Future<bool> _saveClaimMetadata({
    required PaymentLinkClaimSession session,
    required String claimTxids,
    required DateTime claimSubmittedAt,
    required String? claimDestinationPool,
  }) async {
    for (
      var attempt = 0;
      attempt < _paymentLinkClaimMetadataWriteAttempts;
      attempt++
    ) {
      try {
        await _receivedStore.markReceiving(
          address: session.link.address,
          destinationAccountUuid: session.destinationAccountUuid,
          claimTxids: claimTxids,
          claimSubmittedAt: claimSubmittedAt,
          claimDestinationPool: claimDestinationPool,
        );
        return true;
      } catch (_) {
        if (attempt + 1 == _paymentLinkClaimMetadataWriteAttempts) {
          return false;
        }
      }
    }
    return false;
  }

  Future<void> _revalidateClaimDestination(
    PaymentLinkClaimSession session,
  ) async {
    try {
      final endpoint = _ref.read(rpcEndpointFailoverProvider).current;
      final currentAddress = await rust_wallet.getUnifiedAddress(
        dbPath: await getWalletDbPath(),
        network: endpoint.networkName,
        accountUuid: session.destinationAccountUuid,
      );
      requireMatchingPaymentLinkClaimDestination(
        preparedAddress: session.destinationAddress,
        currentAddress: currentAddress,
      );
    } on PaymentLinkClaimDestinationChangedException {
      rethrow;
    } catch (_) {
      throw const PaymentLinkClaimDestinationChangedException();
    }
  }

  @override
  Future<void> discardClaimSession(PaymentLinkClaimSession session) async {
    await _claimWallet.cancelClaimSync(session.link);
    if (_ref.read(appSecurityProvider).requiresUnlock) return;
    final saved = await _receivedStore.find(session.link.address);
    if (saved?.claimLink != null) return;
    if (_ref.read(appSecurityProvider).requiresUnlock) return;
    await _claimWallet.deleteDb(session.directory);
  }

  @override
  Future<void> discardClaimInspection(
    PaymentLinkClaimInspection inspection,
  ) async {
    await _claimWallet.cancelClaimSync(inspection.link);
    // Locked storage cannot establish whether a saved card owns this wallet.
    // GiftClaimFlow retains cleanup intent and retries after unlock. Other
    // callers must also retry before relying on this guard to delete a wallet;
    // this method alone preserves the DB without scheduling a retry.
    if (_ref.read(appSecurityProvider).requiresUnlock) return;
    // A partially created first account may own this inspection before its
    // Received record is written. Its recovery journal must keep the cache.
    if (await _ref.read(paymentLinkSetupJournalPendingProvider)()) return;
    // Only cards still retaining recovery material own a cached claim wallet.
    final record = await _receivedStore.find(inspection.link.address);
    if (record?.claimLink != null) return;
    // The app may lock while the saved-card lookup is awaiting storage.
    if (_ref.read(appSecurityProvider).requiresUnlock) return;
    await _claimWallet.deleteDb(inspection.directory);
  }

  @override
  Future<void> keepReceivedLink(VizorPaymentLink link) {
    // No claim wallet exists yet, so only the record is persisted; tracked so
    // a wallet reset drains this write instead of racing it.
    return _ref
        .read(paymentLinkClaimCoordinatorProvider)
        .trackRetention(() => _receivedStore.saveReady(link));
  }

  @override
  Future<void> retainPendingClaim(PaymentLinkClaimSession session) {
    // Stop the scan but keep its database so the Card reopens already scanned;
    // tracked so a wallet reset drains this write instead of racing it.
    return _ref.read(paymentLinkClaimCoordinatorProvider).trackRetention(
      () async {
        final saved = await _receivedStore.find(session.link.address);
        if (saved?.needsClaimRecovery == true) return;
        _requireSetupClaimDestination(saved, session.destinationAccountUuid);
        await _claimWallet.cancelClaimSync(session.link);
        final record = await _receivedStore.saveReady(session.link);
        // A stale screen can request retention after six-confirmation cleanup.
        // Keep the receipt, but discard any newly recreated inspection wallet.
        if (record.claimLink == null) {
          await _claimWallet.deleteDb(session.directory);
          return;
        }
        await _receivedStore.setAvailability(
          session.link.address,
          saved?.setupAccountUuid != null &&
                  session.waitingForFundingConfirmations
              ? PaymentLinkAvailability.checking
              : session.availability,
        );
      },
      scheduleReadySetupRecovery: session.isSetupClaim,
    );
  }

  void _requireSetupClaimDestination(
    PaymentLinkReceivedRecord? saved,
    String destinationAccountUuid,
  ) {
    final setupAccountUuid = saved?.setupAccountUuid;
    if (setupAccountUuid != null &&
        setupAccountUuid != destinationAccountUuid) {
      throw const PaymentLinkClaimDestinationChangedException();
    }
  }

  @override
  Future<void> setReceivedCardArchived(String address, bool archived) {
    return _ref
        .read(paymentLinkClaimCoordinatorProvider)
        .trackRetention(() => _receivedStore.setArchived(address, archived));
  }

  @override
  Future<void> removeReceivedCard(String address) {
    return _ref.read(paymentLinkClaimCoordinatorProvider).trackRetention(
      () async {
        final record = await _receivedStore.find(address);
        if (record == null) return;
        if (!record.canRemove) {
          throw StateError('Only a Card claimed elsewhere can be removed.');
        }
        // Cancel the durable import handoff before removing the Received card,
        // including a handoff whose earlier cleanup was interrupted.
        await _ref.read(giftClaimImportStoreProvider).clearForAddress(address);
        final link = record.claimLink;
        if (link != null) await _claimWallet.cancelClaimSync(link);
        // The record goes only after its wallet, so a failed delete keeps the
        // Card listed for another try.
        if (!await _claimWallet.deleteRetained(record)) {
          throw StateError('The Card wallet could not be deleted.');
        }
        await _receivedStore.remove(address);
      },
    );
  }

  Future<void> _refreshMainWalletAfterSend() async {
    try {
      await _ref.read(syncProvider.notifier).refreshAfterSend();
    } catch (e, stackTrace) {
      log(
        'PaymentLinkService: refreshAfterSend failed (non-critical): $e\n'
        '$stackTrace',
      );
    }
  }

  Future<rust_sync.ExecuteProposalResult> _sendShielded({
    String? dbPath,
    required String fromAccountUuid,
    required String toAddress,
    required BigInt amountZatoshi,
    String? memo,
    String? mnemonic,
    BigInt? expectedFeeZatoshi,
    bool paymentLinkClaim = false,
    Future<void> Function()? beforePropose,
    Future<void> Function()? beforeExecute,
    FutureOr<void> Function()? onSubmissionStarted,
  }) async {
    await _requireShieldedAddress(toAddress);
    assert(!paymentLinkClaim || (dbPath != null && memo == null));
    return _proposeAndExecute(
      dbPath: dbPath,
      fromAccountUuid: fromAccountUuid,
      // Claims use the claim confirmation policy and discard the link
      // wallet's OVK, so the shared seed cannot recover the recipient.
      propose: (proposalDbPath, network, sendFlowId) async {
        await beforePropose?.call();
        return paymentLinkClaim
            ? rust_sync.proposePaymentLinkClaim(
                dbPath: proposalDbPath,
                network: network,
                accountUuid: fromAccountUuid,
                sendFlowId: sendFlowId,
                toAddress: toAddress,
                amountZatoshi: amountZatoshi,
              )
            : rust_sync.proposeSend(
                fundingPool: kShieldedOnlyFundingPool,
                dbPath: proposalDbPath,
                network: network,
                accountUuid: fromAccountUuid,
                sendFlowId: sendFlowId,
                toAddress: toAddress,
                amountZatoshi: amountZatoshi,
                memo: memo,
              );
      },
      checkProposal: (proposal) {
        if (expectedFeeZatoshi != null &&
            proposal.feeZatoshi != expectedFeeZatoshi) {
          throw const PaymentLinkBatchQuoteChanged();
        }
      },
      mnemonic: mnemonic,
      beforeExecute: beforeExecute,
      onSubmissionStarted: onSubmissionStarted,
    );
  }

  /// Proposes with [propose] and executes the result, discarding the proposal
  /// if [checkProposal] or execution fails.
  Future<rust_sync.ExecuteProposalResult> _proposeAndExecute({
    String? dbPath,
    required String fromAccountUuid,
    required Future<rust_sync.ProposalResult> Function(
      String dbPath,
      String network,
      String sendFlowId,
    )
    propose,
    void Function(rust_sync.ProposalResult proposal)? checkProposal,
    String? mnemonic,
    Future<void> Function()? beforeExecute,
    FutureOr<void> Function()? onSubmissionStarted,
  }) async {
    final endpoint = await _ref
        .read(rpcEndpointFailoverProvider.notifier)
        .ensureReady();
    final sendFlowId = _newSendFlowId();
    Future<({String dbPath, rust_sync.ProposalResult proposal})> createProposal(
      String proposalDbPath,
    ) async => (
      dbPath: proposalDbPath,
      proposal: await propose(proposalDbPath, endpoint.networkName, sendFlowId),
    );

    // The primary wallet shares the ordinary send flow's authoritative
    // spendable lease. Claim wallets are fully synchronized before this path.
    final proposalContext = dbPath == null
        ? await _ref
              .read(syncProvider.notifier)
              .runWithAuthoritativeSpendable(
                accountUuid: fromAccountUuid,
                operation: () async => createProposal(await getWalletDbPath()),
              )
        : await createProposal(dbPath);
    final walletDbPath = proposalContext.dbPath;
    final proposal = proposalContext.proposal;

    try {
      checkProposal?.call(proposal);
      final result = await _executeProposal(
        dbPath: walletDbPath,
        lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
        accountUuid: fromAccountUuid,
        proposalId: proposal.proposalId,
        sendFlowId: sendFlowId,
        needsSaplingParams: proposal.needsSaplingParams,
        mnemonic: mnemonic,
        beforeExecute: beforeExecute,
        onSubmissionStarted: onSubmissionStarted,
      );
      paymentLinkClaimBroadcastStatusFromWire(result.status);
      return result;
    } catch (e) {
      try {
        await rust_sync.discardProposal(
          proposalId: proposal.proposalId,
          sendFlowId: sendFlowId,
        );
      } catch (discardError) {
        log('PaymentLinkService: discardProposal failed: $discardError');
      }
      rethrow;
    }
  }

  Future<rust_sync.ExecuteProposalResult> _executeProposal({
    required String dbPath,
    required String lightwalletdUrl,
    required String accountUuid,
    required BigInt proposalId,
    required String sendFlowId,
    required bool needsSaplingParams,
    String? mnemonic,
    Future<void> Function()? beforeExecute,
    FutureOr<void> Function()? onSubmissionStarted,
  }) async {
    var saplingParams = await loadSaplingParamsStatus();
    if (needsSaplingParams && !saplingParams.complete) {
      await downloadMissingSaplingParams(
        saplingParams,
        log: (message) => log('PaymentLinkService: $message'),
      );
      saplingParams = await loadSaplingParamsStatus();
    }

    await beforeExecute?.call();
    _requireWalletUnlocked();

    if (Platform.isMacOS && mnemonic == null) {
      final password = _ref
          .read(appSecurityProvider.notifier)
          .requireSessionPasswordForNativeSecretUse();
      // Awaited, not fired: the caller's durable write must be on disk
      // before the transaction can reach the network.
      await onSubmissionStarted?.call();
      return rust_sync.executeProposalWithMacosStoredMnemonic(
        dbPath: dbPath,
        lightwalletdUrl: lightwalletdUrl,
        proposalId: proposalId,
        sendFlowId: sendFlowId,
        password: password,
        spendParamsPath: needsSaplingParams ? saplingParams.spendPath : null,
        outputParamsPath: needsSaplingParams ? saplingParams.outputPath : null,
      );
    }

    final mnemonicBytes = mnemonic == null
        ? await _ref
              .read(accountProvider.notifier)
              .getMnemonicBytesForAccount(accountUuid)
        : Uint8List.fromList(utf8.encode(mnemonic));
    if (mnemonicBytes == null || mnemonicBytes.isEmpty) {
      throw StateError('Mnemonic not found for payment link account.');
    }
    late final Future<rust_sync.ExecuteProposalResult> result;
    try {
      await onSubmissionStarted?.call();
      result = rust_sync.executeProposal(
        dbPath: dbPath,
        lightwalletdUrl: lightwalletdUrl,
        proposalId: proposalId,
        sendFlowId: sendFlowId,
        mnemonicBytes: mnemonicBytes,
        spendParamsPath: needsSaplingParams ? saplingParams.spendPath : null,
        outputParamsPath: needsSaplingParams ? saplingParams.outputPath : null,
      );
    } finally {
      _zeroize(mnemonicBytes);
    }
    return result;
  }

  Future<void> _recoverClaimMetadata({
    required PaymentLinkReceivedRecord record,
    required String network,
  }) async {
    final link = record.claimLink;
    final destinationAccountUuid = record.destinationAccountUuid;
    if (link == null || destinationAccountUuid == null) return;

    // Without the pre-attempt snapshot, local transactions could belong to
    // earlier attempts. Preserve legacy submitting records and their account
    // protection instead of guessing success/failure or retransmitting them.
    final priorTxids = record.claimPriorTxids;
    if (priorTxids == null) return;

    final tempWallet = await _claimWallet.locate(link);
    if (!await File(tempWallet.dbPath).exists()) return;

    final accounts = await rust_wallet.listAccounts(
      dbPath: tempWallet.dbPath,
      network: network,
    );
    if (!await _claimWallet.matchesLink(
      link: link,
      accounts: accounts,
      dbPath: tempWallet.dbPath,
    )) {
      return;
    }
    final evidence = await rust_sync.getPaymentLinkSpendEvidence(
      dbPath: tempWallet.dbPath,
      accountUuid: accounts.single.uuid,
      claimTxids: '',
    );
    final attemptTxids = evidence.localClaimTxids
        .where((id) => !priorTxids.contains(id))
        .toList();
    if (attemptTxids.isEmpty) {
      await _receivedStore.markReadyToClaim(
        address: record.address,
        expected: record,
        availability: evidence.allFundsSpentElsewhere
            ? PaymentLinkAvailability.claimedElsewhere
            : PaymentLinkAvailability.failed,
      );
      return;
    }
    String? destinationAddress;
    try {
      destinationAddress = await rust_wallet.getUnifiedAddress(
        dbPath: await getWalletDbPath(),
        network: network,
        accountUuid: destinationAccountUuid,
      );
    } catch (error, stackTrace) {
      log(
        'PaymentLinkService: claim destination address lookup failed during '
        'metadata recovery: $error\n$stackTrace',
      );
    }
    await _receivedStore.markReceiving(
      expected: record,
      address: record.address,
      destinationAccountUuid: destinationAccountUuid,
      claimTxids: attemptTxids.join(','),
      claimSubmittedAt: record.claimSubmittedAt!,
      claimDestinationPool: await _loadClaimDestinationPool(
        dbPath: tempWallet.dbPath,
        network: network,
        accountUuid: accounts.single.uuid,
        destinationAddress: destinationAddress,
        claimTxids: attemptTxids.join(','),
        expectedAmountZatoshi: link.amountZatoshi,
      ),
    );
  }

  Future<String?> _loadClaimDestinationPool({
    required String dbPath,
    required String network,
    required String accountUuid,
    required String? destinationAddress,
    required String claimTxids,
    required BigInt expectedAmountZatoshi,
  }) async {
    if (destinationAddress == null || destinationAddress.isEmpty) return null;
    final details = <rust_sync.TransactionDetail>[];
    try {
      final history = await rust_sync.getTransactionHistory(
        dbPath: dbPath,
        network: network,
        accountUuid: accountUuid,
        limit: null,
      );
      final detailTxids = paymentLinkClaimDetailTxids(
        claimTxids: claimTxids,
        historyTxids: history.map((transaction) => transaction.txidHex),
      );
      for (final txid in detailTxids) {
        try {
          final detail = await rust_sync.getTransactionDetail(
            dbPath: dbPath,
            network: network,
            accountUuid: accountUuid,
            txidHex: txid,
            txKind: 'sent',
          );
          details.add(detail);
        } catch (error, stackTrace) {
          log(
            'PaymentLinkService: claim destination pool lookup failed for '
            '$txid: $error\n$stackTrace',
          );
        }
      }
    } catch (error, stackTrace) {
      log(
        'PaymentLinkService: claim destination pool enrichment failed: '
        '$error\n$stackTrace',
      );
    }
    final pool = paymentLinkClaimDestinationPoolFromDetails(
      claimTxids: claimTxids,
      details: details,
      destinationAddress: destinationAddress,
      expectedAmountZatoshi: expectedAmountZatoshi,
      sameOrchardReceiver: (first, second) => rust_wallet.sameOrchardReceiver(
        network: network,
        first: first,
        second: second,
      ),
    );
    if (pool == null && details.length > 1) {
      log(
        'PaymentLinkService: claim destination pool is incomplete or ambiguous',
      );
    }
    return pool;
  }

  Future<String?> _loadRecipientClaimDestinationPool({
    required PaymentLinkReceivedRecord record,
    required String dbPath,
    required String network,
  }) async {
    final accountUuid = record.destinationAccountUuid;
    final txids = record.claimTxids;
    if (accountUuid == null || txids == null) return null;
    final history = await rust_sync.getTransactionHistory(
      dbPath: dbPath,
      network: network,
      accountUuid: accountUuid,
      limit: null,
    );
    return paymentLinkClaimDestinationPoolFromHistory(
      claimTxids: txids,
      transactions: history,
    );
  }

  Future<String?> _loadRetainedClaimDestinationPool({
    required PaymentLinkReceivedRecord record,
    required String network,
  }) async {
    final link = record.claimLink;
    final destinationAccountUuid = record.destinationAccountUuid;
    final claimTxids = record.claimTxids;
    if (link == null ||
        destinationAccountUuid == null ||
        claimTxids == null ||
        claimTxids.trim().isEmpty) {
      return null;
    }
    try {
      final tempWallet = await _claimWallet.locate(link);
      if (!await File(tempWallet.dbPath).exists()) return null;
      final accounts = await rust_wallet.listAccounts(
        dbPath: tempWallet.dbPath,
        network: network,
      );
      if (!await _claimWallet.matchesLink(
        link: link,
        accounts: accounts,
        dbPath: tempWallet.dbPath,
      )) {
        return null;
      }
      final claimAccount = accounts.single;
      final destinationAddress = await rust_wallet.getUnifiedAddress(
        dbPath: await getWalletDbPath(),
        network: network,
        accountUuid: destinationAccountUuid,
      );
      return await _loadClaimDestinationPool(
        dbPath: tempWallet.dbPath,
        network: network,
        accountUuid: claimAccount.uuid,
        destinationAddress: destinationAddress,
        claimTxids: claimTxids,
        expectedAmountZatoshi: record.receivedZatoshi,
      );
    } catch (error, stackTrace) {
      log(
        'PaymentLinkService: retained claim pool enrichment failed for '
        '${record.address}: $error\n$stackTrace',
      );
      return null;
    }
  }

  Future<void> _requireShieldedAddress(String address) async {
    final validation = await rust_sync.validateAddress(
      address: address,
      // The wallet's network, not the build default: a wallet moved off it
      // would otherwise refuse every address it can actually pay.
      network: _ref.read(rpcEndpointFailoverProvider).current.networkName,
    );
    if (!validation.isValid ||
        (validation.addressType != 'unified' &&
            validation.addressType != 'sapling')) {
      throw StateError('Payment links only support shielded addresses.');
    }
  }

  void _requireWalletUnlocked() {
    if (_ref.read(appSecurityProvider).requiresUnlock) {
      throw GiftCardPreparationInterrupted(
        GiftCardPreparationPauseReason.locked,
      );
    }
  }

  String _newSendFlowId() {
    final random = Random.secure();
    return List<int>.generate(
      16,
      (_) => random.nextInt(256),
    ).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
  }
}
