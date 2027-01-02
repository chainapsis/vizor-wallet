import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/providers/pq_discovery_provider.dart';
import 'package:zcash_wallet/src/providers/receive_address_provider.dart';

import '../../fakes/fake_pq_discovery_notifier.dart';

/// What Rust would return: the same account, with or without the request for a
/// tag. Each read waits for the test when [hold] is set.
class _Addresses {
  static const scan = 'utest1-scan-form';
  static const pir = 'utest1-pir-form';

  bool hold = false;
  final _waiting = <Completer<void>>[];

  Future<String?> read(
    String account, {
    required bool requestDiscoveryTags,
  }) async {
    if (hold) {
      final turn = Completer<void>();
      _waiting.add(turn);
      await turn.future;
    }
    return requestDiscoveryTags ? pir : scan;
  }

  void release() {
    expect(_waiting, isNotEmpty);
    for (final turn in _waiting) {
      turn.complete();
    }
    _waiting.clear();
  }
}

/// Copy PQ Address on a receive screen, with the real address provider.
/// [pumpReceive] shows the screen of a software account with these overrides,
/// and [screen] finds it.
void registerPqDiscoveryReceiveTests(
  Future<void> Function(WidgetTester, List<Override>) pumpReceive, {
  required Finder screen,
}) {
  const options = ValueKey('receive_options');
  const copyPq = ValueKey('receive_copyPq_button');

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> tap(WidgetTester tester, Key key) async {
    await tester.tap(find.byKey(key));
    await settle(tester);
  }

  Future<List<String>> pump(
    WidgetTester tester,
    _Addresses addresses,
    PqDiscoveryMode mode, {
    bool available = true,
  }) async {
    final copied = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add((call.arguments as Map)['text'] as String);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await pumpReceive(tester, [
      hybridReceiveAddressAvailableProvider.overrideWithValue(available),
      hybridReceiveAddressReaderProvider.overrideWithValue(addresses.read),
      pqDiscoveryProvider.overrideWith(() => FakePqDiscoveryNotifier(mode)),
    ]);
    await settle(tester);
    return copied;
  }

  Future<void> change(WidgetTester tester, PqDiscoveryMode mode) =>
      ProviderScope.containerOf(
        tester.element(screen),
      ).read(pqDiscoveryProvider.notifier).set(mode);

  group('Copy PQ Address', () {
    for (final (mode, form) in [
      (PqDiscoveryMode.scanning, _Addresses.scan),
      (PqDiscoveryMode.pir, _Addresses.pir),
      (PqDiscoveryMode.both, _Addresses.pir),
    ]) {
      testWidgets('gives the form for ${mode.name}', (tester) async {
        final copied = await pump(tester, _Addresses(), mode);
        await tap(tester, options);
        await tap(tester, copyPq);
        expect(copied, [form]);
      });
    }

    testWidgets('is absent in a build without PQ addresses', (tester) async {
      await pump(
        tester,
        _Addresses(),
        PqDiscoveryMode.scanning,
        available: false,
      );
      await tap(tester, options);
      expect(find.byKey(copyPq), findsNothing);
    });

    for (final (from, to, form) in [
      (PqDiscoveryMode.scanning, PqDiscoveryMode.pir, _Addresses.pir),
      (PqDiscoveryMode.pir, PqDiscoveryMode.scanning, _Addresses.scan),
    ]) {
      final direction = '${from.name} to ${to.name}';

      testWidgets('is absent while the address reloads, $direction', (
        tester,
      ) async {
        final addresses = _Addresses();
        final copied = await pump(tester, addresses, from);
        addresses.hold = true;
        await change(tester, to);
        await settle(tester);
        await tap(tester, options);
        expect(find.byKey(copyPq), findsNothing);
        // Close the menu, which shows what there was when it opened.
        await tester.tapAt(const Offset(4, 4));
        await settle(tester);

        addresses.release();
        await settle(tester);
        await tap(tester, options);
        await tap(tester, copyPq);
        expect(copied, [form]);
      });

      for (final reloaded in [false, true]) {
        testWidgets('in a menu from before the change copies no old address, '
            '$direction (reloaded=$reloaded)', (tester) async {
          final addresses = _Addresses();
          final copied = await pump(tester, addresses, from);
          await tap(tester, options);
          expect(find.byKey(copyPq), findsOneWidget);

          addresses.hold = true;
          await change(tester, to);
          await settle(tester);
          if (reloaded) {
            addresses.release();
            await settle(tester);
          }
          // The menu can close, drop the action, or keep it.
          if (find.byKey(copyPq).evaluate().isNotEmpty) {
            await tap(tester, copyPq);
          }
          expect(copied, isNot(contains(isNot(form))));
        });
      }
    }
  });
}
