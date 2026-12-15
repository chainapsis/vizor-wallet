import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/zcash/quantum_safe_tip_retry.dart';

void main() {
  test(
    'another block during recovery delays signing until discovery succeeds',
    () async {
      final events = <String>[];
      var synced = false;
      await retryAfterQuantumSafeTipRace<void>(
        () async {
          events.add('validate');
          if (!synced) {
            throw Exception('Sync Quantum-Safe funds before sending');
          }
          events.addAll(['sign', 'broadcast']);
        },
        catchUp: () async {
          if (events.length == 1) {
            events.add('scan');
            throw Exception('chain changed during discovery');
          }
          events.add('refresh');
          synced = true;
        },
      );
      expect(events, [
        'validate',
        'scan',
        'refresh',
        'validate',
        'sign',
        'broadcast',
      ]);
    },
  );

  test('a tip error after Ledger starts cannot replay the payment', () async {
    var started = false;
    var attempts = 0;
    await expectLater(
      retryAfterQuantumSafeTipRace<void>(
        () async {
          attempts++;
          started = true;
          throw Exception('Sync Quantum-Safe funds before sending');
        },
        canRetry: () => !started,
        catchUp: () async => fail('unexpected retry'),
      ),
      throwsException,
    );
    expect(attempts, 1);
  });

  test('recovery races consume the same attempt budget', () async {
    var calls = 0;
    var catchUps = 0;
    await expectLater(
      retryAfterQuantumSafeTipRace<void>(
        () async {
          calls++;
          throw Exception('Sync Post-quantum funds before sending');
        },
        catchUp: () async {
          catchUps++;
          throw Exception('chain changed during discovery');
        },
      ),
      throwsException,
    );
    expect(calls, 1);
    expect(catchUps, 2);
  });

  test('a tip race syncs to the new tip and runs the step again', () async {
    var calls = 0;
    var catchUps = 0;
    final result = await retryAfterQuantumSafeTipRace(() async {
      calls++;
      if (calls == 1) {
        throw Exception('Sync Post-quantum funds before sending');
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
        throw Exception('Not enough Post-quantum or transparent funds');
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
