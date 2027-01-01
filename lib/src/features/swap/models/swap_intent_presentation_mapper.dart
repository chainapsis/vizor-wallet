import 'swap_models.dart';

SwapIntent _swapIntentFromRecord(SwapIntentRecord record, {DateTime? now}) {
  final timestamp = now ?? DateTime.now().toUtc();
  final status = _resolveRecordedRefundStatus(
    _resolveDepositDeadlineStatus(
      providerStatus: record.status,
      deadline: record.depositDeadline,
      hasDepositEvidence: _recordHasDepositEvidence(record),
      now: timestamp,
    ),
    record.providerRefundInfo,
  );
  final nextAction = _nextActionForRestoredStatus(status, record);
  return SwapIntent(
    id: record.id,
    pair: record.pairText,
    sellAmount: record.sellAmountText,
    receiveEstimate: record.receiveEstimateText,
    provider: record.providerLabel,
    status: status,
    nextAction: nextAction,
    sellAmountBaseUnits: record.sellAmountBaseUnits,
    direction: record.direction,
    externalAsset: record.externalAsset,
    depositAddress: record.depositAddress,
    depositMemo: record.depositMemo,
    depositTxHash: record.depositTxHash,
    providerQuoteId: record.providerQuoteId,
    swapFeeText: record.swapFeeText,
    totalFeesText: record.totalFeesText,
    realisedSlippageText: record.realisedSlippageText,
    slippageToleranceText: record.slippageToleranceText,
    minimumReceiveText: record.minimumReceiveText,
    providerStatusRaw: record.providerStatusRaw,
    nearIntentHash: record.nearIntentHash,
    originChainTxHash: record.originChainTxHash,
    destinationChainTxHash: record.destinationChainTxHash,
    originChainTxHashes: record.originChainTxHashes,
    destinationChainTxHashes: record.destinationChainTxHashes,
    providerSwapType: record.providerSwapType,
    providerRefundInfo: record.providerRefundInfo,
    fiatValueBasis: record.fiatValueBasis,
    lastStatusCheckedAt: record.lastStatusCheckedAt,
    statusError: record.statusError,
    broadcastNotice: record.broadcastNotice,
    broadcastStatus: record.broadcastStatus,
    oneClickRecipient: record.oneClickRecipient,
    oneClickRefundTo: record.oneClickRefundTo,
    userExternalContactId: record.userExternalContactId,
    depositDeadline: record.depositDeadline,
    accountUuid: record.accountUuid,
    payMode: record.payMode,
    privateAddress: record.privateAddress,
    swapRefundIndex: record.swapRefundIndex,
    walletReleased: record.walletReleased,
    startPending: record.startPending,
    confidential: record.confidential,
    createdAt: record.createdAt,
    updatedAt: record.updatedAt,
    completedAt:
        record.completedAt ??
        (status.isTerminal && record.status != status ? timestamp : null),
    depositClaimedAt: record.depositClaimedAt,
  );
}

List<SwapIntent> swapIntentsFromRecords(
  Iterable<SwapIntentRecord> records, {
  DateTime? now,
}) {
  return [
    for (final record in records) _swapIntentFromRecord(record, now: now),
  ];
}

/// Applies the same deadline-derived status resolution as [swapIntentsFromRecords]
/// (e.g. a past-deadline awaiting deposit with no on-chain evidence becomes
/// `expired`) but returns a record, so list surfaces agree with the detail
/// panel instead of showing a stale raw status. Returns the record unchanged
/// when no resolution applies.
SwapIntentRecord resolveSwapRecordForDisplay(
  SwapIntentRecord record, {
  DateTime? now,
}) {
  final status = _resolveRecordedRefundStatus(
    _resolveDepositDeadlineStatus(
      providerStatus: record.status,
      deadline: record.depositDeadline,
      hasDepositEvidence: _recordHasDepositEvidence(record),
      now: now ?? DateTime.now().toUtc(),
    ),
    record.providerRefundInfo,
  );
  if (status == record.status) return record;
  return record.copyWith(
    status: status,
    nextAction: _nextActionForRestoredStatus(status, record),
  );
}

SwapIntentRecord swapIntentRecordForPersistence(
  SwapIntent intent, {
  required String accountUuid,
}) {
  return SwapIntentRecord.fromIntent(intent.copyWith(accountUuid: accountUuid));
}

SwapIntent swapIntentFromSnapshot({
  required SwapIntentSnapshot snapshot,
  required SwapQuote quote,
  required SwapAddressPlan addressPlan,
  required String accountUuid,
  String? userExternalContactId,
  bool payMode = false,
  required DateTime now,
}) {
  final depositDeadline =
      snapshot.depositInstruction.deadline ?? quote.depositInstruction.deadline;
  final refundInfo = snapshot.providerRefundInfo ?? quote.providerRefundInfo;
  final status = _resolveRecordedRefundStatus(
    _resolveDepositDeadlineStatus(
      providerStatus: snapshot.status,
      deadline: depositDeadline,
      hasDepositEvidence: _snapshotHasDepositEvidence(snapshot),
      now: now,
    ),
    refundInfo,
  );
  final nextAction = _nextActionForResolvedStatus(status, snapshot);
  final record = SwapIntentRecord(
    id: snapshot.id,
    providerLabel: snapshot.providerLabel,
    pairText: snapshot.pairText,
    sellAmountText: snapshot.sellAmountText,
    receiveEstimateText: snapshot.receiveEstimateText,
    status: status,
    nextAction: nextAction,
    sellAmountBaseUnits:
        snapshot.sellAmountBaseUnits ?? quote.sellAmountBaseUnits,
    direction: quote.direction,
    externalAsset: quote.externalAsset,
    depositAddress: quote.depositInstruction.address,
    depositMemo: quote.depositInstruction.memo,
    providerQuoteId: quote.providerQuoteId,
    swapFeeText: snapshot.swapFeeText ?? quote.feeLabel,
    totalFeesText: snapshot.totalFeesText ?? quote.totalFeesText,
    realisedSlippageText: snapshot.realisedSlippageText,
    slippageToleranceText:
        snapshot.slippageToleranceText ?? quote.slippageToleranceText,
    minimumReceiveText: snapshot.minimumReceiveText ?? quote.minimumReceiveText,
    providerStatusRaw: snapshot.providerStatusRaw,
    nearIntentHash: snapshot.nearIntentHash,
    originChainTxHash: snapshot.originChainTxHash,
    destinationChainTxHash: snapshot.destinationChainTxHash,
    originChainTxHashes: snapshot.originChainTxHashes,
    destinationChainTxHashes: snapshot.destinationChainTxHashes,
    providerSwapType: snapshot.providerSwapType ?? quote.mode.oneClickSwapType,
    providerRefundInfo: refundInfo,
    fiatValueBasis: snapshot.fiatValueBasis ?? quote.fiatValueBasis,
    oneClickRecipient: addressPlan.oneClickRecipient,
    oneClickRefundTo: addressPlan.oneClickRefundTo,
    userExternalContactId: userExternalContactId,
    depositDeadline: depositDeadline,
    accountUuid: accountUuid,
    payMode: payMode,
    privateAddress:
        quote.swapRefundIndex != null || quote.receiveRequestId != null,
    confidential: snapshot.confidential || quote.confidential,
    createdAt: now,
    updatedAt: now,
    completedAt: status.isTerminal ? now : null,
  );
  return _swapIntentFromRecord(record);
}

SwapIntent swapIntentWithBroadcastNotice(
  SwapIntent intent, {
  required SwapMessage notice,
  String? broadcastStatus,
  DateTime? updatedAt,
}) {
  return _swapIntentFromRecord(
    SwapIntentRecord.fromIntent(intent).copyWith(
      statusError: notice,
      broadcastNotice: notice,
      broadcastStatus: broadcastStatus,
      updatedAt: updatedAt ?? DateTime.now().toUtc(),
    ),
  );
}

SwapIntent swapIntentWithDepositCheckpoint(
  SwapIntent intent, {
  required String txHash,
  SwapMessage? statusError,
  SwapMessage? broadcastNotice,
  String? broadcastStatus,
  required bool clearStatusError,
  required bool clearBroadcastNotice,
  DateTime? updatedAt,
}) {
  return _swapIntentFromRecord(
    SwapIntentRecord.fromIntent(intent).copyWith(
      depositTxHash: txHash,
      statusError: statusError ?? broadcastNotice,
      broadcastNotice: broadcastNotice,
      broadcastStatus: broadcastStatus,
      clearStatusError: clearStatusError,
      clearBroadcastNotice: clearBroadcastNotice,
      clearBroadcastStatus: broadcastStatus == null && broadcastNotice == null,
      updatedAt: updatedAt ?? DateTime.now().toUtc(),
    ),
  );
}

SwapIntent swapIntentWithDepositSnapshot(
  SwapIntent intent,
  SwapIntentSnapshot snapshot, {
  required String txHash,
  SwapMessage? broadcastNotice,
  DateTime? updatedAt,
}) {
  final timestamp = updatedAt ?? DateTime.now().toUtc();
  final effectiveBroadcastNotice = broadcastNotice ?? intent.broadcastNotice;
  final updated = updateSwapIntentFromSnapshot(
    intent,
    snapshot,
    updatedAt: timestamp,
  );
  return _swapIntentFromRecord(
    SwapIntentRecord.fromIntent(updated).copyWith(
      depositTxHash: txHash,
      statusError: effectiveBroadcastNotice,
      broadcastNotice: effectiveBroadcastNotice,
      clearStatusError: effectiveBroadcastNotice == null,
      clearBroadcastNotice: effectiveBroadcastNotice == null,
      updatedAt: timestamp,
    ),
  );
}

SwapIntent updateSwapIntentFromSnapshot(
  SwapIntent intent,
  SwapIntentSnapshot snapshot, {
  DateTime? updatedAt,
  DateTime? lastStatusCheckedAt,
}) {
  final timestamp = updatedAt ?? DateTime.now().toUtc();
  final providerRefundInfo =
      intent.providerRefundInfo?.merge(snapshot.providerRefundInfo) ??
      snapshot.providerRefundInfo;
  final originChainTxHashes = _mergedChainTxHashes(
    intent.originChainTxHashes,
    snapshot.originChainTxHashes,
  );
  final destinationChainTxHashes = _mergedChainTxHashes(
    intent.destinationChainTxHashes,
    snapshot.destinationChainTxHashes,
  );
  // A completed swap is only polled again for its excess refund (see
  // [swapAwaitsRefundFollowUp]). Its outcome, amounts and dates stay as
  // recorded; only what the refund adds is taken.
  if (intent.status == SwapIntentStatus.complete) {
    return _swapIntentFromRecord(
      SwapIntentRecord.fromIntent(intent).copyWith(
        originChainTxHashes: originChainTxHashes,
        destinationChainTxHashes: destinationChainTxHashes,
        providerSwapType: snapshot.providerSwapType,
        providerRefundInfo: providerRefundInfo,
        lastStatusCheckedAt: lastStatusCheckedAt,
      ),
    );
  }
  final depositDeadline =
      snapshot.depositInstruction.deadline ?? intent.depositDeadline;
  final status = _resolveRecordedRefundStatus(
    _resolveDepositDeadlineStatus(
      providerStatus: snapshot.status,
      deadline: depositDeadline,
      hasDepositEvidence:
          swapHasProviderObservedDepositEvidence(
            status: snapshot.status,
            originChainTxHash: _hasText(intent.originChainTxHash)
                ? intent.originChainTxHash
                : snapshot.originChainTxHash,
            depositedAmountText: providerRefundInfo?.depositedAmountText,
          ) ||
          swapHasConfirmedDepositEvidence(
            originChainTxHash: _hasText(intent.originChainTxHash)
                ? intent.originChainTxHash
                : snapshot.originChainTxHash,
            depositTxHash: intent.depositTxHash,
            broadcastStatus: intent.broadcastStatus,
          ),
      now: timestamp,
    ),
    providerRefundInfo,
  );
  final nextAction = _nextActionForResolvedStatus(status, snapshot);
  // Null fields leave the stored values in place.
  final presentation = snapshot.statusOnly ? null : snapshot;
  // A status-only snapshot cannot state a finished swap's amounts, and the
  // saved quote is no result. A completion shows its payout, and a flexible
  // input's deposit, as not reported. A refund without a verified refunded
  // amount shows its sent side as not reported too, since Activity reads that
  // side as the refund.
  final unsettled = snapshot.statusOnly && status == SwapIntentStatus.complete;
  final refundUnknown =
      snapshot.statusOnly &&
      status == SwapIntentStatus.refunded &&
      !_hasPositiveAmount(providerRefundInfo?.refundedAmountText);
  final record = SwapIntentRecord.fromIntent(intent).copyWith(
    providerLabel: presentation?.providerLabel,
    pairText: presentation?.pairText,
    sellAmountText:
        presentation?.sellAmountText ??
        ((unsettled && snapshot.providerSwapType == 'FLEX_INPUT') ||
                refundUnknown
            ? kSwapNotReportedToken
            : null),
    receiveEstimateText:
        presentation?.receiveEstimateText ??
        (unsettled ? kSwapNotReportedToken : null),
    status: status,
    nextAction: nextAction,
    sellAmountBaseUnits: presentation?.sellAmountBaseUnits,
    swapFeeText: presentation?.swapFeeText,
    totalFeesText: presentation?.totalFeesText,
    realisedSlippageText: presentation?.realisedSlippageText,
    slippageToleranceText: presentation?.slippageToleranceText,
    minimumReceiveText: presentation?.minimumReceiveText,
    providerStatusRaw: snapshot.providerStatusRaw,
    nearIntentHash: snapshot.nearIntentHash,
    originChainTxHash: snapshot.originChainTxHash,
    destinationChainTxHash: snapshot.destinationChainTxHash,
    originChainTxHashes: originChainTxHashes,
    destinationChainTxHashes: destinationChainTxHashes,
    providerSwapType: snapshot.providerSwapType,
    providerRefundInfo: providerRefundInfo,
    fiatValueBasis: intent.fiatValueBasis ?? snapshot.fiatValueBasis,
    lastStatusCheckedAt: lastStatusCheckedAt,
    depositAddress:
        intent.depositAddress ?? snapshot.depositInstruction.address,
    depositMemo: intent.depositMemo ?? snapshot.depositInstruction.memo,
    depositDeadline: depositDeadline,
    // A status response that omits the echo must not clear a recorded route.
    confidential: intent.confidential || snapshot.confidential,
    updatedAt: timestamp,
    completedAt: intent.completedAt ?? (status.isTerminal ? timestamp : null),
  );
  return _swapIntentFromRecord(record);
}

SwapIntentStatus _resolveDepositDeadlineStatus({
  required SwapIntentStatus providerStatus,
  required DateTime? deadline,
  required bool hasDepositEvidence,
  required DateTime now,
}) {
  if (!_isAwaitingDepositStatus(providerStatus) ||
      deadline == null ||
      hasDepositEvidence ||
      now.toUtc().isBefore(deadline.toUtc())) {
    return providerStatus;
  }
  return SwapIntentStatus.expired;
}

SwapIntentStatus _resolveRecordedRefundStatus(
  SwapIntentStatus status,
  SwapProviderRefundInfo? refundInfo,
) {
  if (status == SwapIntentStatus.failed &&
      refundInfo?.hasRecordedRefund == true) {
    return SwapIntentStatus.refunded;
  }
  return status;
}

bool _isAwaitingDepositStatus(SwapIntentStatus status) {
  return status == SwapIntentStatus.awaitingDeposit ||
      status == SwapIntentStatus.awaitingExternalDeposit;
}

String _nextActionForResolvedStatus(
  SwapIntentStatus status,
  SwapIntentSnapshot snapshot,
) {
  if (status == SwapIntentStatus.expired &&
      snapshot.status != SwapIntentStatus.expired) {
    return SwapNextAction.startFreshQuote.name;
  }
  if (status == SwapIntentStatus.refunded &&
      snapshot.status == SwapIntentStatus.failed) {
    return SwapNextAction.refundSent.name;
  }
  return snapshot.nextAction;
}

String _nextActionForRestoredStatus(
  SwapIntentStatus status,
  SwapIntentRecord record,
) {
  if (status == SwapIntentStatus.expired &&
      record.status != SwapIntentStatus.expired) {
    return SwapNextAction.startFreshQuote.name;
  }
  if (status == SwapIntentStatus.refunded &&
      record.status == SwapIntentStatus.failed) {
    return SwapNextAction.refundSent.name;
  }
  return record.nextAction;
}

bool _hasText(String? value) => value?.trim().isNotEmpty ?? false;

/// The hashes already recorded, then any new ones the provider reports, each
/// once. A status that lists fewer keeps what an earlier one reported.
List<String> _mergedChainTxHashes(
  List<String>? recorded,
  List<String> reported,
) {
  final seen = <String>{};
  return [
    for (final hash in [...?recorded, ...reported])
      if (hash.trim().isNotEmpty && seen.add(hash.trim().toLowerCase()))
        hash.trim(),
  ];
}

bool _recordHasDepositEvidence(SwapIntentRecord record) {
  return swapHasProviderObservedDepositEvidence(
        status: record.status,
        originChainTxHash: record.originChainTxHash,
        depositedAmountText: record.providerRefundInfo?.depositedAmountText,
      ) ||
      swapHasConfirmedDepositEvidence(
        originChainTxHash: record.originChainTxHash,
        depositTxHash: record.depositTxHash,
        broadcastStatus: record.broadcastStatus,
      );
}

bool _snapshotHasDepositEvidence(SwapIntentSnapshot snapshot) {
  return swapHasProviderObservedDepositEvidence(
        status: snapshot.status,
        originChainTxHash: snapshot.originChainTxHash,
        depositedAmountText: snapshot.providerRefundInfo?.depositedAmountText,
      ) ||
      swapHasConfirmedDepositEvidence(
        originChainTxHash: snapshot.originChainTxHash,
        broadcastStatus: null,
      );
}

/// Whether `text` starts with a positive amount, as a verified refund does
/// (the same reading as Activity's refund rows).
bool _hasPositiveAmount(String? text) {
  final amount = double.tryParse(
    (text ?? '').trim().split(RegExp(r'\s+')).first.replaceAll(',', ''),
  );
  return amount != null && amount.isFinite && amount > 0;
}
