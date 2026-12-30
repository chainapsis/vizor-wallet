import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/features/migration/models/pool_crossing.dart';
import 'package:zcash_wallet/src/features/migration/providers/note_recovery_provider.dart';

class _Recovery extends NoteRecovery {
  final downloads = <PoolCrossing, StreamController<int>>{};
  int starts = 0;
  int cancellations = 0;

  @override
  Future<String> walletPath() async => 'test';

  @override
  Stream<int> download(PoolCrossing crossing, String path) {
    starts++;
    final controller = StreamController<int>();
    downloads[crossing] = controller;
    return controller.stream;
  }

  @override
  void cancelDownloads() {
    cancellations++;
    for (final controller in downloads.values) {
      unawaited(controller.close());
    }
  }
}

void main() {
  const orchard = PoolCrossing.orchardToNewKeys;
  const ironwood = PoolCrossing.ironwoodToNewKeys;
  const sapling = PoolCrossing.saplingToIronwood;
  late ProviderContainer container;
  late _Recovery jobs;
  setUp(() {
    jobs = _Recovery();
    container = ProviderContainer(
      overrides: [noteRecoveryProvider.overrideWith(() => jobs)],
    );
    addTearDown(container.dispose);
    container.read(noteRecoveryProvider);
  });

  test('stopping before a path is resolved starts no native work', () async {
    jobs.afterScan();
    await jobs.stop();
    expect(jobs.starts, 0);
    expect(jobs.cancellations, 0);
    expect(container.read(noteRecoveryProvider), isEmpty);
  });

  test('a first scan waits, a later scan can start on a receipt', () {
    bool ready(bool done, bool previous, bool receipt) => shouldPrepareNotes(
      completed: done,
      startedFromCompletedSync: previous,
      hasNewTx: receipt,
    );
    expect(ready(false, false, true), isFalse);
    expect(ready(true, false, false), isTrue);
    expect(ready(false, true, false), isFalse);
    expect(ready(false, true, true), isTrue);
  });

  test('a review joins its pool and does not wait for the other', () async {
    jobs.afterScan();
    await container.pump();
    final review = jobs.prepare(orchard);
    expect(jobs.prepare(orchard), same(review));
    jobs.downloads[orchard]!.add(500);
    await container.pump();
    expect(container.read(noteRecoveryProvider)[orchard], 500);
    await jobs.downloads[orchard]!.close();
    await review;
    expect(jobs.starts, 3);
    expect(container.read(noteRecoveryProvider), {sapling: 0, ironwood: 0});
    await jobs.stop();
  });

  test('new scans during a download coalesce into one recheck', () async {
    final review = jobs.prepare(sapling);
    await container.pump();
    jobs.afterScan();
    jobs.afterScan();
    await jobs.downloads[sapling]!.close();
    await container.pump();
    expect(jobs.starts, 4);
    await jobs.downloads[sapling]!.close();
    await review;
    await jobs.stop();
  });

  test(
    'a failed background job can retry, and cancellation drains it',
    () async {
      jobs.afterScan();
      await container.pump();
      jobs.downloads[orchard]!.addError(StateError('offline'));
      await container.pump();
      final retry = expectLater(
        jobs.prepare(orchard),
        throwsA(isA<NoteRecoveryUnavailable>()),
      );
      await container.pump();
      expect(jobs.starts, 4);
      await jobs.stop();
      await retry;
      expect(container.read(noteRecoveryProvider), isEmpty);
    },
  );
}
