import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../integration_test/support/regtest_rpc_client.dart';
import '../../integration_test/support/transparent_deposit_flow.dart';

const _expected = 'Transparent: 0.75 TAZ';

class _Driver extends RegtestRpcClient {
  _Driver(this.onBlock);

  final Future<void> Function() onBlock;

  @override
  Future<void> mine(int blocks) async {
    if (blocks != 1) throw StateError('Expected one block, got $blocks.');
    await onBlock();
  }

  @override
  Future<Map<String, Object?>> postDriver(
    String path,
    Map<String, Object?> payload, {
    Duration timeout = const Duration(minutes: 2),
  }) async {
    expect(path, '/mine');
    expect(payload, {'blocks': 1});
    await onBlock();
    return {'ok': true};
  }
}

Future<void> _showBalance(WidgetTester tester, String value) =>
    tester.pumpWidget(
      Text(
        value,
        key: const ValueKey('home_transparent_balance_text'),
        textDirection: TextDirection.ltr,
      ),
    );

void main() {
  testWidgets('a visible TEX refund needs no mining or delay', (tester) async {
    await waitForTexReturnedFunds(
      tester,
      rpc: _Driver(() async => fail('unexpected mining')),
      canShield: () async => true,
    );
  });

  testWidgets('TEX checks again at 500 ms and stops as soon as ready', (
    tester,
  ) async {
    var blocks = 0;
    var checks = 0;
    final wait = waitForTexReturnedFunds(
      tester,
      rpc: _Driver(() async {
        blocks++;
      }),
      canShield: () async => ++checks == 2,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 499));
    expect(checks, 1);
    expect(blocks, 1);
    await tester.pump(const Duration(milliseconds: 1));
    await wait;
    expect(checks, 2);
    expect(blocks, 1);
  });

  testWidgets(
    'TEX mines at most once per 12 seconds and checks the final block',
    (tester) async {
      final clock = tester.binding.clock.stopwatch()..start();
      final times = <Duration>[];
      final wait = waitForTexReturnedFunds(
        tester,
        rpc: _Driver(() async => times.add(clock.elapsed)),
        canShield: () async => times.length == 12,
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 12 * 11, milliseconds: 500));
      await wait;
      expect(times, List.generate(12, (i) => Duration(seconds: 12 * i)));
    },
  );

  testWidgets('a missing TEX refund fails without mining a thirteenth block', (
    tester,
  ) async {
    var blocks = 0;
    final check = expectLater(
      waitForTexReturnedFunds(
        tester,
        rpc: _Driver(() async {
          blocks++;
        }),
        canShield: () async => false,
      ),
      throwsA(isA<TestFailure>()),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 144));
    await check;
    expect(blocks, 12);
  });

  testWidgets('an already visible deposit needs no block or delay', (
    tester,
  ) async {
    await _showBalance(tester, _expected);
    final start = tester.binding.clock.now();
    await waitForConfirmedTransparentBalance(
      tester,
      rpc: _Driver(() async => fail('unexpected mining')),
      expected: _expected,
      timeout: const Duration(minutes: 5),
    );
    expect(tester.binding.clock.now(), start);
  });

  testWidgets('a normal poll can find the deposit before the first block', (
    tester,
  ) async {
    final balance = ValueNotifier('Transparent: 0 TAZ');
    addTearDown(balance.dispose);
    await tester.pumpWidget(
      ValueListenableBuilder<String>(
        valueListenable: balance,
        builder: (_, amount, _) => Text(
          amount,
          key: const ValueKey('home_transparent_balance_text'),
          textDirection: TextDirection.ltr,
        ),
      ),
    );
    final elapsed = tester.binding.clock.stopwatch()..start();
    final update = Future<void>.delayed(const Duration(seconds: 10), () {
      balance.value = _expected;
    });
    await waitForConfirmedTransparentBalance(
      tester,
      rpc: _Driver(() async => fail('unexpected mining')),
      expected: _expected,
      timeout: const Duration(minutes: 5),
    );
    await update;
    expect(elapsed.elapsed, const Duration(seconds: 10));
  });

  testWidgets('mines one block per interval until the exact deposit appears', (
    tester,
  ) async {
    await _showBalance(tester, 'Transparent: 0 TAZ');
    final elapsed = tester.binding.clock.stopwatch()..start();
    final times = <Duration>[];
    final driver = _Driver(() async {
      times.add(elapsed.elapsed);
      // Slow lightwalletd catch-up must not cause overlapping requests.
      await tester.pump(const Duration(seconds: 30));
      if (times.length == 2) await _showBalance(tester, _expected);
    });
    await waitForConfirmedTransparentBalance(
      tester,
      rpc: driver,
      expected: _expected,
      timeout: const Duration(minutes: 5),
    );
    await tester.pump(const Duration(minutes: 1));
    expect(times, const [Duration(seconds: 25), Duration(seconds: 80)]);
  });

  testWidgets('a new block does not reset the balance deadline', (
    tester,
  ) async {
    var mined = 0;
    await expectLater(
      () => waitForConfirmedTransparentBalance(
        tester,
        rpc: _Driver(() async {
          mined++;
        }),
        expected: _expected,
        timeout: const Duration(seconds: 50),
      ),
      throwsA(
        isA<TestFailure>().having(
          (error) => error.message,
          'message',
          contains(_expected),
        ),
      ),
    );
    expect(mined, 1);
  });

  testWidgets('a mining error fails the wait immediately', (tester) async {
    final failure = StateError('lightwalletd did not catch up');
    await expectLater(
      () => waitForConfirmedTransparentBalance(
        tester,
        rpc: _Driver(() async => throw failure),
        expected: _expected,
        timeout: const Duration(minutes: 5),
      ),
      throwsA(same(failure)),
    );
  });
}
