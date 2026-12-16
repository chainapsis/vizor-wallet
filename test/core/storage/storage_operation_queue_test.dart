import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/storage/storage_operation_queue.dart';

void main() {
  test(
    'errors release one slot while the next operation remains pending',
    () async {
      final queue = StorageOperationQueue();
      expect(queue.pendingCompletion, isNull);
      final first = Completer<void>();
      final secondStarted = Completer<void>();
      final second = Completer<int>();
      final result = queue.run(() => first.future);
      final firstDone = queue.pendingCompletion!;
      final next = queue.run(() {
        secondStarted.complete();
        return second.future;
      });
      final allDone = queue.pendingCompletion!;
      expect(firstDone, isNot(same(allDone)));
      final failure = expectLater(result, throwsStateError);
      await Future<void>.delayed(Duration.zero);
      expect(secondStarted.isCompleted, isFalse);
      first.completeError(StateError('failed write'));
      await failure;
      await firstDone;
      await secondStarted.future;
      expect(queue.pendingCompletion, same(allDone));
      second.complete(37);
      await allDone;
      expect(await next, 37);
      expect(queue.pendingCompletion, isNull);
    },
  );

  test('a synchronous error cannot block the next operation', () async {
    final queue = StorageOperationQueue();
    final failed = queue.run<void>(() => throw StateError('synchronous'));
    final next = queue.run(() async => true);
    await expectLater(failed, throwsStateError);
    expect(await next, isTrue);
    expect(queue.pendingCompletion, isNull);
  });
}
