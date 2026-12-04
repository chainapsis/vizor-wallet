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
