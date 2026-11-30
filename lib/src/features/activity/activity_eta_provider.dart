import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/config/swap_feature_config.dart';
import '../../core/l10n/l10n.dart';
import '../../providers/account_provider.dart';
import '../../providers/block_spacing_provider.dart';
import '../../providers/pending_activity_evidence_provider.dart';
import '../../providers/rpc_endpoint_provider.dart';
import '../../providers/sync_provider.dart';
import '../../providers/sync_failure.dart';
import '../../rust/api/sync.dart' as rust_sync;
import '../swap/providers/swap_activity_store.dart';
import 'gift_card_activity_index.dart';
import 'activity_history_pager.dart';
import 'transaction_completeness.dart';
import '../swap/models/swap_chain_txid.dart';

/// What a pending row says when it has no estimate. The widget maps it to
/// text so the label follows the app language.
enum ActivityPendingFallback {
  waitingForConnection,
  checkingStatus;

  String text(AppLocalizations l10n) => switch (this) {
    waitingForConnection => l10n.activityRowWaitingForConnection,
    checkingStatus => l10n.commonCheckingStatus,
  };
}

/// Stale observations and local recovery do not imply a lost connection.
final activityPendingFallbackLabelProvider = Provider<ActivityPendingFallback>((
  ref,
) {
  final connectionFailed = ref.watch(
    pendingActivityEvidenceProvider.select((s) => s.connectionFailed),
  );
  final failure = ref.watch(syncProvider.select((s) => s.value?.failure?.kind));
  return connectionFailed ||
          failure == SyncFailureKind.network ||
          failure == SyncFailureKind.torUnavailable
      ? ActivityPendingFallback.waitingForConnection
      : ActivityPendingFallback.checkingStatus;
});

/// Identity of the successful sync snapshot against which history was read.
/// A completed sync can recover transaction status even at unchanged heights;
/// a simple history refresh within that snapshot may retain the prior estimate.
(int?, int?, DateTime?) activityHistorySnapshot(SyncState? sync) =>
    (sync?.scannedHeight, sync?.chainTipHeight, sync?.lastSyncCompletedAt);

/// Stable values avoid reloads when resume merely recreates the same list.
String activityHistoryStatusSignature(
  Iterable<rust_sync.TransactionInfo> transactions,
) => transactions
    .map(
      (tx) =>
          '${tx.txidHex}:${tx.minedHeight}:${tx.expiredUnmined}:${tx.txKind}:' // l10n-ignore: signature
          '${tx.displayAmount}:${tx.fundingParentTxid}:'
          '${tx.fundingParentMinedHeight}:${tx.fundingParentExpired}:'
          '${transactionCompletenessSignature(tx)}',
    )
    .join('|');

typedef ActivityEtaClaimHistoryLoader =
    Future<List<rust_sync.TransactionInfo>> Function(
      String accountUuid,
      String network,
      List<String> txids,
    );

final activityEtaClaimHistoryLoaderProvider =
    Provider<ActivityEtaClaimHistoryLoader>(
      (ref) =>
          (accountUuid, network, txids) => loadActivityClaimRows(
            network: network,
            accountUuid: accountUuid,
            txids: txids,
          ),
    );

String _fundingKey(String txid) => 'funding:${activityTxidKey(txid)}';

/// Includes linked legs even when a refunded/expired swap leaves its Sent row
/// visible. Missing classification data withholds numeric estimates below.
/// While swaps are off, their legs are ordinary rows and keep their estimates.
final activityEtaExcludedTxidsProvider = Provider<Set<String>>((ref) {
  if (!ref.watch(swapFeatureEnabledProvider)) return const {};
  final account = ref.watch(accountProvider).value?.activeAccountUuid;
  if (account == null) return const {};
  final records = ref.watch(swapActivityRecordsProvider(account)).value;
  return {
    for (final record in records ?? [])
      for (final hash in [
        record.depositTxHash,
        record.originChainTxHash,
        record.destinationChainTxHash,
      ])
        if (swapChainTxidToWalletTxidHex(hash) case final String txid)
          activityTxidKey(txid),
  };
});

/// Only multi-leg pending claims need history beyond Home's recent ten. This
/// is a shared local DB read, refreshed on wallet/history/lifecycle changes;
/// the ETA clock does not trigger additional reads or network requests.
final activityEtaClaimHistoryProvider =
    FutureProvider<List<rust_sync.TransactionInfo>>((ref) async {
      final account = ref.watch(accountProvider).value?.activeAccountUuid;
      if (account == null) return const [];
      final index = ref.watch(giftCardActivityIndexProvider(account)).value;
      final needsHistory =
          index?.pendingClaims.any(
            (r) =>
                (r.claimTxids
                        ?.split(',')
                        .where((id) => id.trim().isNotEmpty)
                        .length ??
                    0) >
                1,
          ) ??
          false;
      if (!needsHistory) return const [];
      final sync = ref.watch(
        syncProvider.select(
          (s) => (
            s.value?.accountUuid,
            s.value?.isSyncing,
            activityHistorySnapshot(s.value),
            activityHistoryStatusSignature(
              s.value?.recentTransactions ?? const [],
            ),
          ),
        ),
      );
      if (sync.$1 != account || sync.$2 != false) return const [];
      final endpoint = ref.watch(rpcEndpointProvider);
      return ref.watch(activityEtaClaimHistoryLoaderProvider)(
        account,
        endpoint.networkName,
        {
          for (final claim in index!.pendingClaims)
            for (final txid in claim.claimTxids!.split(','))
              if (txid.trim().isNotEmpty) txid.trim(),
        }.toList(),
      );
    });

/// Shared by all four feeds. Keys use canonical local txids; a funding key
/// carries the conservative TEX range and a Gift Card stable ID its group ETA.
final activityEtaLabelsProvider = Provider<Map<String, ActivityEta>>((ref) {
  final evidence = ref.watch(pendingActivityEvidenceProvider);
  final sync = ref.watch(syncProvider).value;
  final account = ref.watch(accountProvider).value?.activeAccountUuid;
  if (account == null ||
      sync == null ||
      sync.accountUuid != account ||
      !sync.hasAccountScopedData ||
      !sync.isSyncComplete ||
      sync.isSyncing ||
      sync.failure != null) {
    return const {};
  }
  final gifts = ref.watch(giftCardActivityIndexProvider(account));
  // While swaps are off no swap is read, so none holds the estimates back.
  final swaps = ref.watch(swapFeatureEnabledProvider)
      ? ref.watch(swapActivityRecordsProvider(account))
      : null;
  if (!gifts.hasValue ||
      gifts.hasError ||
      (swaps != null && (!swaps.hasValue || swaps.hasError))) {
    return const {};
  }
  final excluded = ref.watch(activityEtaExcludedTxidsProvider);
  final blocksPerReferenceBlock = ref
      .watch(blockSpacingProvider)
      .blocksPerReferenceBlock(sync.scannedHeight + 1);
  final labels = <String, ActivityEta>{};
  for (final entry in evidence.observedAt.entries) {
    final id = entry.key.$2;
    if (entry.key.$1 != account || excluded.contains(id)) continue;
    final ordinary = evidence.etaFor(
      account,
      id,
      sync.scannedHeight,
      blocksPerReferenceBlock: blocksPerReferenceBlock,
    );
    final funding = evidence.etaFor(
      account,
      id,
      sync.scannedHeight,
      waitingForFunding: true,
      blocksPerReferenceBlock: blocksPerReferenceBlock,
    );
    if (ordinary != null) labels[id] = ordinary;
    if (funding != null) labels[_fundingKey(id)] = funding;
  }
  final history = ref.watch(activityEtaClaimHistoryProvider);
  final hasVerifiedClaimHistory =
      history.hasValue && !history.isLoading && !history.hasError;
  final transactions = hasVerifiedClaimHistory
      ? history.value!
      : const <rust_sync.TransactionInfo>[];
  for (final claim in gifts.value!.pendingClaims) {
    final ids = claim.claimTxids!
        .split(',')
        .map(activityTxidKey)
        .where((id) => id.isNotEmpty)
        .toSet();
    if (ids.length <= 1 || !hasVerifiedClaimHistory) continue;
    final label = giftCardClaimEta(
      ids: ids,
      transactions: transactions,
      scannedHeight: sync.scannedHeight,
      labels: labels,
    );
    if (label != null) labels['gift-card:${claim.address}'] = label;
  }
  return labels;
});

ActivityEta? activityEtaFor({
  required rust_sync.TransactionInfo transaction,
  required Map<String, ActivityEta> labels,
  GiftCardActivityMetadata? giftCard,
}) {
  if (giftCard != null && giftCard.claimTxids.length > 1) {
    return labels[giftCard.stableId];
  }
  final id = activityTxidKey(transaction.txidHex);
  if (transaction.fundingParentTxid != null) {
    if (transaction.fundingParentExpired != false ||
        transaction.fundingParentMinedHeight == null) {
      return null;
    }
    if (transaction.fundingParentMinedHeight == BigInt.zero) {
      return labels[_fundingKey(id)];
    }
  }
  return labels[id] ?? labels[transaction.txidHex];
}

/// A pending claim's representative row may already be mined. Estimate the
/// entire business operation from all legs; missing or expired legs withhold it.
ActivityEta? giftCardClaimEta({
  required Set<String> ids,
  required Iterable<rust_sync.TransactionInfo> transactions,
  required int scannedHeight,
  required Map<String, ActivityEta> labels,
}) {
  final remaining = <ActivityEta>[];
  for (final rawId in ids) {
    final id = activityTxidKey(rawId);
    final tx = transactions
        .where(
          (tx) =>
              activityTxidKey(tx.txidHex) == id &&
              (tx.txKind == 'received' || tx.txKind == 'receiving'),
        )
        .firstOrNull;
    if (tx?.expiredUnmined == true) return null;
    if (tx != null &&
        tx.minedHeight > BigInt.zero &&
        tx.minedHeight <= BigInt.from(scannedHeight)) {
      continue;
    }
    final label = labels[id];
    if (label == null) return null;
    remaining.add(label);
  }
  if (remaining.isEmpty) return null;
  return remaining.contains(ActivityEta.takingLonger)
      ? ActivityEta.takingLonger
      : remaining.first;
}
