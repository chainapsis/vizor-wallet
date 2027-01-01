import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_max_amount_estimator.dart';

void main() {
  test(
    'findMaxZecAmountByFeeProbe returns the highest sendable amount',
    () async {
      final probes = <BigInt>[];

      final max = await findMaxZecAmountByFeeProbe(
        spendableZatoshi: BigInt.from(100),
        canSend: (amount) async {
          probes.add(amount);
          return amount <= BigInt.from(93);
        },
      );

      expect(max, BigInt.from(93));
      expect(probes, isNotEmpty);
    },
  );

  test(
    'findMaxZecAmountByFeeProbe returns zero without probing empty balance',
    () async {
      var probed = false;

      final max = await findMaxZecAmountByFeeProbe(
        spendableZatoshi: BigInt.zero,
        canSend: (_) async {
          probed = true;
          return true;
        },
      );

      expect(max, BigInt.zero);
      expect(probed, isFalse);
    },
  );

  test('TX_LIMIT_EXCEEDED is not classified as insufficient funds and aborts fee probe', () async {
    const limitError =
        'TX_LIMIT_EXCEEDED:actions_required=80:actions_max=32:'
        'bytes_estimated=255300:bytes_max=240000:consolidatable=true Insufficient room';
    expect(isSwapMaxProbeTooLargeError(Exception(limitError)), isFalse);
    expect(
      isSwapMaxProbeTooLargeError(
        Exception('Propose failed: Insufficient balance (have 1, need 2)'),
      ),
      isTrue,
    );

    var probeCount = 0;
    await expectLater(
      () => findMaxZecAmountByFeeProbe(
        spendableZatoshi: BigInt.from(1000000),
        canSend: (_) async {
          probeCount += 1;
          throw Exception(limitError);
        },
      ),
      throwsA(predicate<Object>((e) => e.toString().contains('TX_LIMIT_EXCEEDED:'))),
    );
    expect(probeCount, 1);
  });

  test('findMaxZecAmountByFeeProbe stays under a limit that combining notes '
      'cannot lift', () async {
    final max = await findMaxZecAmountByFeeProbe(
      spendableZatoshi: BigInt.from(2000000),
      canSend: (amount) async {
        if (amount <= BigInt.from(1259500)) return true;
        final error = Exception(
          'TX_LIMIT_EXCEEDED:actions_required=16:actions_max=15:'
          'bytes_estimated=0:bytes_max=320000:consolidatable=false Too many notes',
        );
        if (isSwapMaxProbeTooLargeError(error)) return false;
        throw error;
      },
    );
    expect(max, BigInt.from(1259500));
  });
}
