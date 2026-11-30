import 'package:flutter/widgets.dart';

import '../../core/l10n/l10n.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/app_icon.dart';
import '../../rust/api/sync.dart' as rust_sync;
import '../swap/models/swap_models.dart';
import '../swap/models/swap_payout_discovery.dart';
import '../swap/models/swap_privacy_mask.dart';
import 'activity_amount_text.dart';
import 'activity_row_mapper.dart';
import 'models/activity_row_data.dart';

const _swapActivityAmountPrivacyMaskLength = 3;

class SwapActivityRowItem {
  const SwapActivityRowItem({
    required this.intentId,
    required this.providerLabel,
    required this.sellAmountText,
    required this.receiveEstimateText,
    required this.status,
    required this.activityTimestamp,
    this.direction,
    this.externalAsset,
    this.depositTxHash,
    this.depositClaimedAt,
    this.completedAt,
    this.lastStatusCheckedAt,
    this.updatedAt,
    this.receiveWalletTxidHexes = const [],
    this.refundWalletTxidHexes = const [],
    this.depositWalletTxidHex,
    this.hasConfirmedDepositEvidence = false,
    this.depositedAmountText,
    this.refundedAmountText,
    this.payMode = false,
    this.startPending = false,
    this.privateAddress = false,
    this.confidential = false,
  });

  factory SwapActivityRowItem.fromRecord(SwapIntentRecord record) {
    final depositedAmountText = record.providerRefundInfo?.depositedAmountText;
    final hasProviderDepositEvidence = swapHasProviderObservedDepositEvidence(
      status: record.status,
      originChainTxHash: record.originChainTxHash,
      depositedAmountText: depositedAmountText,
    );
    final acceptsLocalBroadcastEvidence =
        record.status != SwapIntentStatus.failed &&
        record.status != SwapIntentStatus.expired;
    return SwapActivityRowItem(
      intentId: record.id,
      providerLabel: record.providerLabel,
      sellAmountText: record.sellAmountText,
      receiveEstimateText: record.receiveEstimateText,
      status: record.status,
      direction: record.direction,
      externalAsset: record.externalAsset,
      depositTxHash: record.depositTxHash,
      depositClaimedAt: record.depositClaimedAt,
      activityTimestamp: record.activityTimestamp,
      completedAt: record.completedAt,
      lastStatusCheckedAt: record.lastStatusCheckedAt,
      updatedAt: record.updatedAt,
      receiveWalletTxidHexes: record.direction == SwapDirection.externalToZec
          ? swapPayoutWalletTxids(
              destinationChainTxHashes: record.destinationChainTxHashes,
              destinationChainTxHash: record.destinationChainTxHash,
            )
          : const [],
      refundWalletTxidHexes: record.direction == SwapDirection.zecToExternal
          ? swapChainTxidsToWalletTxidHexes([
              ...(record.originChainTxHashes ?? [record.originChainTxHash]),
              ...(record.destinationChainTxHashes ??
                  [record.destinationChainTxHash]),
            ])
          : const [],
      depositWalletTxidHex:
          swapChainTxidToWalletTxidHex(record.depositTxHash) ??
          (record.direction == SwapDirection.zecToExternal
              ? swapChainTxidToWalletTxidHex(record.originChainTxHash)
              : null),
      hasConfirmedDepositEvidence:
          hasProviderDepositEvidence ||
          (acceptsLocalBroadcastEvidence &&
              swapHasConfirmedDepositEvidence(
                originChainTxHash: record.originChainTxHash,
                depositTxHash: record.depositTxHash,
                broadcastStatus: record.broadcastStatus,
              )),
      depositedAmountText: depositedAmountText,
      refundedAmountText: record.providerRefundInfo?.refundedAmountText,
      payMode: record.payMode,
      startPending: record.startPending,
      privateAddress: record.privateAddress,
      confidential: record.confidential,
    );
  }

  final String intentId;
  final String providerLabel;
  final String sellAmountText;
  final String receiveEstimateText;
  final SwapIntentStatus status;
  final SwapDirection? direction;
  final SwapAsset? externalAsset;
  final String? depositTxHash;
  final DateTime? depositClaimedAt;
  final DateTime? activityTimestamp;
  final DateTime? completedAt;
  final DateTime? lastStatusCheckedAt;
  final DateTime? updatedAt;

  /// Wallet-order txids that may be the ZEC payout of an external→ZEC swap,
  /// used to absorb the matching on-chain receive row into this swap's sub
  /// row. Empty for a swap that sends ZEC, whose incoming ZEC is a refund.
  final List<String> receiveWalletTxidHexes;

  /// Wallet-order txids that may be the ZEC refund of a ZEC→external swap:
  /// every hash 1Click reported, since it files a refund under either chain.
  /// Only an incoming wallet transaction among them is the refund (see
  /// [matchSwapRefundLegs]).
  final List<String> refundWalletTxidHexes;

  /// Wallet-order txid of our ZEC deposit broadcast (ZEC→external), used to
  /// suppress the duplicate standalone Sent row.
  final String? depositWalletTxidHex;

  /// Whether the deposit is known to have reached (or potentially reached)
  /// the network. Kept separate from [depositWalletTxidHex]: a locally-created
  /// pending broadcast has a txid without confirmed evidence, while a provider
  /// may report an amount without returning a matchable txid.
  final bool hasConfirmedDepositEvidence;

  /// Provider-reported amount actually detected at the deposit address.
  final String? depositedAmountText;

  /// Provider-reported amount actually returned to the source wallet.
  final String? refundedAmountText;

  final bool payMode;

  /// See [SwapIntent.startPending].
  final bool startPending;

  /// See [SwapIntent.privateAddress].
  final bool privateAddress;

  /// The [ActivityRowData.stableId] of this swap's row.
  String get stableId => 'swap:$intentId';

  /// The payout the wallet may still be finding (see
  /// [swapPayoutAwaitingDiscovery]).
  List<String>? get payoutAwaitingDiscovery => swapPayoutAwaitingDiscovery(
    privateAddress: privateAddress,
    direction: direction,
    status: status,
    walletTxids: receiveWalletTxidHexes,
  );

  /// Started on NEAR Intents' confidential route.
  final bool confidential;
}

List<SwapActivityRowItem> swapActivityRowItemsFromRecords(
  Iterable<SwapIntentRecord> records,
) {
  return [for (final record in records) SwapActivityRowItem.fromRecord(record)];
}

ActivityRowData buildSwapActivityRow({
  required BuildContext context,
  required SwapActivityRowItem item,
  bool privacyModeEnabled = false,
  bool dateOnlyTimestamp = false,
  VoidCallback? onTap,
  String? receivedAmountText,
  VoidCallback? onReceivedLegTap,
  String? returnedAmountText,
  VoidCallback? onReturnedLegTap,
  bool findingPayout = false,
}) {
  final colors = context.colors;
  final l10n = context.l10n;
  final failed = _swapActivityFailed(item.status);
  final timedOut = item.status == SwapIntentStatus.expired;
  final returnsFunds = _swapActivityReturnsFunds(item);
  final incompleteDeposit = item.status == SwapIntentStatus.incompleteDeposit;
  final complete = item.status == SwapIntentStatus.complete;
  final sellAsset = _swapActivitySellAsset(item);
  final receiveAsset = _swapActivityReceiveAsset(item);
  final progress = _swapActivityProgress(item);
  final starting = item.startPending && !item.status.isTerminal;
  final payMode = item.payMode && item.direction == SwapDirection.zecToExternal;

  return ActivityRowData(
    stableId: item.stableId,
    // Until the wallet finds the payout, the swap reads as in progress.
    title: payMode
        ? _payActivityTitle(l10n, item.status)
        : findingPayout
        ? _swapActivityTitle(l10n, SwapIntentStatus.processing)
        : _swapActivityTitle(l10n, item.status),
    leadingIconName: payMode ? AppIcons.coins : AppIcons.swapArrows,
    leadingBackgroundColor: colors.background.neutralSubtleOpacity,
    leadingIconColor: colors.icon.regular,
    leadingProgressValue: complete ? null : progress?.value,
    subtitle: payMode
        ? _payActivitySubtitle(l10n, receiveAsset)
        : _swapActivityAssetSubtitle(l10n, sellAsset) ?? item.providerLabel,
    // Only the confidential route is marked; standard rows stay unmarked.
    subtitleIconName: item.confidential ? AppIcons.incognito : null,
    subtitleIconSemanticLabel: item.confidential
        ? l10n.swapConfidentialLabel
        : null,
    amountText: activityAmountTextForFormFactor(
      payMode
          ? _payActivityAmountText(item, privacyModeEnabled: privacyModeEnabled)
          : _swapActivityAmountText(
              l10n,
              item,
              includeSign: !(returnsFunds || timedOut),
              privacyModeEnabled: privacyModeEnabled,
              showsSentAmount: returnedAmountText != null,
            ),
    ),
    amountColor: outgoingAmountColor(colors),
    amountSubtitle: timedOut ? l10n.activitySwapTimeout : null,
    amountSubtitleIconName: timedOut ? AppIcons.time : null,
    amountSubtitleIconColor: timedOut ? colors.text.secondary : null,
    statusText: starting
        ? l10n.swapStartPending
        : findingPayout
        ? l10n.swapFindingPayout
        : _swapActivityStatusText(l10n, item.status, progress),
    // The feed shows a starting swap's status, and a payout the wallet is
    // still finding, not its timestamp.
    statusIsRoutine:
        !starting &&
        !findingPayout &&
        _swapActivityStatusIsRoutine(item.status),
    statusIconName: findingPayout
        ? null
        : failed
        ? AppIcons.skull
        : item.status == SwapIntentStatus.refunded
        ? AppIcons.uturnUp
        : incompleteDeposit
        ? AppIcons.warning
        : complete
        ? null
        : AppIcons.loader,
    statusColor: failed
        ? colors.text.destructive
        : incompleteDeposit
        ? colors.text.brandCrimson
        : colors.text.secondary,
    timestampText: formatActivityTimestamp(
      l10n,
      item.activityTimestamp,
      dateOnly: dateOnlyTimestamp,
    ),
    childRows: _swapActivityChildRows(
      context: context,
      item: item,
      receiveAsset: receiveAsset,
      privacyModeEnabled: privacyModeEnabled,
      receivedAmountText: receivedAmountText,
      onReceivedLegTap: onReceivedLegTap,
      returnedAmountText: returnedAmountText,
      onReturnedLegTap: onReturnedLegTap,
      dateOnlyTimestamp: dateOnlyTimestamp,
      findingPayout: findingPayout,
    ),
    onTap: onTap,
  );
}

/// Results-only sub rows: a single settled leg per swap group. In-progress
/// legs render no sub row — the parent's progress ring carries that state.
List<ActivityRowData> _swapActivityChildRows({
  required BuildContext context,
  required SwapActivityRowItem item,
  required SwapAsset? receiveAsset,
  required bool privacyModeEnabled,
  required String? receivedAmountText,
  required VoidCallback? onReceivedLegTap,
  required String? returnedAmountText,
  required VoidCallback? onReturnedLegTap,
  required bool dateOnlyTimestamp,
  required bool findingPayout,
}) {
  final direction = item.direction;
  if (direction == null || receiveAsset == null) return const [];
  final colors = context.colors;
  final l10n = context.l10n;
  // The unused ZEC a completed ZEC→external swap got back, once the wallet
  // holds it (see [SwapActivityLegAbsorption.refundTxByIntent]).
  final returnedRows = [
    if (returnedAmountText != null &&
        item.status == SwapIntentStatus.complete &&
        direction == SwapDirection.zecToExternal)
      ActivityRowData(
        stableId: 'swap:${item.intentId}:returned',
        title: l10n.swapActivityUnusedAsset(SwapAsset.zec.symbol),
        leadingIconName: AppIcons.swapArrows,
        leadingBackgroundColor: colors.background.neutralSubtleOpacity,
        leadingIconColor: colors.icon.regular,
        amountText: activityAmountTextForFormFactor(
          _swapActivityAmountTextForPrivacy(
            returnedAmountText,
            privacyModeEnabled: privacyModeEnabled,
          ),
        ),
        amountColor: outgoingAmountColor(colors),
        statusText: '',
        timestampText: dateOnlyTimestamp
            ? _swapActivityChildTimestamp(l10n, item, dateOnly: true)
            : '',
        onTap: onReturnedLegTap,
      ),
  ];
  if (item.payMode && direction == SwapDirection.zecToExternal) {
    return returnedRows;
  }
  // A payout the wallet hasn't found yet isn't settled.
  if (item.status != SwapIntentStatus.complete || findingPayout) {
    return const [];
  }

  final receivesZec = direction == SwapDirection.externalToZec;
  // The absorbed on-chain receive carries the real settled amount; fall back
  // to the quote estimate until the payout tx is matched.
  final amountText = receivesZec && receivedAmountText != null
      ? _swapActivityAmountTextForPrivacy(
          receivedAmountText,
          privacyModeEnabled: privacyModeEnabled,
        )
      : _swapActivityReceiveAmountText(
          l10n,
          item,
          privacyModeEnabled: privacyModeEnabled,
        );
  return [
    ActivityRowData(
      stableId:
          'swap:${item.intentId}:${receivesZec ? 'received' : 'deposited'}',
      title: receivesZec
          ? l10n.activitySwapReceivedAsset(receiveAsset.symbol)
          : l10n.activitySwapDepositedAsset(receiveAsset.symbol),
      leadingIconName: AppIcons.swapArrows,
      leadingBackgroundColor: colors.background.neutralSubtleOpacity,
      leadingIconColor: colors.icon.regular,
      amountText: activityAmountTextForFormFactor(amountText),
      amountColor: outgoingAmountColor(colors),
      statusText: '',
      timestampText: dateOnlyTimestamp
          ? _swapActivityChildTimestamp(l10n, item, dateOnly: true)
          : '',
      onTap: receivesZec ? onReceivedLegTap : null,
    ),
    ...returnedRows,
  ];
}

/// Masks after the visible amount is chosen so the mask keeps that leg's own
/// symbol (`*** USDC`), not the ZEC default.
String _swapActivityAmountTextForPrivacy(
  String amountText, {
  required bool privacyModeEnabled,
}) {
  return swapAmountTextForPrivacy(
    amountText,
    privacyModeEnabled: privacyModeEnabled,
    maskLength: _swapActivityAmountPrivacyMaskLength,
  );
}

String _swapActivityAmountText(
  AppLocalizations l10n,
  SwapActivityRowItem item, {
  required bool includeSign,
  required bool privacyModeEnabled,
  bool showsSentAmount = false,
}) {
  // A refund row shows what came back once the provider records it. A row
  // whose unused ZEC sits under it shows what left the wallet, so the two
  // add up to what the swap used.
  final refundedAmount = item.refundedAmountText?.trim();
  final depositedAmount = item.depositedAmountText?.trim();
  final amount =
      item.status == SwapIntentStatus.refunded &&
          _isPositiveSwapAmount(refundedAmount)
      ? refundedAmount!
      : showsSentAmount && _isPositiveSwapAmount(depositedAmount)
      ? depositedAmount!
      : item.sellAmountText;
  if (amount.trim().isEmpty) return '--';
  if (amount == kSwapNotReportedToken) return l10n.swapActivityNotReported;
  final shown = _swapZecActivityText(amount);
  return _swapActivityAmountTextForPrivacy(
    includeSign ? '-$shown' : shown,
    privacyModeEnabled: privacyModeEnabled,
  );
}

String _swapActivityReceiveAmountText(
  AppLocalizations l10n,
  SwapActivityRowItem item, {
  required bool privacyModeEnabled,
}) {
  final amount = item.receiveEstimateText.trim();
  if (amount.isEmpty) return '--';
  if (amount == kSwapNotReportedToken) return l10n.swapActivityNotReported;
  final shown = _swapZecActivityText(amount);
  return _swapActivityAmountTextForPrivacy(
    shown.startsWith('+') ? shown : '+$shown',
    privacyModeEnabled: privacyModeEnabled,
  );
}

String _payActivityAmountText(
  SwapActivityRowItem item, {
  required bool privacyModeEnabled,
}) {
  final depositedAmount = item.depositedAmountText?.trim();
  final hasProviderDepositAmount = _isPositiveSwapAmount(depositedAmount);
  final showsDepositDebit =
      _payActivityRepresentsDepositDebit(item) &&
      (item.status == SwapIntentStatus.failed ||
          item.status == SwapIntentStatus.incompleteDeposit);
  final showsRefundAmount = item.status == SwapIntentStatus.refunded;
  final refundedAmount = item.refundedAmountText?.trim();
  final amount = showsDepositDebit
      ? hasProviderDepositAmount
            ? depositedAmount!
            : item.sellAmountText.trim()
      : showsRefundAmount
      ? (refundedAmount?.isNotEmpty ?? false)
            ? refundedAmount!
            : item.sellAmountText.trim()
      : hasProviderDepositAmount &&
            (item.status == SwapIntentStatus.failed ||
                item.status == SwapIntentStatus.incompleteDeposit)
      ? depositedAmount!
      : item.receiveEstimateText.trim();
  if (amount.isEmpty) return '--';
  final shown = _swapZecActivityText(amount);
  return _swapActivityAmountTextForPrivacy(
    showsDepositDebit && !shown.startsWith('-') ? '-$shown' : shown,
    privacyModeEnabled: privacyModeEnabled,
  );
}

/// Cuts a ZEC amount to the 4 decimals transaction rows show, so a provider's
/// 8-decimal figure doesn't outgrow the row. As on transaction rows, an amount
/// under 0.01 ZEC keeps every digit. Other assets stay as they are.
String _swapZecActivityText(String amountText) {
  final match = _swapZecAmountPattern.firstMatch(amountText.trim());
  if (match == null) return amountText;
  if (RegExp(r'^0+$').hasMatch(match[2]!) && match[3]!.startsWith('00')) {
    return amountText;
  }
  return '${match[1]} ${SwapAsset.zec.symbol}';
}

/// A signed ZEC amount with more than 4 decimals: the amount cut to 4
/// decimals, its whole part, and those 4 decimals.
final _swapZecAmountPattern = RegExp(r'^([+-]?(\d+)\.(\d{4}))\d+ ZEC$');

bool _payActivityRepresentsDepositDebit(SwapActivityRowItem item) {
  return item.hasConfirmedDepositEvidence &&
      (item.depositWalletTxidHex?.trim().isNotEmpty ?? false);
}

bool _isPositiveSwapAmount(String? amountText) {
  if (amountText == null || amountText.isEmpty) return false;
  final numericText = amountText
      .split(RegExp(r'\s+'))
      .first
      .replaceAll(',', '');
  final amount = double.tryParse(numericText);
  return amount != null && amount.isFinite && amount > 0;
}

String _payActivityTitle(AppLocalizations l10n, SwapIntentStatus status) {
  return switch (status) {
    SwapIntentStatus.complete => l10n.activityPayPaid,
    SwapIntentStatus.refunded => l10n.commonPaymentRefunded,
    SwapIntentStatus.failed ||
    SwapIntentStatus.expired => l10n.commonPaymentFailed,
    _ => l10n.commonPaymentInProgress,
  };
}

String _payActivitySubtitle(AppLocalizations l10n, SwapAsset? receiveAsset) {
  final network = receiveAsset?.chainLabel;
  if (network == null || network.isEmpty) {
    return l10n.activityPayFromShielded;
  }
  return l10n.activityPayFromShieldedOnChain(network);
}

String _swapActivityStatusText(
  AppLocalizations l10n,
  SwapIntentStatus status,
  _SwapActivityProgress? progress,
) {
  return switch (status) {
    SwapIntentStatus.awaitingDeposit ||
    SwapIntentStatus.awaitingExternalDeposit =>
      progress?.label(l10n) ?? l10n.commonInProgress,
    SwapIntentStatus.incompleteDeposit => l10n.activityStatusIncompleteDeposit,
    SwapIntentStatus.depositObserved ||
    SwapIntentStatus.processing ||
    SwapIntentStatus.providerStatusUnknown =>
      progress?.label(l10n) ?? l10n.commonInProgress,
    SwapIntentStatus.complete => l10n.commonCompleted,
    SwapIntentStatus.refunded => l10n.commonRefunded,
    SwapIntentStatus.expired => l10n.commonFailed,
    SwapIntentStatus.failed => l10n.commonFailed,
  };
}

/// In progress and completed rows show their timestamp instead of the status.
bool _swapActivityStatusIsRoutine(SwapIntentStatus status) {
  return switch (status) {
    SwapIntentStatus.awaitingDeposit ||
    SwapIntentStatus.awaitingExternalDeposit ||
    SwapIntentStatus.depositObserved ||
    SwapIntentStatus.processing ||
    SwapIntentStatus.providerStatusUnknown ||
    SwapIntentStatus.complete => true,
    SwapIntentStatus.incompleteDeposit ||
    SwapIntentStatus.refunded ||
    SwapIntentStatus.expired ||
    SwapIntentStatus.failed => false,
  };
}

class _SwapActivityProgress {
  const _SwapActivityProgress({
    required this.currentStep,
    required this.totalSteps,
  });

  final int currentStep;
  final int totalSteps;

  double get value => currentStep / totalSteps;

  String label(AppLocalizations l10n) =>
      l10n.activitySwapStep(currentStep, totalSteps);
}

bool _swapActivityFailed(SwapIntentStatus status) {
  return status == SwapIntentStatus.failed ||
      status == SwapIntentStatus.expired;
}

bool _swapActivityReturnsFunds(SwapActivityRowItem item) {
  return item.status == SwapIntentStatus.refunded;
}

/// Whether the swap row represents the outgoing ZEC deposit, so the feed may
/// suppress the duplicate standalone Sent row. Pay rows additionally require
/// confirmed evidence and a matchable txid; provider amount-only recovery must
/// leave the standalone Sent row as the sole signed debit.
bool swapActivityRowAbsorbsDepositLeg(SwapActivityRowItem item) {
  if (item.status == SwapIntentStatus.expired ||
      _swapActivityReturnsFunds(item)) {
    return false;
  }
  final payMode = item.payMode && item.direction == SwapDirection.zecToExternal;
  return !payMode || _payActivityRepresentsDepositDebit(item);
}

/// Swap intents matched against the on-chain transaction list: which
/// standalone tx rows duplicate a swap row, and the matched ZEC payout per
/// intent. Home and the Activity screen share this so both feeds suppress
/// the same rows; Home only consumes the suppression set (its compact rows
/// render no children).
class SwapActivityLegAbsorption {
  const SwapActivityLegAbsorption({
    required this.absorbedTxidHexes,
    required this.receiveTxByIntent,
    this.refundTxByIntent = const {},
  });

  static const empty = SwapActivityLegAbsorption(
    absorbedTxidHexes: <String>{},
    receiveTxByIntent: <String, rust_sync.TransactionInfo>{},
  );

  /// Wallet-order txid hexes whose standalone rows are duplicates of a swap
  /// row (the matched payout or excess refund, or our own ZEC deposit
  /// broadcast).
  final Set<String> absorbedTxidHexes;

  /// Matched ZEC payout per intent id, feeding the tappable 'Received ZEC'
  /// sub row on the Activity screen.
  final Map<String, rust_sync.TransactionInfo> receiveTxByIntent;

  /// The excess refund of each completed ZEC→external swap, by intent id,
  /// feeding its tappable 'Unused ZEC' sub row.
  final Map<String, rust_sync.TransactionInfo> refundTxByIntent;

  bool absorbs(rust_sync.TransactionInfo tx) =>
      absorbedTxidHexes.contains(tx.txidHex.toLowerCase());
}

SwapActivityLegAbsorption matchSwapActivityLegAbsorption({
  required List<SwapActivityRowItem> swapItems,
  required List<rust_sync.TransactionInfo> transactions,
}) {
  if (swapItems.isEmpty || transactions.isEmpty) {
    return SwapActivityLegAbsorption.empty;
  }
  final receiveTxByIntent = <String, rust_sync.TransactionInfo>{};
  final absorbedTxidHexes = <String>{};
  for (final item in swapItems) {
    final receiveHexes = item.receiveWalletTxidHexes.toSet();
    // Only suppress the deposit leg while the swap row carries the signed
    // outgoing amount; refunded/timed-out rows render unsigned, so their
    // standalone Sent row stays visible.
    final depositHex = swapActivityRowAbsorbsDepositLeg(item)
        ? item.depositWalletTxidHex
        : null;
    if (receiveHexes.isEmpty && depositHex == null) continue;
    for (final tx in transactions) {
      final txHex = tx.txidHex.toLowerCase();
      if (receiveHexes.contains(txHex)) {
        // The first match is the payout the sub row shows; only it is hidden.
        if (!receiveTxByIntent.containsKey(item.intentId)) {
          receiveTxByIntent[item.intentId] = tx;
          absorbedTxidHexes.add(txHex);
        }
      } else if (depositHex != null &&
          txHex == depositHex &&
          !tx.expiredUnmined) {
        absorbedTxidHexes.add(txHex);
      }
    }
  }
  final refundTxByIntent = matchSwapRefundLegs(
    swapItems: swapItems,
    transactions: transactions,
  );
  for (final tx in refundTxByIntent.values) {
    absorbedTxidHexes.add(tx.txidHex.toLowerCase());
  }
  return SwapActivityLegAbsorption(
    absorbedTxidHexes: absorbedTxidHexes,
    receiveTxByIntent: receiveTxByIntent,
    refundTxByIntent: refundTxByIntent,
  );
}

/// The wallet's receipt of each completed ZEC→external swap's excess refund,
/// by intent id: the first incoming transaction one of the swap's 1Click hashes
/// names. 1Click's lists give no hash a role, so only an incoming wallet
/// transaction settles which one is the refund.
Map<String, rust_sync.TransactionInfo> matchSwapRefundLegs({
  required List<SwapActivityRowItem> swapItems,
  required List<rust_sync.TransactionInfo> transactions,
}) {
  final refunds = <String, rust_sync.TransactionInfo>{};
  for (final item in swapItems) {
    if (item.status != SwapIntentStatus.complete ||
        item.refundWalletTxidHexes.isEmpty) {
      continue;
    }
    final candidates = item.refundWalletTxidHexes.toSet();
    for (final tx in transactions) {
      if (tx.accountBalanceDelta > 0 &&
          !tx.expiredUnmined &&
          candidates.contains(tx.txidHex.toLowerCase())) {
        refunds[item.intentId] = tx;
        break;
      }
    }
  }
  return refunds;
}

String _swapActivityTitle(AppLocalizations l10n, SwapIntentStatus status) {
  return switch (status) {
    SwapIntentStatus.complete => l10n.activitySwapSwapped,
    SwapIntentStatus.refunded => l10n.commonSwapRefunded,
    SwapIntentStatus.failed ||
    SwapIntentStatus.expired => l10n.commonSwapFailed,
    _ => l10n.activitySwapSwapping,
  };
}

SwapAsset? _swapActivitySellAsset(SwapActivityRowItem item) {
  final direction = item.direction;
  final externalAsset = item.externalAsset;
  if (direction == null || externalAsset == null) return null;
  return direction.fromAsset(externalAsset);
}

SwapAsset? _swapActivityReceiveAsset(SwapActivityRowItem item) {
  final direction = item.direction;
  final externalAsset = item.externalAsset;
  if (direction == null || externalAsset == null) return null;
  return direction.toAsset(externalAsset);
}

String? _swapActivityAssetSubtitle(AppLocalizations l10n, SwapAsset? asset) {
  if (asset == null) return null;
  if (asset.isNativeZec) return '${asset.symbol} ${asset.chainLabel}';
  return l10n.activitySwapAssetOnChain(asset.symbol, asset.chainLabel);
}

String _swapActivityChildTimestamp(
  AppLocalizations l10n,
  SwapActivityRowItem item, {
  bool dateOnly = false,
}) {
  final timestamp =
      item.completedAt ?? item.lastStatusCheckedAt ?? item.updatedAt;
  if (timestamp == null) return '--';
  if (dateOnly) {
    return formatActivityTimestamp(l10n, timestamp, dateOnly: true);
  }
  return _relativeActivityTimestamp(l10n, timestamp) ??
      formatActivityTimestamp(l10n, timestamp);
}

String? _relativeActivityTimestamp(AppLocalizations l10n, DateTime timestamp) {
  final elapsed = DateTime.now().difference(timestamp.toLocal());
  if (elapsed.isNegative) return null;
  if (elapsed.inMinutes < 1) return l10n.commonJustNow;
  if (elapsed.inHours < 1) {
    return l10n.activitySwapMinutesAgo(elapsed.inMinutes);
  }
  return null;
}

_SwapActivityProgress? _swapActivityProgress(SwapActivityRowItem item) {
  const totalSteps = 4;
  // Matches the status page: a claimed deposit alone does not advance.
  final depositSent = item.depositTxHash?.trim().isNotEmpty ?? false;
  return switch (item.status) {
    SwapIntentStatus.awaitingDeposit ||
    SwapIntentStatus.awaitingExternalDeposit => _SwapActivityProgress(
      currentStep: depositSent ? 2 : 1,
      totalSteps: totalSteps,
    ),
    SwapIntentStatus.depositObserved => const _SwapActivityProgress(
      currentStep: 2,
      totalSteps: totalSteps,
    ),
    SwapIntentStatus.processing || SwapIntentStatus.providerStatusUnknown =>
      const _SwapActivityProgress(currentStep: 3, totalSteps: totalSteps),
    SwapIntentStatus.complete => const _SwapActivityProgress(
      currentStep: 4,
      totalSteps: totalSteps,
    ),
    SwapIntentStatus.incompleteDeposit ||
    SwapIntentStatus.refunded ||
    SwapIntentStatus.expired ||
    SwapIntentStatus.failed => null,
  };
}
