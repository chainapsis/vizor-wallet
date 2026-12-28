import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/theme/app_theme_host.dart';
import 'package:zcash_wallet/src/features/hw_demo/pq_shielded_screen.dart';

void main() {
  testWidgets('unavailable PQ shielded service leaves only refresh enabled', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) =>
            AppThemeHost(themeMode: ThemeMode.dark, child: child!),
        home: PqShieldedScreen(
          port: 9000,
          run: ({required String action}) async {
            expect(action, 'pq-shielded:9000:scan');
            throw StateError('Ztreamer unavailable');
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Ztreamer unavailable'), findsOneWidget);
    expect(find.text('Refresh'), findsOneWidget);
    expect(find.text('Withdraw'), findsNothing);
    expect(find.text('Switch keys'), findsNothing);
  });

  for (final status in ['Submitted', 'Unknown', 'Rejected']) {
    testWidgets(
      'cancel leaves notes alone and $status prevents a second attempt',
      (tester) async {
        final actions = <String>[];
        Future<String> run({required String action}) async {
          actions.add(action);
          if (action.endsWith(':scan')) {
            return jsonEncode({
              'anchor': 'first-chain',
              'height': 122,
              'rows': [
                for (final pool in ['Sapling', 'Orchard', 'Ironwood'])
                  {
                    'pool': pool,
                    'value': 1000000,
                    'fee': switch (pool) {
                      'Sapling' => 56000,
                      'Orchard' => 188000,
                      _ => 120000,
                    },
                    'notes': 2,
                  },
              ],
            });
          }
          return jsonEncode({'id': 'receipt', 'status': status});
        }

        await tester.pumpWidget(
          MaterialApp(
            builder: (context, child) =>
                AppThemeHost(themeMode: ThemeMode.dark, child: child!),
            home: PqShieldedScreen(port: 9000, run: run),
          ),
        );
        await tester.pumpAndSettle();
        final transfer = find.byKey(const ValueKey('transfer-Sapling'));
        await tester.tap(transfer);
        await tester.pumpAndSettle();
        expect(find.textContaining('Send 944000'), findsOneWidget);
        expect(
          find.textContaining('receiver commitment will be public'),
          findsOneWidget,
        );
        expect(find.text('Sapling → PQ transparent'), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(actions, ['pq-shielded:9000:scan']);
        await tester.tap(transfer);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Confirm transaction'));
        await tester.pumpAndSettle();
        expect(actions.last, 'pq-shielded:9000:Sapling:first-chain');
        expect(transfer, findsNothing);
        expect(find.text(status), findsOneWidget);
      },
    );
  }
}
