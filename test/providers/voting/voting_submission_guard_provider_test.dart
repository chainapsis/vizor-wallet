import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/providers/voting/voting_submission_guard_provider.dart';

void main() {
  test(
    'each matching submission retains once and closes before unblocking',
    () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final guards = container.read(votingSubmissionGuardProvider.notifier);
      final events = <String>[];
      void retain() => guards.retainDatabase(
        accountUuid: 'a',
        roundId: 'r',
        retain: () {
          events.add('open');
          return () => events.add('close');
        },
      );

      retain();
      final otherAccount = guards.acquire(accountUuid: 'b', roundId: 'r');
      final otherRound = guards.acquire(accountUuid: 'a', roundId: 's');
      retain();
      expect(events, isEmpty);
      final first = guards.acquire(accountUuid: 'a', roundId: 'r');
      retain();
      retain();
      expect(events, ['open']);
      final second = guards.acquire(accountUuid: 'a', roundId: 'r');
      retain();
      expect(events, ['open', 'open']);
      guards.release(otherAccount);
      guards.release(otherRound);
      guards.release(first);
      guards.release(first);
      expect(events, ['open', 'open', 'close']);
      expect(
        guards.throwIfActive,
        throwsA(isA<VotingSubmissionInProgressException>()),
      );
      container.listen(votingSubmissionGuardProvider, (_, active) {
        if (active.isEmpty) events.add('unblocked');
      });
      guards.release(second);
      expect(events, ['open', 'open', 'close', 'close', 'unblocked']);
      guards.throwIfActive();
    },
  );

  test(
    'a failed retain can be retried and disposal closes only outstanding references',
    () {
      final container = ProviderContainer();
      final guards = container.read(votingSubmissionGuardProvider.notifier);
      final first = guards.acquire(accountUuid: 'a', roundId: 'r');
      guards.retainDatabase(
        accountUuid: 'a',
        roundId: 'r',
        retain: () => throw StateError('retain failed'),
      );
      var closed = 0;
      void retain() => guards.retainDatabase(
        accountUuid: 'a',
        roundId: 'r',
        retain: () => () {
          closed++;
        },
      );
      retain();
      guards.release(first);
      expect(closed, 1);
      guards.acquire(accountUuid: 'a', roundId: 'r');
      retain();
      container.dispose();
      expect(closed, 2);
    },
  );

  test('a throwing release cannot strand a guard or skip later cleanup', () {
    final container = ProviderContainer();
    final guards = container.read(votingSubmissionGuardProvider.notifier);
    int attempts = 0;
    VotingSubmissionGuard failing() {
      final guard = guards.acquire(accountUuid: 'a', roundId: 'r');
      guards.retainDatabase(
        accountUuid: 'a',
        roundId: 'r',
        retain: () => () {
          attempts++;
          throw StateError('dispose failed');
        },
      );
      return guard;
    }

    final first = failing();
    guards.release(first);
    guards.release(first);
    guards.throwIfActive();
    expect(attempts, 1);
    failing();
    guards.acquire(accountUuid: 'a', roundId: 'r');
    guards.retainDatabase(
      accountUuid: 'a',
      roundId: 'r',
      retain: () => () {
        attempts++;
      },
    );
    container.dispose();
    expect(attempts, 3);
  });
}
