import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zcash_wallet/hw_demo_main.dart' as demo;

import 'support/desktop_regtest_flow.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  pqShieldedTest((_) => demo.main());
}

void pqShieldedTest(Future<void> Function(WidgetTester) launch) {
  const driver = String.fromEnvironment('ZCASH_E2E_DRIVER_URL');

  testWidgets(
    'withdraw, switch keys and move PQ transparent funds into and out of Ironwood',
    (tester) async {
      expect(const String.fromEnvironment('ZCASH_DEFAULT_NETWORK'), 'regtest');
      expect(driver, startsWith('http://127.0.0.1:'));
      await launch(tester);
      Finder byKey(String name) => find.byKey(ValueKey(name));
      Future<void> waitFor(Finder target, String description) async {
        await pumpUntil(
          tester,
          () =>
              target.evaluate().isNotEmpty ||
              byKey('pq-shielded-error').evaluate().isNotEmpty,
          description: description,
          timeout: const Duration(minutes: 10),
        );
        if (byKey('pq-shielded-error').evaluate().isNotEmpty) {
          fail(tester.widget<Text>(byKey('pq-shielded-error')).data!);
        }
      }

      Future<void> tap(String key) async {
        await tester.ensureVisible(byKey(key));
        await tester.pumpAndSettle();
        await tester.tap(byKey(key));
        await tester.pump();
      }

      await waitFor(byKey('transfer-Sapling'), 'three funded pools');
      final ids = <String>{};
      for (final pool in [
        'Sapling',
        'Orchard',
        'Ironwood',
        'Shield',
        'Unshield',
      ]) {
        await tap('transfer-$pool');
        await tester.pumpAndSettle();
        expect(
          find.text(switch (pool) {
            'Sapling' => 'Withdraw from Sapling?',
            'Shield' => 'Shield the PQ transparent coin?',
            'Unshield' => 'Unshield Ironwood notes?',
            _ => 'Switch $pool keys?',
          }),
          findsOneWidget,
        );
        expect(
          find.textContaining(switch (pool) {
            'Sapling' || 'Unshield' => 'receiver commitment will be public',
            'Shield' => 'public input',
            _ => 'two Ironwood notes',
          }),
          findsOneWidget,
        );
        await tap('pq-shielded-confirm');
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
        await tap('pq-shielded-refresh');
        await pumpUntil(
          tester,
          () =>
              status() == 'Mined' ||
              byKey('pq-shielded-error').evaluate().isNotEmpty,
          description: '$pool receipt after mining',
          timeout: const Duration(minutes: 2),
        );
        expect(status(), 'Mined');
        expect(tester.widget<Text>(byKey('txid-$pool')).data, id);
        expect(byKey('transfer-$pool'), findsNothing);
      }
      expect(find.text('Mined'), findsNWidgets(5));
    },
    timeout: const Timeout(Duration(minutes: 35)),
  );
}
