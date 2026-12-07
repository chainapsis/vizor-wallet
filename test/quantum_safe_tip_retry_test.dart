import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/zcash/quantum_safe_tip_retry.dart';

void main() {
  test('a tip race syncs to the new tip and runs the step again', () async {
    var calls = 0;
    var catchUps = 0;
    final result = await retryAfterQuantumSafeTipRace(() async {
      calls++;
      if (calls == 1) {
        throw Exception('Sync Quantum-Safe funds before sending');
      }
      return 'sent';
    }, catchUp: () async => catchUps++);
    expect(result, 'sent');
    expect(calls, 2);
    expect(catchUps, 1);
  });

  test('discovery tip races from wallet-libraries are retried', () {
    // As the bridge reports them after a block lands mid-discovery.
    for (final message in [
      'Data DB is corrupted: wallet scan changed during discovery',
      'chain changed during discovery',
      'wallet and index disagree on the current block',
      'chain changed during receiver history read',
      'the chain or the wallet changed during the operation',
    ]) {
      expect(isQuantumSafeTipRace(Exception(message)), isTrue, reason: message);
    }
    expect(
      isQuantumSafeTipRace(Exception('Data DB is corrupted: bad note')),
      isFalse,
    );
  });

  test('other errors and the last attempt are not retried', () async {
    var calls = 0;
    await expectLater(
      retryAfterQuantumSafeTipRace<void>(() async {
        calls++;
        throw Exception('Not enough Quantum-Safe or transparent funds');
      }, catchUp: () async {}),
      throwsException,
    );
    expect(calls, 1);

    calls = 0;
    await expectLater(
      retryAfterQuantumSafeTipRace<void>(() async {
        calls++;
        throw Exception('wallet and address index are at different tips');
      }, catchUp: () async {}),
      throwsException,
    );
    expect(calls, 3);
  });

  test('a throwing beforeRetry stops the retry', () async {
    var calls = 0;
    await expectLater(
      retryAfterQuantumSafeTipRace<void>(
        () async {
          calls++;
          throw Exception('wallet and address index are at different tips');
        },
        catchUp: () async {},
        beforeRetry: () async => throw StateError('send abandoned'),
      ),
      throwsStateError,
    );
    expect(calls, 1);
  });
}
