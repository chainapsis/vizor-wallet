import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/pending_activity_evidence_provider.dart';
import '../../../providers/sync_provider.dart';

enum SendPaymentStatus {
  pending,
  observed,
  expired,
  fundingOnly,
  refused,
  expiredUnmined,
}

/// A local transaction can exist before submission. Only observing the
/// recipient payment or mining it completes a pending receipt. A Vault TEX
/// payment reports its mined height on the funding transaction's Activity row.
final sendPaymentStatus = Provider.autoDispose
    .family<
      SendPaymentStatus,
      ({String account, String? paymentTxid, String? activityTxid, bool ledger})
    >((ref, payment) {
      final (:account, :paymentTxid, :activityTxid, :ledger) = payment;
      final evidence = ref.watch(pendingActivityEvidenceProvider);
      final key = paymentTxid == null
          ? null
          : (account, activityTxidKey(paymentTxid));
      if (key != null && evidence.observedAt.containsKey(key)) {
        return SendPaymentStatus.observed;
      }

      final sync = ref.watch(syncProvider).value;
      if (activityTxid != null && sync != null && sync.accountUuid == account) {
        final row = activityTxidKey(activityTxid);
        for (final tx in sync.recentTransactions) {
          if (activityTxidKey(tx.txidHex) != row) continue;
          if (tx.minedHeight > BigInt.zero) return SendPaymentStatus.observed;
          // Recovery can hand an uncertain send to wallet history before expiry.
          // Never infer recipient expiry from a separate funding transaction.
          if (ledger && key?.$2 == row && tx.expiredUnmined) {
            return SendPaymentStatus.expiredUnmined;
          }
        }
      }
      return switch (evidence.ledgerExpiries[key]) {
        LedgerPaymentExpiry.refused => SendPaymentStatus.refused,
        LedgerPaymentExpiry.expired => SendPaymentStatus.expired,
        LedgerPaymentExpiry.fundingOnly => SendPaymentStatus.fundingOnly,
        null => SendPaymentStatus.pending,
      };
    });
