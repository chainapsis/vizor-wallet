import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/pending_activity_evidence_provider.dart';
import '../../../providers/sync_provider.dart';

/// Whether the network has a queued payment, so its receipt can turn into
/// success. A signed transaction is in local history before it is submitted, so
/// only a mempool observation of [paymentTxid] or a mined height counts.
/// [activityTxid] names the Activity row with the payment's mined height.
final sendPaymentObserved = Provider.autoDispose
    .family<
      bool,
      ({String account, String? paymentTxid, String? activityTxid})
    >((ref, payment) {
      final (:account, :paymentTxid, :activityTxid) = payment;
      final evidence = ref.watch(pendingActivityEvidenceProvider);
      if (paymentTxid != null &&
          evidence.observedAt.containsKey((
            account,
            activityTxidKey(paymentTxid),
          ))) {
        return true;
      }
      if (activityTxid == null) return false;
      final row = activityTxidKey(activityTxid);
      final sync = ref.watch(syncProvider).value;
      return sync != null &&
          sync.accountUuid == account &&
          sync.recentTransactions.any(
            (tx) =>
                tx.minedHeight > BigInt.zero &&
                activityTxidKey(tx.txidHex) == row,
          );
    });
