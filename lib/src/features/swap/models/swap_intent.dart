import '../domain/swap_contract.dart';
import 'swap_deposit_broadcast_result.dart';
import 'swap_message.dart';

class SwapIntentRecord {
  const SwapIntentRecord({
    required this.id,
    required this.providerLabel,
    required this.pairText,
    required this.sellAmountText,
    required this.receiveEstimateText,
    required this.status,
    required this.nextAction,
    this.sellAmountBaseUnits,
    this.direction,
    this.externalAsset,
    this.depositAddress,
    this.depositMemo,
    this.depositTxHash,
    this.providerQuoteId,
    this.swapFeeText,
    this.totalFeesText,
    this.realisedSlippageText,
    this.slippageToleranceText,
    this.minimumReceiveText,
    this.providerStatusRaw,
    this.nearIntentHash,
    this.originChainTxHash,
    this.destinationChainTxHash,
    this.originChainTxHashes,
    this.destinationChainTxHashes,
    this.providerSwapType,
    this.providerRefundInfo,
    this.fiatValueBasis,
    this.lastStatusCheckedAt,
    this.statusError,
    this.broadcastNotice,
    this.broadcastStatus,
    this.oneClickRecipient,
    this.oneClickRefundTo,
    this.userExternalContactId,
    this.depositDeadline,
    this.accountUuid,
    this.payMode = false,
    this.privateAddress = false,
    this.swapRefundIndex,
    this.walletReleased = false,
    this.startPending = false,
    this.confidential = false,
    this.createdAt,
    this.updatedAt,
    this.completedAt,
    this.depositClaimedAt,
  });

  factory SwapIntentRecord.fromIntent(SwapIntent intent) {
    return SwapIntentRecord(
      id: intent.id,
      providerLabel: intent.provider,
      pairText: intent.pair,
      sellAmountText: intent.sellAmount,
      receiveEstimateText: intent.receiveEstimate,
      status: intent.status,
      nextAction: intent.nextAction,
      sellAmountBaseUnits: intent.sellAmountBaseUnits,
      direction: intent.direction,
      externalAsset: intent.externalAsset,
      depositAddress: intent.depositAddress,
      depositMemo: intent.depositMemo,
      depositTxHash: intent.depositTxHash,
      providerQuoteId: intent.providerQuoteId,
      swapFeeText: intent.swapFeeText,
      totalFeesText: intent.totalFeesText,
      realisedSlippageText: intent.realisedSlippageText,
      slippageToleranceText: intent.slippageToleranceText,
      minimumReceiveText: intent.minimumReceiveText,
      providerStatusRaw: intent.providerStatusRaw,
      nearIntentHash: intent.nearIntentHash,
      originChainTxHash: intent.originChainTxHash,
      destinationChainTxHash: intent.destinationChainTxHash,
      originChainTxHashes: intent.originChainTxHashes,
      destinationChainTxHashes: intent.destinationChainTxHashes,
      providerSwapType: intent.providerSwapType,
      providerRefundInfo: intent.providerRefundInfo,
      fiatValueBasis: intent.fiatValueBasis,
      lastStatusCheckedAt: intent.lastStatusCheckedAt,
      statusError: intent.statusError,
      broadcastNotice: intent.broadcastNotice,
      broadcastStatus: intent.broadcastStatus,
      oneClickRecipient: intent.oneClickRecipient,
      oneClickRefundTo: intent.oneClickRefundTo,
      userExternalContactId: intent.userExternalContactId,
      depositDeadline: intent.depositDeadline,
      accountUuid: intent.accountUuid,
      payMode: intent.payMode,
      privateAddress: intent.privateAddress,
      swapRefundIndex: intent.swapRefundIndex,
      walletReleased: intent.walletReleased,
      startPending: intent.startPending,
      confidential: intent.confidential,
      createdAt: intent.createdAt,
      updatedAt: intent.updatedAt,
      completedAt: intent.completedAt,
      depositClaimedAt: intent.depositClaimedAt,
    );
  }

  final String id;
  final String providerLabel;
  final String pairText;
  final String sellAmountText;
  final String receiveEstimateText;
  final SwapIntentStatus status;

  /// A [SwapNextAction] name. Records from earlier builds may hold other
  /// text; no screen shows it.
  final String nextAction;
  final BigInt? sellAmountBaseUnits;
  final SwapDirection? direction;
  final SwapAsset? externalAsset;
  final String? depositAddress;
  final String? depositMemo;
  final String? depositTxHash;
  final String? providerQuoteId;
  final String? swapFeeText;
  final String? totalFeesText;
  final String? realisedSlippageText;
  final String? slippageToleranceText;
  final String? minimumReceiveText;
  final String? providerStatusRaw;
  final String? nearIntentHash;
  final String? originChainTxHash;
  final String? destinationChainTxHash;

  /// Every origin-chain transaction 1Click reported for the swap, in its
  /// order, or null until a status recorded them. A Zcash refund can be
  /// filed here or under [destinationChainTxHashes].
  final List<String>? originChainTxHashes;

  /// Every destination-chain transaction 1Click reported, in its order, or
  /// null until a status recorded them. The order carries no role: a payout
  /// and a refund can share this list.
  final List<String>? destinationChainTxHashes;

  /// The quote's 1Click `swapType`, such as `EXACT_OUTPUT`, as the status
  /// reports it. Null before a status recorded it.
  final String? providerSwapType;
  final SwapProviderRefundInfo? providerRefundInfo;
  final SwapFiatValueBasis? fiatValueBasis;
  final DateTime? lastStatusCheckedAt;
  final SwapMessage? statusError;
  final SwapMessage? broadcastNotice;
  final String? broadcastStatus;
  final String? oneClickRecipient;
  final String? oneClickRefundTo;
  final String? userExternalContactId;
  final DateTime? depositDeadline;
  final String? accountUuid;
  final bool payMode;

  /// See [SwapIntent.privateAddress].
  final bool privateAddress;

  /// Local refund key needed to resume a private Vault deposit after a restart.
  final BigInt? swapRefundIndex;

  /// See [SwapIntent.walletReleased].
  final bool walletReleased;

  /// See [SwapIntent.startPending].
  final bool startPending;

  /// Started on NEAR Intents' confidential route.
  final bool confidential;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final DateTime? completedAt;
  final DateTime? depositClaimedAt;

  DateTime? get activityTimestamp =>
      createdAt ?? updatedAt ?? lastStatusCheckedAt;

  SwapIntentRecord copyWith({
    String? id,
    String? providerLabel,
    String? pairText,
    String? sellAmountText,
    String? receiveEstimateText,
    SwapIntentStatus? status,
    String? nextAction,
    BigInt? sellAmountBaseUnits,
    SwapDirection? direction,
    SwapAsset? externalAsset,
    String? depositAddress,
    String? depositMemo,
    String? depositTxHash,
    String? providerQuoteId,
    String? swapFeeText,
    String? totalFeesText,
    String? realisedSlippageText,
    String? slippageToleranceText,
    String? minimumReceiveText,
    String? providerStatusRaw,
    String? nearIntentHash,
    String? originChainTxHash,
    String? destinationChainTxHash,
    List<String>? originChainTxHashes,
    List<String>? destinationChainTxHashes,
    String? providerSwapType,
    SwapProviderRefundInfo? providerRefundInfo,
    SwapFiatValueBasis? fiatValueBasis,
    DateTime? lastStatusCheckedAt,
    SwapMessage? statusError,
    SwapMessage? broadcastNotice,
    String? broadcastStatus,
    String? oneClickRecipient,
    String? oneClickRefundTo,
    String? userExternalContactId,
    DateTime? depositDeadline,
    String? accountUuid,
    bool? payMode,
    bool? privateAddress,
    BigInt? swapRefundIndex,
    bool? walletReleased,
    bool? startPending,
    bool? confidential,
    DateTime? createdAt,
    DateTime? updatedAt,
    DateTime? completedAt,
    DateTime? depositClaimedAt,
    bool clearStatusError = false,
    bool clearBroadcastNotice = false,
    bool clearBroadcastStatus = false,
  }) {
    return SwapIntentRecord(
      id: id ?? this.id,
      providerLabel: providerLabel ?? this.providerLabel,
      pairText: pairText ?? this.pairText,
      sellAmountText: sellAmountText ?? this.sellAmountText,
      receiveEstimateText: receiveEstimateText ?? this.receiveEstimateText,
      status: status ?? this.status,
      nextAction: nextAction ?? this.nextAction,
      sellAmountBaseUnits: sellAmountBaseUnits ?? this.sellAmountBaseUnits,
      direction: direction ?? this.direction,
      externalAsset: externalAsset ?? this.externalAsset,
      depositAddress: depositAddress ?? this.depositAddress,
      depositMemo: depositMemo ?? this.depositMemo,
      depositTxHash: depositTxHash ?? this.depositTxHash,
      providerQuoteId: providerQuoteId ?? this.providerQuoteId,
      swapFeeText: swapFeeText ?? this.swapFeeText,
      totalFeesText: totalFeesText ?? this.totalFeesText,
      realisedSlippageText: realisedSlippageText ?? this.realisedSlippageText,
      slippageToleranceText:
          slippageToleranceText ?? this.slippageToleranceText,
      minimumReceiveText: minimumReceiveText ?? this.minimumReceiveText,
      providerStatusRaw: providerStatusRaw ?? this.providerStatusRaw,
      nearIntentHash: nearIntentHash ?? this.nearIntentHash,
      originChainTxHash: originChainTxHash ?? this.originChainTxHash,
      destinationChainTxHash:
          destinationChainTxHash ?? this.destinationChainTxHash,
      originChainTxHashes: originChainTxHashes ?? this.originChainTxHashes,
      destinationChainTxHashes:
          destinationChainTxHashes ?? this.destinationChainTxHashes,
      providerSwapType: providerSwapType ?? this.providerSwapType,
      providerRefundInfo: providerRefundInfo ?? this.providerRefundInfo,
      fiatValueBasis: fiatValueBasis ?? this.fiatValueBasis,
      lastStatusCheckedAt: lastStatusCheckedAt ?? this.lastStatusCheckedAt,
      statusError: clearStatusError ? null : statusError ?? this.statusError,
      broadcastNotice: clearBroadcastNotice
          ? null
          : broadcastNotice ?? this.broadcastNotice,
      broadcastStatus: clearBroadcastStatus
          ? null
          : broadcastStatus ?? this.broadcastStatus,
      oneClickRecipient: oneClickRecipient ?? this.oneClickRecipient,
      oneClickRefundTo: oneClickRefundTo ?? this.oneClickRefundTo,
      userExternalContactId:
          userExternalContactId ?? this.userExternalContactId,
      depositDeadline: depositDeadline ?? this.depositDeadline,
      accountUuid: accountUuid ?? this.accountUuid,
      payMode: payMode ?? this.payMode,
      privateAddress: privateAddress ?? this.privateAddress,
      swapRefundIndex: swapRefundIndex ?? this.swapRefundIndex,
      walletReleased: walletReleased ?? this.walletReleased,
      startPending: startPending ?? this.startPending,
      confidential: confidential ?? this.confidential,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      completedAt: completedAt ?? this.completedAt,
      depositClaimedAt: depositClaimedAt ?? this.depositClaimedAt,
    );
  }
}

class SwapIntent {
  const SwapIntent({
    required this.id,
    required this.pair,
    required this.sellAmount,
    required this.receiveEstimate,
    required this.provider,
    required this.status,
    required this.nextAction,
    this.sellAmountBaseUnits,
    this.direction,
    this.externalAsset,
    this.depositAddress,
    this.depositMemo,
    this.depositTxHash,
    this.providerQuoteId,
    this.swapFeeText,
    this.totalFeesText,
    this.realisedSlippageText,
    this.slippageToleranceText,
    this.minimumReceiveText,
    this.providerStatusRaw,
    this.nearIntentHash,
    this.originChainTxHash,
    this.destinationChainTxHash,
    this.originChainTxHashes,
    this.destinationChainTxHashes,
    this.providerSwapType,
    this.providerRefundInfo,
    this.fiatValueBasis,
    this.lastStatusCheckedAt,
    this.statusError,
    this.oneClickRecipient,
    this.oneClickRefundTo,
    this.userExternalContactId,
    this.depositDeadline,
    this.accountUuid,
    this.payMode = false,
    this.privateAddress = false,
    this.swapRefundIndex,
    this.walletReleased = false,
    this.startPending = false,
    this.confidential = false,
    this.createdAt,
    this.updatedAt,
    this.completedAt,
    this.broadcastNotice,
    this.broadcastStatus,
    this.depositClaimedAt,
  });

  final String id;
  final String pair;
  final String sellAmount;
  final String receiveEstimate;
  final String provider;
  final SwapIntentStatus status;

  /// A [SwapNextAction] name. Records from earlier builds may hold other
  /// text; no screen shows it.
  final String nextAction;
  final BigInt? sellAmountBaseUnits;
  final SwapDirection? direction;
  final SwapAsset? externalAsset;
  final String? depositAddress;
  final String? depositMemo;
  final String? depositTxHash;
  final String? providerQuoteId;
  final String? swapFeeText;
  final String? totalFeesText;
  final String? realisedSlippageText;
  final String? slippageToleranceText;
  final String? minimumReceiveText;
  final String? providerStatusRaw;
  final String? nearIntentHash;
  final String? originChainTxHash;
  final String? destinationChainTxHash;

  /// Every origin-chain transaction 1Click reported for the swap, in its
  /// order, or null until a status recorded them. A Zcash refund can be
  /// filed here or under [destinationChainTxHashes].
  final List<String>? originChainTxHashes;

  /// Every destination-chain transaction 1Click reported, in its order, or
  /// null until a status recorded them. The order carries no role: a payout
  /// and a refund can share this list.
  final List<String>? destinationChainTxHashes;

  /// The quote's 1Click `swapType`, such as `EXACT_OUTPUT`, as the status
  /// reports it. Null before a status recorded it.
  final String? providerSwapType;
  final SwapProviderRefundInfo? providerRefundInfo;
  final SwapFiatValueBasis? fiatValueBasis;
  final DateTime? lastStatusCheckedAt;
  final SwapMessage? statusError;
  final String? oneClickRecipient;
  final String? oneClickRefundTo;
  final String? userExternalContactId;
  final DateTime? depositDeadline;
  final String? accountUuid;
  final bool payMode;

  /// Whether the swap's ZEC side, its payout or refund, goes to a one-time address
  /// the wallet reserved. Only these swaps share provider statuses with the wallet.
  final bool privateAddress;

  /// Local refund key needed to resume a private Vault deposit after a restart.
  final BigInt? swapRefundIndex;

  /// Whether the wallet reported that it no longer tracks the private address, so
  /// no later status can free a receive slot for it.
  final bool walletReleased;

  /// Whether this incoming private swap was saved before the wallet locked its
  /// reservation and the lock has not been confirmed. No surface shows its
  /// deposit instructions, and it is never polled, until the start clears this.
  /// One still set when loaded in a later launch never finished starting (see
  /// `SwapActivityTracker.loadIntents`).
  final bool startPending;

  /// Started on NEAR Intents' confidential route.
  final bool confidential;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final DateTime? completedAt;
  final SwapMessage? broadcastNotice;
  final String? broadcastStatus;
  final DateTime? depositClaimedAt;

  /// On-chain evidence that funds genuinely moved, used by the account-removal
  /// gate and the deadline-expiry carve-out.
  bool get hasConfirmedDepositEvidence => swapHasConfirmedDepositEvidence(
    originChainTxHash: originChainTxHash,
    depositTxHash: depositTxHash,
    broadcastStatus: broadcastStatus,
  );

  bool get hasProviderObservedDepositEvidence =>
      swapHasProviderObservedDepositEvidence(
        status: status,
        originChainTxHash: originChainTxHash,
        depositedAmountText: providerRefundInfo?.depositedAmountText,
      );

  SwapIntent copyWith({
    String? id,
    String? pair,
    String? sellAmount,
    String? receiveEstimate,
    String? provider,
    SwapIntentStatus? status,
    String? nextAction,
    BigInt? sellAmountBaseUnits,
    SwapDirection? direction,
    SwapAsset? externalAsset,
    String? depositAddress,
    String? depositMemo,
    String? depositTxHash,
    String? providerQuoteId,
    String? swapFeeText,
    String? totalFeesText,
    String? realisedSlippageText,
    String? slippageToleranceText,
    String? minimumReceiveText,
    String? providerStatusRaw,
    String? nearIntentHash,
    String? originChainTxHash,
    String? destinationChainTxHash,
    List<String>? originChainTxHashes,
    List<String>? destinationChainTxHashes,
    String? providerSwapType,
    SwapProviderRefundInfo? providerRefundInfo,
    SwapFiatValueBasis? fiatValueBasis,
    DateTime? lastStatusCheckedAt,
    SwapMessage? statusError,
    String? oneClickRecipient,
    String? oneClickRefundTo,
    String? userExternalContactId,
    DateTime? depositDeadline,
    String? accountUuid,
    bool? payMode,
    bool? privateAddress,
    BigInt? swapRefundIndex,
    bool? walletReleased,
    bool? startPending,
    bool? confidential,
    DateTime? createdAt,
    DateTime? updatedAt,
    DateTime? completedAt,
    SwapMessage? broadcastNotice,
    String? broadcastStatus,
    DateTime? depositClaimedAt,
    bool clearStatusError = false,
    bool clearBroadcastNotice = false,
    bool clearBroadcastStatus = false,
  }) {
    return SwapIntent(
      id: id ?? this.id,
      pair: pair ?? this.pair,
      sellAmount: sellAmount ?? this.sellAmount,
      receiveEstimate: receiveEstimate ?? this.receiveEstimate,
      provider: provider ?? this.provider,
      status: status ?? this.status,
      nextAction: nextAction ?? this.nextAction,
      sellAmountBaseUnits: sellAmountBaseUnits ?? this.sellAmountBaseUnits,
      direction: direction ?? this.direction,
      externalAsset: externalAsset ?? this.externalAsset,
      depositAddress: depositAddress ?? this.depositAddress,
      depositMemo: depositMemo ?? this.depositMemo,
      depositTxHash: depositTxHash ?? this.depositTxHash,
      providerQuoteId: providerQuoteId ?? this.providerQuoteId,
      swapFeeText: swapFeeText ?? this.swapFeeText,
      totalFeesText: totalFeesText ?? this.totalFeesText,
      realisedSlippageText: realisedSlippageText ?? this.realisedSlippageText,
      slippageToleranceText:
          slippageToleranceText ?? this.slippageToleranceText,
      minimumReceiveText: minimumReceiveText ?? this.minimumReceiveText,
      providerStatusRaw: providerStatusRaw ?? this.providerStatusRaw,
      nearIntentHash: nearIntentHash ?? this.nearIntentHash,
      originChainTxHash: originChainTxHash ?? this.originChainTxHash,
      destinationChainTxHash:
          destinationChainTxHash ?? this.destinationChainTxHash,
      originChainTxHashes: originChainTxHashes ?? this.originChainTxHashes,
      destinationChainTxHashes:
          destinationChainTxHashes ?? this.destinationChainTxHashes,
      providerSwapType: providerSwapType ?? this.providerSwapType,
      providerRefundInfo: providerRefundInfo ?? this.providerRefundInfo,
      fiatValueBasis: fiatValueBasis ?? this.fiatValueBasis,
      lastStatusCheckedAt: lastStatusCheckedAt ?? this.lastStatusCheckedAt,
      statusError: clearStatusError ? null : statusError ?? this.statusError,
      oneClickRecipient: oneClickRecipient ?? this.oneClickRecipient,
      oneClickRefundTo: oneClickRefundTo ?? this.oneClickRefundTo,
      userExternalContactId:
          userExternalContactId ?? this.userExternalContactId,
      depositDeadline: depositDeadline ?? this.depositDeadline,
      accountUuid: accountUuid ?? this.accountUuid,
      payMode: payMode ?? this.payMode,
      privateAddress: privateAddress ?? this.privateAddress,
      swapRefundIndex: swapRefundIndex ?? this.swapRefundIndex,
      walletReleased: walletReleased ?? this.walletReleased,
      startPending: startPending ?? this.startPending,
      confidential: confidential ?? this.confidential,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      completedAt: completedAt ?? this.completedAt,
      broadcastNotice: clearBroadcastNotice
          ? null
          : broadcastNotice ?? this.broadcastNotice,
      broadcastStatus: clearBroadcastStatus
          ? null
          : broadcastStatus ?? this.broadcastStatus,
      depositClaimedAt: depositClaimedAt ?? this.depositClaimedAt,
    );
  }
}

extension SwapIntentIterable on Iterable<SwapIntent> {
  SwapIntent? swapIntentById(String? intentId) {
    if (intentId == null) return null;
    for (final intent in this) {
      if (intent.id == intentId) return intent;
    }
    return null;
  }

  List<SwapIntent> replaceSwapIntent(String intentId, SwapIntent updated) {
    return [
      for (final intent in this) intent.id == intentId ? updated : intent,
    ];
  }

  List<SwapIntent> reconcileRefreshedSwapIntents({
    required Iterable<SwapIntent> refreshedIntents,
    required Set<String> refreshedIds,
  }) {
    final refreshedById = {
      for (final intent in refreshedIntents)
        if (refreshedIds.contains(intent.id)) intent.id: intent,
    };
    return [
      for (final current in this)
        if (refreshedIds.contains(current.id))
          refreshedById[current.id] ?? current
        else
          current,
    ];
  }
}

/// On-chain evidence that funds moved: a provider-observed source-chain
/// deposit, or a ZEC deposit that reached (or may have reached) the network.
/// Only [pendingBroadcast] means the tx never left the device; all other
/// statuses (null, broadcasted, partial, unknown, storage_failed) are treated
/// conservatively as potential on-network funds.
bool swapHasConfirmedDepositEvidence({
  String? originChainTxHash,
  String? depositTxHash,
  String? broadcastStatus,
}) {
  bool has(String? v) => v != null && v.trim().isNotEmpty;
  // Only a deposit that never (fully) reached the network is not evidence.
  // Clean/storage-failed/unknown/partial broadcasts may have funds in flight,
  // so they keep blocking removal and suppress expiry. null status (old records
  // or no broadcast) is treated conservatively as on-chain.
  final notOnNetwork =
      broadcastStatus == SwapDepositBroadcastStatus.pendingBroadcast;
  return has(originChainTxHash) || (has(depositTxHash) && !notOnNetwork);
}

/// Provider evidence that a source-chain deposit exists even when the status
/// response omits its transaction hash. Provider states after
/// `PENDING_DEPOSIT` establish the same fact, while failed/expired records
/// require an origin hash or a positive reported amount.
bool swapHasProviderObservedDepositEvidence({
  required SwapIntentStatus status,
  String? originChainTxHash,
  String? depositedAmountText,
}) {
  if (originChainTxHash?.trim().isNotEmpty ?? false) return true;
  if (_isPositiveSwapAmountText(depositedAmountText)) return true;
  return switch (status) {
    SwapIntentStatus.depositObserved ||
    SwapIntentStatus.processing ||
    SwapIntentStatus.incompleteDeposit ||
    SwapIntentStatus.complete ||
    SwapIntentStatus.refunded => true,
    _ => false,
  };
}

bool _isPositiveSwapAmountText(String? amountText) {
  final normalized = amountText?.trim();
  if (normalized == null || normalized.isEmpty) return false;
  final numericText = normalized
      .split(RegExp(r'\s+'))
      .first
      .replaceAll(',', '');
  final amount = double.tryParse(numericText);
  return amount != null && amount.isFinite && amount > 0;
}
