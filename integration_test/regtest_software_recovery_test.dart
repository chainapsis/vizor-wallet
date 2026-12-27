import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/hw_demo_main.dart' as demo;

import 'support/desktop_regtest_flow.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  recoveryTest((_) => demo.main());
}

void recoveryTest(Future<void> Function(WidgetTester) launch) {
  const driver = String.fromEnvironment('ZCASH_E2E_DRIVER_URL');

  testWidgets('recover pre-NU9 notes from all three pools into Ironwood', (
    tester,
  ) async {
    expect(const String.fromEnvironment('ZCASH_DEFAULT_NETWORK'), 'regtest');
    expect(driver, startsWith('http://127.0.0.1:'));
    await launch(tester);
    Finder byKey(String name) => find.byKey(ValueKey(name));
    Future<void> waitFor(Finder target, String description) async {
      await pumpUntil(
        tester,
        () =>
            target.evaluate().isNotEmpty ||
            byKey('recovery-error').evaluate().isNotEmpty,
        description: description,
        timeout: const Duration(minutes: 10),
      );
      if (byKey('recovery-error').evaluate().isNotEmpty) {
        fail(tester.widget<Text>(byKey('recovery-error')).data!);
      }
    }

    Future<void> tap(String key) async {
      await tester.ensureVisible(byKey(key));
      await tester.pumpAndSettle();
      await tester.tap(byKey(key));
      await tester.pump();
    }

    await waitFor(byKey('recover-Sapling'), 'three funded pools');
    final ids = <String>{};
    for (final pool in ['Sapling', 'Orchard', 'Ironwood']) {
      await tap('recover-$pool');
      await tester.pumpAndSettle();
      expect(find.text('Recover from $pool?'), findsOneWidget);
      await tap('recovery-confirm');
      await waitFor(byKey('txid-$pool'), '$pool proof and submission');
      String status() => tester.widget<Text>(byKey('status-$pool')).data!;
      expect(status(), 'Submitted');
      final id = tester.widget<Text>(byKey('txid-$pool')).data!;
      expect(id, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(ids.add(id), isTrue);
      final block = await ironwoodDriverPost(
        driver,
        '/mine',
        payload: {'pool': pool, 'id': id},
      );
      expect(block['mined'], id);
      await tap('recovery-refresh');
      await pumpUntil(
        tester,
        () =>
            status() == 'Mined' ||
            byKey('recovery-error').evaluate().isNotEmpty,
        description: '$pool receipt after mining',
        timeout: const Duration(minutes: 2),
      );
      expect(status(), 'Mined');
      expect(tester.widget<Text>(byKey('txid-$pool')).data, id);
      expect(byKey('recover-$pool'), findsNothing);
    }
    expect(find.text('Mined'), findsNWidgets(3));
  }, timeout: const Timeout(Duration(minutes: 35)));
}
