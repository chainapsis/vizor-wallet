import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/features/send/services/send_flow.dart';

import '../../fakes/fake_sync_notifier.dart';

class _CatchUpSyncNotifier extends FakeSyncNotifier {
  int waits = 0;

  @override
  Future<void> waitForAuthoritativeSpendable({
    required String accountUuid,
    Duration timeout = const Duration(seconds: 30),
  }) async => waits++;
}

void main() {
  const behind = 'Sync Quantum-Safe funds before sending';

  test('catches up and signs again while the wallet trails the tip', () async {
    final sync = _CatchUpSyncNotifier();
    var attempts = 0;
    final result = await retryWhileQuantumSafeBehindTip(
      syncNotifier: sync,
      accountUuid: 'account',
      attempt: () async {
        if (++attempts < 3) throw Exception(behind);
        return 'txid';
      },
    );
    expect(result, 'txid');
    expect(sync.startSyncs, 2);
    expect(sync.waits, 2);
  });

  test('other errors and an exhausted budget surface unchanged', () async {
    final sync = _CatchUpSyncNotifier();
    await expectLater(
      retryWhileQuantumSafeBehindTip<void>(
        syncNotifier: sync,
        accountUuid: 'account',
        attempt: () async => throw Exception('Insufficient funds'),
      ),
      throwsA(predicate((e) => '$e'.contains('Insufficient funds'))),
    );
    expect(sync.startSyncs, 0);

    var attempts = 0;
    await expectLater(
      retryWhileQuantumSafeBehindTip<void>(
        syncNotifier: sync,
        accountUuid: 'account',
        attempt: () async {
          attempts++;
          throw Exception(behind);
        },
      ),
      throwsA(predicate((e) => '$e'.contains(behind))),
    );
    expect(attempts, 6);
  });
}
