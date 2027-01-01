import 'package:flutter/widgets.dart';

import '../../core/formatting/date_format.dart';
import '../../core/formatting/zec_amount.dart';
import '../../core/l10n/l10n.dart';
import '../../core/layout/app_form_factor.dart';
import '../../core/privacy/privacy_mask.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/app_icon.dart';
import '../../core/zcash/spendable_wait.dart'
    show kNoteConsolidationConfirmations;
import 'consolidation_activity.dart';
import '../../providers/pending_activity_evidence_provider.dart'
    show ActivityEta;
import '../../rust/api/sync.dart' as rust_sync;
import 'activity_amount_text.dart';
import 'gift_card_activity_index.dart';
import 'models/activity_row_data.dart';
import 'transaction_completeness.dart';
import 'vault_activity.dart';

const _activityAmountPrivacyMaskLength = 3;

/// Color for the "outgoing"/neutral amount line (sent, swap). Mobile
/// matches the transaction title (`text.accent`) so the amount reads as
/// heavy as the type; desktop keeps the lighter `text.primary`. Failed
/// amounts keep their own color.
Color outgoingAmountColor(AppColors colors) =>
    kAppFormFactor == AppFormFactor.mobile
    ? colors.text.accent
    : colors.text.primary;

/// Color for an inbound amount. Mobile keeps the row to one tone, as the
/// "+" sign already marks money in; desktop keeps the green.
Color inboundAmountColor(AppColors colors) =>
    kAppFormFactor == AppFormFactor.mobile
    ? outgoingAmountColor(colors)
    : colors.text.positiveStrong;

ActivityRowData buildTransactionActivityRow({
  bool homeStyle = false,
  ConsolidationActivity consolidation = const ConsolidationActivity(),
  required BuildContext context,
  required rust_sync.TransactionInfo transaction,
  GiftCardActivityKind? giftCardKind,
  BigInt? giftCardAmountZatoshi,
  int? giftCardBatchCount,
  bool giftCardClaimInFlight = false,
  String? giftCardStableId,
  DateTime? giftCardActivityTimestamp,
  String? giftCardDisplayPool,
  ActivityEta? pendingEta,
  String? pendingFallbackLabel,
  bool showPendingEstimate = true,
  bool privacyModeEnabled = false,
  bool privateQueriesEnabled = false,
  // The list shows one notice for the rows awaiting the private check,
  // checking or stopped (see `privateCheckNotice`).
  bool privateCheckNoticeShown = false,
  bool dateOnlyTimestamp = false,
  VoidCallback? onTap,
}) {
  final colors = context.colors;
  final l10n = context.l10n;
  if (transaction.txKind == 'consolidation' && giftCardKind == null) {
    return _consolidationRow(
      context,
      transaction,
      consolidation,
      privacyModeEnabled: privacyModeEnabled,
      dateOnlyTimestamp: dateOnlyTimestamp,
      onTap: onTap,
    );
  }
  // A visible expired leg does not fail a multi-leg claim still being received.
  final isFailed = transaction.expiredUnmined && !giftCardClaimInFlight;
  final isPending =
      !isFailed &&
      (transaction.minedHeight == BigInt.zero || giftCardClaimInFlight);
  final kind = transaction.txKind;
  final amount = giftCardAmountZatoshi ?? transaction.displayAmount;
  final isReceived = kind == 'received';
  final isReceiving = kind == 'receiving';
  final isSent = kind == 'sent';
  final isShielded = kind == 'shielded';
  final isMigration = kind == 'migration';
  final vault = VaultActivity.forTransaction(transaction);
  final isInbound = isReceived || isReceiving;
  final isPayment = isInbound || isSent;
  final displayPool = giftCardKind == null
      ? transactionActivityPool(transaction)
      : giftCardDisplayPool ?? transactionActivityPool(transaction);
  final signedAmount = isSent ? -amount : amount;
  // A balance movement is shown neutrally, without claiming a payment or
  // a destination pool, even when its exact fee is known.
  final isNetChange =
      giftCardKind == null &&
      giftCardAmountZatoshi == null &&
      transactionFeePresentation(transaction) !=
          TransactionFeePresentation.separate;
  final replacesPool =
      showPendingEstimate &&
      isPending &&
      (isInbound || isSent || isShielded || vault != null);
  final subtitle = replacesPool
      ? pendingEta?.label(l10n) ??
            pendingFallbackLabel ??
            l10n.commonCheckingStatus
      : vault != null
      ? vault.direction(l10n)
      : isMigration
      ? switch (transaction.migrationSourcePool) {
          'sapling' => 'Sapling → Ironwood', // l10n-ignore: product names only
          'old_keys' => '${l10n.keySwitchOldKeys} → ${l10n.keySwitchNewKeys}',
          _ => 'Orchard → Ironwood', // l10n-ignore: product names only
        }
      : isNetChange
      ? null
      : isInbound || isSent
      ? _poolLabel(
          l10n,
          normalizeActivityPool(displayPool),
          ordinary: isPayment,
        )
      : null;

  // Unconfirmed transactions render as in-flight rows: a pulsing loader
  // in the leading slot and a progressive title, per the Content Line
  // pending variant in the design.
  final isInFlight =
      isPending &&
      (isInbound || isSent || isMigration || isShielded || vault != null);

  final showHybrid =
      transaction.hybridEncryption == true &&
      isPayment &&
      giftCardKind == null &&
      !replacesPool &&
      !isNetChange;
  return ActivityRowData(
    stableId: giftCardStableId ?? activityStableTransactionId(transaction),
    title: giftCardKind != null
        ? giftCardActivityTitle(
            l10n,
            giftCardKind,
            isInFlight: isInFlight,
            isFailed: isFailed,
            batchCount: giftCardBatchCount,
          )
        : vault != null
        ? vault.title(l10n, failed: isFailed, pending: isPending)
        : isFailed && (isSent || isMigration)
        ? isMigration
              ? l10n.activityTitleMigrationFailed
              : l10n.commonSendFailed
        : isInFlight
        ? _pendingTxTitle(
            isMigration
                ? migrationText(l10n, transaction).pending
                : isSent
                ? l10n.activityTitleSendingVerb
                : isShielded
                ? l10n.activityTitleShieldingVerb
                : l10n.activityTitleReceivingVerb,
          )
        : isNetChange
        ? l10n.activityReceiptNetChange
        : isMigration
        ? migrationText(l10n, transaction).done
        : _txTitle(l10n, kind),
    leadingIconName: giftCardKind != null && !isInFlight
        ? AppIcons.giftCard
        : _txIcon(kind, isPending: isPending),
    leadingBackgroundColor: colors.background.neutralSubtleOpacity,
    leadingIconColor: colors.icon.regular,
    labelMaxLines: vault == null ? 1 : 2,
    subtitle: subtitle,
    hybridEncryption: showHybrid,
    discoveredByPir:
        showHybrid && isInbound && transaction.discoveredByPir == true,
    subtitleIconName: replacesPool
        ? (pendingEta != null ? AppIcons.time : null)
        : isNetChange || vault != null
        ? null
        : _poolIcon(normalizeActivityPool(displayPool), ordinary: isPayment),
    amountText: activityAmountTextForFormFactor(
      _transactionAmountText(
        amount: amount,
        signedAmount: signedAmount,
        isFailed: isFailed,
        isUnsignedAmount: isShielded || isMigration || vault != null,
        kind: kind,
        privacyModeEnabled: privacyModeEnabled,
      ),
    ),
    amountIconName: isFailed && amount != BigInt.zero
        ? AppIcons.arrowBack
        : null,
    amountIconColor: isFailed ? colors.icon.regular : null,
    amountColor: isFailed
        ? colors.text.accent
        : isInbound
        ? homeStyle
              ? colors.text.positiveStrong
              : inboundAmountColor(colors)
        : outgoingAmountColor(colors),
    amountSubtitle: isFailed && amount != BigInt.zero
        ? l10n.commonRefunded
        : privateQueriesEnabled &&
              transactionActivitySummaryIncomplete(transaction)
        ? switch (entryAwaitsPrivateCheck(transaction)) {
            true when privateCheckNoticeShown => null,
            true => l10n.activityRowCheckingPrivately,
            false => l10n.activityReceiptDetailsIncomplete,
          }
        : null,
    statusText: isFailed
        ? l10n.commonFailed
        : isPending
        ? l10n.commonInProgress
        : l10n.commonCompleted,
    statusIsRoutine: !isFailed,
    statusIconName: isFailed
        ? AppIcons.skull
        : isPending
        ? AppIcons.loader
        : null,
    statusColor: isFailed ? colors.text.destructive : colors.text.secondary,
    timestampText: formatActivityTimestamp(
      l10n,
      giftCardActivityTimestamp ?? _txTimestamp(transaction),
      dateOnly: dateOnlyTimestamp,
    ),
    onTap: onTap,
  );
}

ActivityRowData _consolidationRow(
  BuildContext context,
  rust_sync.TransactionInfo tx,
  ConsolidationActivity evidence, {
  required bool privacyModeEnabled,
  required bool dateOnlyTimestamp,
  VoidCallback? onTap,
}) {
  final l10n = context.l10n;
  final colors = context.colors;
  final failed = tx.expiredUnmined;
  final unmined = tx.minedHeight == BigInt.zero;
  final unknown = !failed && unmined && evidence.unknown;
  final wait = evidence.wait;
  final pending = !failed && (unmined || wait != null);
  final count = tx.consolidationInputCount;
  final title = failed
      ? l10n.sendConsolidateStatusFailed
      : unknown
      ? l10n.activityConsolidationUnknown
      : pending
      ? _pendingTxTitle(l10n.activityTitleConsolidatingVerb)
      : l10n.activityTitleConsolidated;
  final subtitle = failed
      ? null
      : unknown
      ? l10n.activityConsolidationCheck
      : pending
      ? l10n.activityConsolidationConfirmations(
          wait?.confirmations ?? 0,
          wait?.requiredConfirmations ?? kNoteConsolidationConfirmations,
        )
      : count != null && count >= 2 && tx.detailsComplete && !tx.provisional
      ? l10n.activityConsolidationCombined(count)
      : null;
  return ActivityRowData(
    stableId: activityStableTransactionId(tx),
    title: title,
    labelMaxLines: 2,
    subtitle: subtitle,
    leadingIconName: _txIcon(tx.txKind, isPending: pending),
    leadingBackgroundColor: colors.background.neutralSubtleOpacity,
    leadingIconColor: colors.icon.regular,
    amountText: failed
        ? '--'
        : activityAmountTextForFormFactor(
            _transactionAmountText(
              amount: tx.displayAmount,
              signedAmount: tx.displayAmount,
              isFailed: failed,
              isUnsignedAmount: true,
              kind: tx.txKind,
              privacyModeEnabled: privacyModeEnabled,
            ),
          ),
    amountColor: outgoingAmountColor(colors),
    statusText: failed
        ? l10n.commonFailed
        : pending
        ? l10n.commonInProgress
        : l10n.commonCompleted,
    statusIsRoutine: !failed,
    statusIconName: failed
        ? AppIcons.skull
        : pending
        ? AppIcons.loader
        : null,
    statusColor: failed ? colors.text.destructive : colors.text.secondary,
    timestampText: formatActivityTimestamp(
      l10n,
      _txTimestamp(tx),
      dateOnly: dateOnlyTimestamp,
    ),
    onTap: onTap,
  );
}

/// Shared by the activity row and the transaction receipt so a Gift Card
/// keeps one title across both surfaces.
String giftCardActivityTitle(
  AppLocalizations l10n,
  GiftCardActivityKind kind, {
  required bool isInFlight,
  required bool isFailed,
  int? batchCount,
}) {
  if (kind == GiftCardActivityKind.created &&
      batchCount != null &&
      batchCount > 1) {
    if (isFailed) return l10n.activityGiftGroupFailed;
    if (isInFlight) {
      return _pendingTxTitle(l10n.activityGiftCreatingMany(batchCount));
    }
    return l10n.activityGiftCreatedMany(batchCount);
  }
  if (isFailed) {
    return switch (kind) {
      GiftCardActivityKind.created => l10n.activityGiftCreationFailed,
      GiftCardActivityKind.redeemed => l10n.activityGiftRedemptionFailed,
    };
  }
  if (isInFlight) {
    return _pendingTxTitle(switch (kind) {
      GiftCardActivityKind.created => l10n.activityGiftCreating,
      GiftCardActivityKind.redeemed => l10n.activityGiftRedeeming,
    });
  }
  return switch (kind) {
    GiftCardActivityKind.created => l10n.activityGiftCreated,
    GiftCardActivityKind.redeemed => l10n.activityGiftRedeemed,
  };
}

/// Shared by the activity row and the transaction receipts. Memo-only
/// payments carry zero value, so a zero send or receipt shows `0 ZEC`; other
/// kinds keep `--` because their zero means the amount is unknown.
bool transactionShowsZeroAmount(String kind) =>
    kind == 'sent' || kind == 'received' || kind == 'receiving';

/// Pool labels for sends/receipts, including Gift Cards. Migration and
/// sender-source labels retain their own semantics.
String transactionActivityPool(rust_sync.TransactionInfo transaction) {
  final pool = transaction.activityPool ?? transaction.displayPool;
  return normalizeActivityPool(pool);
}

/// Where a migration moved funds from and to, and its title while it is
/// pending, without the ellipsis, and once it is done.
({String from, String to, String pending, String done}) migrationText(
  AppLocalizations l10n,
  rust_sync.TransactionInfo? transaction,
) => switch (transaction?.migrationSourcePool) {
  'old_keys' => (
    from: l10n.keySwitchOldKeys,
    to: l10n.keySwitchNewKeys,
    pending: l10n.keySwitchPending,
    done: l10n.keySwitchDone,
  ),
  final source => (
    from: source == 'sapling'
        ? l10n.activityBalanceSapling
        : l10n.activityBalanceOrchard,
    to: l10n.activityBalanceIronwood,
    pending: l10n.activityTitleMigratingVerb,
    done: l10n.activityTitleMigrated,
  ),
};

String normalizeActivityPool(String pool) =>
    pool == 'ironwood' ? 'shielded' : pool;

String activityStableTransactionId(rust_sync.TransactionInfo transaction) =>
    'tx:${transaction.txidHex}:${_stableTransactionRole(transaction.txKind)}';

String _stableTransactionRole(String kind) {
  return switch (kind) {
    'receiving' => 'received',
    _ => kind,
  };
}

String _transactionAmountText({
  required BigInt amount,
  required BigInt signedAmount,
  required bool isFailed,
  required bool isUnsignedAmount,
  required String kind,
  required bool privacyModeEnabled,
}) {
  if (privacyModeEnabled) {
    return hideAmountIfPrivacyMode(
      '',
      privacyModeEnabled: true,
      maskLength: _activityAmountPrivacyMaskLength,
    );
  }
  if (amount == BigInt.zero) {
    return transactionShowsZeroAmount(kind)
        ? ZecAmount.fromZatoshi(amount).activity.toString()
        : '--';
  }
  if (isFailed || isUnsignedAmount) {
    return ZecAmount.fromZatoshi(amount).activity.toString();
  }
  return ZecAmount.fromZatoshi(signedAmount).signedActivity.toString();
}

/// Desktop keeps the older relative "Today, 13:40" form. Mobile activity
/// sections use absolute "May 29, 13:40" stamps, or date-only section labels.
String formatActivityTimestamp(
  AppLocalizations l10n,
  DateTime? timestamp, {
  bool dateOnly = false,
}) {
  if (timestamp == null) return '--';
  final local = timestamp.toLocal();
  final date = formatMonthDay(local, l10n.localeName);
  if (dateOnly) return date;
  final time =
      '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
  if (kAppFormFactor == AppFormFactor.mobile) return '$date, $time';
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final localDate = DateTime(local.year, local.month, local.day);
  if (localDate == today) return l10n.activityRowToday(time);
  if (localDate == today.subtract(const Duration(days: 1))) {
    return l10n.activityRowYesterday(time);
  }
  return '$date, $time';
}

String _pendingTxTitle(String verb) =>
    kAppFormFactor == AppFormFactor.mobile ? '$verb...' : '$verb ...';

String _txTitle(AppLocalizations l10n, String kind) {
  return switch (kind) {
    'receiving' => l10n.activityTitleReceivingVerb,
    'received' => l10n.commonReceived,
    'sent' => l10n.activityTitleSent,
    'shielded' => l10n.activityTitleShielded,
    _ => l10n.activityTitleTransaction,
  };
}

String _txIcon(String kind, {required bool isPending}) {
  if (isPending) {
    return switch (kind) {
      'receiving' ||
      'received' ||
      'sent' ||
      'migration' ||
      'consolidation' ||
      'vault_deposit' ||
      'vault_withdrawal' ||
      'shielded' => AppIcons.loader,
      _ => AppIcons.history,
    };
  }
  return activityKindIconName(kind);
}

/// The icon of a transaction type (`txKind`), as its activity row shows it
/// once settled; the transaction record's hero uses the same one.
String activityKindIconName(String kind) => switch (kind) {
  'receiving' || 'received' => AppIcons.arrowDownCircle,
  'sent' => AppIcons.plane,
  'shielded' => AppIcons.shieldKeyhole,
  'migration' => AppIcons.migrationFast,
  'consolidation' => AppIcons.consolidation,
  'vault_deposit' || 'vault_withdrawal' => AppIcons.postQuantum,
  _ => AppIcons.history,
};

String? _poolLabel(
  AppLocalizations l10n,
  String pool, {
  bool ordinary = false,
}) {
  return switch (pool) {
    'quantum_safe' => l10n.poolQuantumSafe,
    'transparent' => l10n.poolTransparent,
    'shielded' => l10n.poolShielded,
    'orchard' when ordinary => 'Orchard', // l10n-ignore: product name
    'sapling' when ordinary => 'Sapling', // l10n-ignore: product name
    'ironwood' => 'Ironwood', // l10n-ignore: product name
    'mixed' => l10n.activityPoolMixed,
    _ => null,
  };
}

String? _poolIcon(String pool, {bool ordinary = false}) {
  return switch (pool) {
    'quantum_safe' => AppIcons.postQuantum,
    'transparent' => AppIcons.transparentBalance,
    'shielded' => AppIcons.shieldKeyhole,
    'orchard' || 'sapling' when ordinary => AppIcons.shieldKeyhole,
    'ironwood' => AppIcons.shieldKeyhole,
    _ => null,
  };
}

DateTime? _txTimestamp(rust_sync.TransactionInfo tx) {
  final seconds = tx.blockTime > BigInt.zero ? tx.blockTime : tx.createdTime;
  if (seconds <= BigInt.zero) return null;
  return DateTime.fromMillisecondsSinceEpoch(seconds.toInt() * 1000);
}
