import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/zcash/spendable_wait.dart';
import '../../providers/account_provider.dart';
import '../../providers/pending_activity_evidence_provider.dart';
import '../../providers/spendable_wait_provider.dart';
import '../../rust/api/sync.dart' as rust_sync;

/// A mined consolidation can still be waiting for its change to mature.
/// An unmined record alone says nothing about whether submission succeeded.
class ConsolidationActivity {
  const ConsolidationActivity({this.wait, this.unknown = false});

  final ReceivedSpendableWait? wait;
  final bool unknown;

  static ConsolidationActivity watch(
    WidgetRef ref,
    rust_sync.TransactionInfo tx,
  ) {
    if (tx.txKind != 'consolidation' || tx.expiredUnmined) {
      return const ConsolidationActivity();
    }
    if (tx.minedHeight != BigInt.zero) {
      return ConsolidationActivity(
        wait: ref.watch(
          activeConsolidationWaitsProvider.select((waits) => waits[tx.txidHex]),
        ),
      );
    }
    final account = ref.watch(
      accountProvider.select((s) => s.value?.activeAccountUuid),
    );
    final id = activityTxidKey(tx.txidHex);
    return ConsolidationActivity(
      unknown: ref.watch(
        pendingActivityEvidenceProvider.select(
          (s) => s.uncertainSubmissions.contains((account, id)),
        ),
      ),
    );
  }
}
