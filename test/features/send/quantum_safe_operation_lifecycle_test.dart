import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/features/send/services/quantum_safe_operation_lifecycle.dart';

void main() {
  test('deletion drains accepted work and blocks new discovery', () async {
    final lifecycle = QuantumSafeOperationLifecycle();
    final release = Completer<void>();
    final work = lifecycle.run(() => release.future);
    var drained = false;
    final drain = lifecycle.quiesceAndDrain().then((_) => drained = true);
    await Future<void>.value();
    expect(drained, isFalse);
    await expectLater(lifecycle.run(() async {}), throwsStateError);
    release.complete();
    await work;
    await drain;
    expect(drained, isTrue);
    lifecycle.resume();
    expect(await lifecycle.run(() async => 7), 7);
  });

  test('failed work still releases its destructive-operation lease', () async {
    final lifecycle = QuantumSafeOperationLifecycle();
    await expectLater(
      lifecycle.run(() async => throw StateError('failed discovery')),
      throwsStateError,
    );
    await lifecycle.quiesceAndDrain();
    lifecycle.resume();
    expect(await lifecycle.run(() async => true), isTrue);
  });

  test('a drain inside another stop does not let discovery resume', () async {
    final pauses = <bool>[];
    final lifecycle = QuantumSafeOperationLifecycle(pauseDiscovery: pauses.add);
    lifecycle.stopDiscovery();
    final release = Completer<void>();
    final work = lifecycle.run(() => release.future);
    final drain = lifecycle.quiesceAndDrain();
    release.complete();
    await Future.wait([work, drain]);
    lifecycle.resume();
    expect(pauses, [true]);
    lifecycle.allowDiscovery();
    expect(pauses, [true, false]);
  });
}
