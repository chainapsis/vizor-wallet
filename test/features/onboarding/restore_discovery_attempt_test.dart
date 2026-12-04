import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/features/onboarding/import/restore_discovery_attempt.dart';
import 'package:zcash_wallet/src/rust/api/restore.dart';

void main() {
  test(
    'an inner endpoint timeout is Connection until the attempt budget expires',
    () async {
      var releases = 0;
      final attempt = RestoreDiscoveryAttempt.withToken(
        BigInt.one,
        const Duration(seconds: 1),
        (_) => releases++,
      );
      await expectLater(
        attempt.run<void>(() => throw TimeoutException('inner probe budget')),
        throwsA(
          isA<RestoreDiscoveryException>().having(
            (e) => e.failure,
            'failure',
            RestoreDiscoveryFailure.connection,
          ),
        ),
      );
      expect(releases, 0);
      attempt.check();
      attempt.close();
    },
  );
  test(
    'endpoint preparation consumes the same budget as native discovery',
    () async {
      var releases = 0;
      final attempt = RestoreDiscoveryAttempt.withToken(
        BigInt.one,
        const Duration(milliseconds: 25),
        (_) => releases++,
      );
      await expectLater(
        attempt.run(() => Completer<void>().future),
        throwsA(
          isA<RestoreDiscoveryException>().having(
            (e) => e.failure,
            'failure',
            RestoreDiscoveryFailure.timedOut,
          ),
        ),
      );
      expect(releases, 1);
      expect(attempt.check, throwsA(isA<RestoreDiscoveryException>()));
    },
  );
  test('a native lookup that extends the deadline is not timed out', () async {
    var releases = 0;
    var nativeRemaining = const Duration(milliseconds: 20);
    final attempt = RestoreDiscoveryAttempt.withToken(
      BigInt.one,
      const Duration(milliseconds: 20),
      (_) => releases++,
      status: (_) => RestoreDiscoveryStatus(
        remainingMs: BigInt.from(nativeRemaining.inMilliseconds),
        primaryAccountAlreadyExists: false,
      ),
    );
    // The lookup starts inside the short budget and outlives it.
    final value = await attempt.run(() async {
      nativeRemaining = const Duration(seconds: 5);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      return 7;
    });
    expect(value, 7);
    // The check after the native call returns is not a timeout either.
    attempt.check();
    expect(attempt.primaryAccountAlreadyExists, isFalse);
    expect(releases, 0);
    attempt.close();
    expect(attempt.primaryAccountAlreadyExists, isNull);
  });
  test('an extended attempt still times out and still cancels', () async {
    var nativeRemaining = const Duration(milliseconds: 60);
    RestoreDiscoveryAttempt make() => RestoreDiscoveryAttempt.withToken(
      BigInt.one,
      const Duration(milliseconds: 10),
      (_) {},
      status: (_) => RestoreDiscoveryStatus(
        remainingMs: BigInt.from(nativeRemaining.inMilliseconds),
      ),
    );
    final timedOut = make();
    final clock = Stopwatch()..start();
    final waiting = expectLater(
      timedOut.run(() => Completer<void>().future),
      throwsA(
        isA<RestoreDiscoveryException>().having(
          (e) => e.failure,
          'failure',
          RestoreDiscoveryFailure.timedOut,
        ),
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 40));
    nativeRemaining = Duration.zero;
    await waiting;
    expect(clock.elapsedMilliseconds, greaterThanOrEqualTo(40));

    nativeRemaining = const Duration(seconds: 5);
    final cancelled = make();
    final pending = cancelled.run(() => Completer<void>().future);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    cancelled.cancel();
    await expectLater(
      pending,
      throwsA(
        isA<RestoreDiscoveryException>().having(
          (e) => e.failure,
          'failure',
          RestoreDiscoveryFailure.cancelled,
        ),
      ),
    );
  });
  test(
    'a timeout says whether the wallet already holds the first account',
    () async {
      final attempt = RestoreDiscoveryAttempt.withToken(
        BigInt.one,
        const Duration(milliseconds: 20),
        (_) {},
        status: (_) => RestoreDiscoveryStatus(
          remainingMs: BigInt.zero,
          primaryAccountAlreadyExists: true,
        ),
      );
      await expectLater(
        attempt.run(() => Completer<void>().future),
        throwsA(
          isA<RestoreDiscoveryException>()
              .having(
                (e) => e.failure,
                'failure',
                RestoreDiscoveryFailure.timedOut,
              )
              .having(
                (e) => e.primaryAccountAlreadyExists,
                'primaryAccountAlreadyExists',
                isTrue,
              ),
        ),
      );
    },
  );
  test('back cancellation promptly returns and releases once', () async {
    var releases = 0;
    final attempt = RestoreDiscoveryAttempt.withToken(
      BigInt.one,
      const Duration(seconds: 30),
      (_) => releases++,
    );
    final pending = attempt.run(() => Completer<void>().future);
    attempt.cancel();
    await expectLater(
      pending,
      throwsA(
        isA<RestoreDiscoveryException>().having(
          (e) => e.failure,
          'failure',
          RestoreDiscoveryFailure.cancelled,
        ),
      ),
    );
    attempt.close();
    expect(releases, 1);
  });
}
