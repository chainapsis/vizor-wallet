/// Part of `payment_link_service.dart`: pure Gift Card claim and funding
/// arithmetic.
///
/// Confirmation counting, expiry, funding amounts, and received-status
/// derivation are decisions about numbers and wire strings only: they touch no
/// widget, no wallet DB, and no Rust call. They stay a `part` rather than their
/// own library so the `@visibleForTesting` contract on them keeps its meaning —
/// the annotation is library-scoped, and the service is their only production
/// caller.
part of 'payment_link_service.dart';

// Matches the Rust claim policy (`PAYMENT_LINK_CLAIM_CONFIRMATIONS`).
const kPaymentLinkClaimConfirmationTarget = 2;
// Claim sync scans compact blocks only, so it cannot see a just-shared card's
// funding in the mempool. Keep treating an empty card as pending this long.
const kPaymentLinkFreshCardGraceBlocks = 6;
// Match ordinary Receive for display; retain recovery material through the
// spendability window so a shallow reorg can still recover the claim.
const kPaymentLinkReceiptConfirmationTarget = 1;
const kPaymentLinkClaimRecoveryConfirmationTarget = 6;

/// Legacy reserve for persisted cards and preview-only callers. New funding
/// passes the minimum fee from Rust's target-height policy explicitly.
const kPaymentLinkClaimFeeReserveZatoshi = 10000;
const kPaymentLinkNu7ClaimFeeReserveZatoshi = 2000;
const kPaymentLinkNu9ClaimFeeReserveZatoshi = 64000;

/// For a card that is funded from more than ten notes at new addresses. It gets
/// three notes, and a claim of more than two costs this.
const kPaymentLinkNu9ManyNotesClaimFeeReserveZatoshi = 80000;

/// For the cards that test networks made at old addresses after NU9.
const kPaymentLinkKeySwitchClaimFeeReserveZatoshi = 120000;

/// The most that funding a card costs if it gets at most two notes. Three notes
/// take three proofs, which cost at least 224,000 zatoshi.
const _kTwoNotesFundingFeeZatoshi = 160000;

/// What a card sets aside for its claim if funding it under [policy] costs
/// [fundingFeeZatoshi].
@visibleForTesting
BigInt paymentLinkClaimFeeReserve(
  rust_sync.WalletFeePolicy policy,
  BigInt fundingFeeZatoshi,
) =>
    policy.newKeys &&
        fundingFeeZatoshi > BigInt.from(_kTwoNotesFundingFeeZatoshi)
    ? BigInt.from(kPaymentLinkNu9ManyNotesClaimFeeReserveZatoshi)
    : policy.minimumFeeZatoshi;

/// Whether [reserve] pays for the claim of a card funded under [policy] for
/// [fundingFeeZatoshi]. From new keys, the larger reserve fits every card.
bool _reserveFits(
  BigInt reserve,
  rust_sync.WalletFeePolicy policy,
  BigInt fundingFeeZatoshi,
) =>
    reserve == paymentLinkClaimFeeReserve(policy, fundingFeeZatoshi) ||
    policy.newKeys &&
        reserve == BigInt.from(kPaymentLinkNu9ManyNotesClaimFeeReserveZatoshi);

/// Whether [transaction] funded a card of [recipientAmountZatoshi], with any
/// fee reserve that Vizor has set aside on one.
bool _isCardFunding(
  rust_sync.TransactionInfo transaction,
  BigInt recipientAmountZatoshi,
) =>
    !transaction.expiredUnmined &&
    transaction.txKind == 'received' &&
    const [
      kPaymentLinkClaimFeeReserveZatoshi,
      kPaymentLinkNu7ClaimFeeReserveZatoshi,
      kPaymentLinkNu9ClaimFeeReserveZatoshi,
      kPaymentLinkNu9ManyNotesClaimFeeReserveZatoshi,
      kPaymentLinkKeySwitchClaimFeeReserveZatoshi,
    ].any(
      (reserve) =>
          BigInt.from(transaction.accountBalanceDelta) ==
          recipientAmountZatoshi + BigInt.from(reserve),
    );

@visibleForTesting
Future<T> runPaymentLinkFundingSubmission<T>(
  Future<T> Function(void Function() markSubmissionStarted) operation,
) async {
  var submissionStarted = false;
  try {
    return await operation(() => submissionStarted = true);
  } catch (error, stackTrace) {
    // Rust raises the upgrade hold before it builds the transaction, so it is
    // definite even after the submission marker.
    if (!submissionStarted || networkUpgradeHoldKind(error) != null) {
      throw PaymentLinkFundingNotSubmittedException(
        error,
        stackTrace,
        afterSubmissionMarker: submissionStarted,
      );
    }
    rethrow;
  }
}

BigInt paymentLinkFundingAmountZatoshi(
  BigInt recipientAmountZatoshi, {
  BigInt? claimFeeReserveZatoshi,
}) {
  if (recipientAmountZatoshi <= BigInt.zero) {
    throw ArgumentError.value(
      recipientAmountZatoshi,
      'recipientAmountZatoshi',
      'Payment link amount must be positive.',
    );
  }
  return recipientAmountZatoshi +
      (claimFeeReserveZatoshi ??
          BigInt.from(kPaymentLinkClaimFeeReserveZatoshi));
}

@visibleForTesting
int paymentLinkConfirmationCount({
  required BigInt minedHeight,
  required BigInt chainTipHeight,
}) {
  if (minedHeight <= BigInt.zero || chainTipHeight < minedHeight) return 0;
  return (chainTipHeight - minedHeight + BigInt.one).toInt();
}

@visibleForTesting
BigInt paymentLinkVerifiedChainHeight({
  required int scannedHeight,
  required int chainTipHeight,
}) {
  if (scannedHeight <= 0 || chainTipHeight <= 0) return BigInt.zero;
  return BigInt.from(min(scannedHeight, chainTipHeight));
}

@visibleForTesting
int paymentLinkFundingConfirmationCountForClaim({
  required BigInt recipientAmountZatoshi,
  required List<rust_sync.TransactionInfo> transactions,
  required BigInt chainTipHeight,
}) {
  var confirmationCount = 0;
  for (final transaction in transactions) {
    if (!_isCardFunding(transaction, recipientAmountZatoshi)) continue;
    confirmationCount = max(
      confirmationCount,
      paymentLinkConfirmationCount(
        minedHeight: transaction.minedHeight,
        chainTipHeight: chainTipHeight,
      ),
    );
  }
  return min(confirmationCount, kPaymentLinkClaimConfirmationTarget);
}

/// Preserve original/legacy dates, but replace a local fallback once mined.
@visibleForTesting
VizorPaymentLink resolvePaymentLinkCreatedAt({
  required VizorPaymentLink link,
  required List<rust_sync.TransactionInfo> transactions,
  DateTime Function()? now,
}) {
  if (link.knownCreatedAt != null && !link.isCreatedAtProvisional) return link;
  final fundingTime = paymentLinkFundingCreatedAt(
    recipientAmountZatoshi: link.amountZatoshi,
    transactions: transactions,
  );
  return link.withResolvedMetadata(
    createdAt:
        fundingTime ?? link.knownCreatedAt ?? (now ?? DateTime.now)().toUtc(),
    isCreatedAtProvisional: fundingTime == null,
  );
}

@visibleForTesting
DateTime? paymentLinkFundingCreatedAt({
  required BigInt recipientAmountZatoshi,
  required List<rust_sync.TransactionInfo> transactions,
}) {
  DateTime? createdAt;
  for (final transaction in transactions) {
    if (!_isCardFunding(transaction, recipientAmountZatoshi) ||
        transaction.blockTime <= BigInt.zero) {
      continue;
    }
    final candidate = DateTime.fromMillisecondsSinceEpoch(
      transaction.blockTime.toInt() * Duration.millisecondsPerSecond,
      isUtc: true,
    );
    if (createdAt == null || candidate.isBefore(createdAt)) {
      createdAt = candidate;
    }
  }
  return createdAt;
}

@visibleForTesting
bool paymentLinkShouldWaitForFunding({
  required BigInt recipientAmountZatoshi,
  required BigInt totalZatoshi,
  required int fundingConfirmationCount,
  required int birthdayHeight,
  required int currentTipHeight,
}) {
  if (fundingConfirmationCount >= kPaymentLinkClaimConfirmationTarget) {
    return false;
  }
  if (totalZatoshi >=
      recipientAmountZatoshi +
          BigInt.from(kPaymentLinkNu7ClaimFeeReserveZatoshi)) {
    return true;
  }
  return currentTipHeight - birthdayHeight < kPaymentLinkFreshCardGraceBlocks;
}

@visibleForTesting
PaymentLinkReceivedStatus paymentLinkReceivedStatusForTransactions({
  required String claimTxids,
  required List<rust_sync.TransactionInfo> transactions,
  required BigInt chainTipHeight,
  int confirmationTarget = kPaymentLinkReceiptConfirmationTarget,
}) {
  final expectedTxids = claimTxids
      .split(',')
      .map(normalizePaymentLinkTxid)
      .where((txid) => txid.isNotEmpty)
      .toSet();
  if (expectedTxids.isEmpty) return PaymentLinkReceivedStatus.receiving;

  bool everyTxidMatches(
    bool Function(rust_sync.TransactionInfo transaction) predicate,
  ) {
    return expectedTxids.every(
      (expectedTxid) => transactions.any(
        (transaction) =>
            paymentLinkTxidsMatch(expectedTxid, transaction.txidHex) &&
            predicate(transaction),
      ),
    );
  }

  final allConfirmed = everyTxidMatches(
    (transaction) =>
        transaction.txKind == 'received' &&
        paymentLinkConfirmationCount(
              minedHeight: transaction.minedHeight,
              chainTipHeight: chainTipHeight,
            ) >=
            confirmationTarget,
  );
  if (allConfirmed) return PaymentLinkReceivedStatus.received;

  final allExpired = paymentLinkClaimTransactionsExpired(
    claimTxids: claimTxids,
    transactions: transactions,
  );
  return allExpired
      ? PaymentLinkReceivedStatus.readyToClaim
      : PaymentLinkReceivedStatus.receiving;
}

@visibleForTesting
bool paymentLinkClaimTransactionsExpired({
  required String claimTxids,
  required List<rust_sync.TransactionInfo> transactions,
}) {
  final expectedTxids = claimTxids
      .split(',')
      .map(normalizePaymentLinkTxid)
      .where((txid) => txid.isNotEmpty)
      .toSet();
  if (expectedTxids.isEmpty) return false;
  return expectedTxids.every(
    (expectedTxid) => transactions.any(
      (transaction) =>
          paymentLinkTxidsMatch(expectedTxid, transaction.txidHex) &&
          transaction.expiredUnmined,
    ),
  );
}

/// A partially successful claim can stop waiting only once every leg is
/// terminal, with at least one failed leg. Mined legs need the same scanned
/// confirmation window used for conflict evidence and recovery cleanup.
@visibleForTesting
bool paymentLinkClaimFailureSettled({
  required String claimTxids,
  required List<rust_sync.TransactionInfo> transactions,
  required List<String> conflictedTxids,
  required BigInt verifiedHeight,
}) {
  final ids = claimTxids
      .split(',')
      .map(normalizePaymentLinkTxid)
      .where((id) => id.isNotEmpty)
      .toSet();
  if (ids.isEmpty) return false;
  bool failed(String id) =>
      conflictedTxids.any((conflict) => paymentLinkTxidsMatch(id, conflict)) ||
      transactions.any(
        (tx) => paymentLinkTxidsMatch(id, tx.txidHex) && tx.expiredUnmined,
      );
  return ids.any(failed) &&
      ids.every(
        (id) =>
            failed(id) ||
            transactions.any(
              (tx) =>
                  paymentLinkTxidsMatch(id, tx.txidHex) &&
                  paymentLinkConfirmationCount(
                        minedHeight: tx.minedHeight,
                        chainTipHeight: verifiedHeight,
                      ) >=
                      kPaymentLinkClaimRecoveryConfirmationTarget,
            ),
      );
}

const _submittedPaymentLinkFundingStatuses = {
  'broadcasted',
  'pending_broadcast',
  'partial_broadcast',
  'broadcast_unknown',
  'broadcasted_storage_failed',
};

bool isPaymentLinkFundingSubmitted({
  required String status,
  required String txids,
}) {
  return txids.trim().isNotEmpty &&
      _submittedPaymentLinkFundingStatuses.contains(status);
}

bool isPaymentLinkFundingBroadcastAccepted(String status) {
  return status == 'broadcasted' || status == 'broadcasted_storage_failed';
}

/// What a claim pays out. A card pays its amount and never a top-up, except for
/// a rest that couldn't pay another fee and would be stuck on the card. One
/// that set aside less than the fee is now pays what the fee leaves, and one
/// that doesn't hold its amount pays nothing.
@visibleForTesting
BigInt paymentLinkClaimableAmountZatoshi({
  required BigInt recipientAmountZatoshi,
  required BigInt maxSpendableZatoshi,
  required BigInt feeZatoshi,
}) {
  if (maxSpendableZatoshi + feeZatoshi < recipientAmountZatoshi) {
    return BigInt.zero;
  }
  return maxSpendableZatoshi <= recipientAmountZatoshi + feeZatoshi
      ? maxSpendableZatoshi
      : recipientAmountZatoshi;
}

@visibleForTesting
Future<bool> finalizeConfirmedPaymentLinkClaim({
  required PaymentLinkReceivedRecord record,
  required Future<bool> Function(PaymentLinkReceivedRecord record)
  deleteRetainedWallet,
  required Future<void> Function(String address) clearClaimSecret,
}) async {
  if (!await deleteRetainedWallet(record)) return false;
  await clearClaimSecret(record.address);
  return true;
}

@visibleForTesting
void requireUnlockedPaymentLinkWallet({required bool requiresUnlock}) {
  if (requiresUnlock) {
    throw StateError('Wallet is locked.');
  }
}

@visibleForTesting
int validatePaymentLinkClaimBirthday({
  required int advertisedBirthdayHeight,
  required int currentTipHeight,
}) {
  if (currentTipHeight <= 0) {
    throw StateError('Current chain tip is unavailable.');
  }
  if (advertisedBirthdayHeight <= 0) {
    throw const FormatException('Payment link birthday must be positive.');
  }
  if (advertisedBirthdayHeight > currentTipHeight) {
    throw const FormatException(
      'Payment link birthday is ahead of the current chain tip.',
    );
  }
  return advertisedBirthdayHeight;
}

const kPaymentLinkLongSyncLookbackBlocks = 100000;

@visibleForTesting
bool isLongPaymentLinkSync({
  required int birthdayHeight,
  required int currentTipHeight,
}) {
  validatePaymentLinkClaimBirthday(
    advertisedBirthdayHeight: birthdayHeight,
    currentTipHeight: currentTipHeight,
  );
  return currentTipHeight - birthdayHeight > kPaymentLinkLongSyncLookbackBlocks;
}
