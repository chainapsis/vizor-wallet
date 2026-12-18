import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/pending_activity_evidence_provider.dart';
import '../../../providers/sync_provider.dart';

enum LedgerPaymentStatus { pending, observed, expired, fundingOnly, refused }

/// Whether the network has a queued payment, so its receipt can turn into
/// success. A signed transaction is in local history before it is submitted, so
/// only a mempool observation of [paymentTxid] or a mined height counts.
/// [activityTxid] names the Activity row with the payment's mined height.
final sendPaymentStatus = Provider.autoDispose
    .family<
      LedgerPaymentStatus,
      ({String account, String? paymentTxid, String? activityTxid})
    >((ref, payment) {
      final (:account, :paymentTxid, :activityTxid) = payment;
      final evidence = ref.watch(pendingActivityEvidenceProvider);
      if (paymentTxid != null &&
          evidence.observedAt.containsKey((
            account,
            activityTxidKey(paymentTxid),
          ))) {
        return LedgerPaymentStatus.observed;
      }
      if (paymentTxid != null) {
        final key = (account, activityTxidKey(paymentTxid));
        switch (evidence.ledgerExpiries[key]) {
          case LedgerPaymentExpiry.expired: return LedgerPaymentStatus.expired;
          case LedgerPaymentExpiry.fundingOnly: return LedgerPaymentStatus.fundingOnly;
          case LedgerPaymentExpiry.refused: return LedgerPaymentStatus.refused;
          case null: break;
        }
      }
      if (activityTxid == null) return LedgerPaymentStatus.pending;
      final row = activityTxidKey(activityTxid);
      final sync = ref.watch(syncProvider).value;
      return sync != null &&
          sync.accountUuid == account &&
          sync.recentTransactions.any(
            (tx) =>
                tx.minedHeight > BigInt.zero &&
                activityTxidKey(tx.txidHex) == row,
          ) ? LedgerPaymentStatus.observed : LedgerPaymentStatus.pending;
    });
