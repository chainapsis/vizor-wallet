import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/theme/app_theme_host.dart';
import 'package:zcash_wallet/src/features/hw_demo/software_recovery_screen.dart';

void main() {
  testWidgets('unavailable recovery service leaves only refresh enabled', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) =>
            AppThemeHost(themeMode: ThemeMode.dark, child: child!),
        home: SoftwareRecoveryScreen(
          port: 9000,
          run: ({required String action}) async {
            expect(action, 'recovery:9000:scan');
            throw StateError('Ztreamer unavailable');
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Ztreamer unavailable'), findsOneWidget);
    expect(find.text('Refresh'), findsOneWidget);
    expect(find.text('Recover'), findsNothing);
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
                    'fee': pool == 'Ironwood' ? 64000 : 128000,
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
            home: SoftwareRecoveryScreen(port: 9000, run: run),
          ),
        );
        await tester.pumpAndSettle();
        final recover = find.byKey(const ValueKey('recover-Sapling'));
        await tester.tap(recover);
        await tester.pumpAndSettle();
        expect(find.textContaining('Send 872000'), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(actions, ['recovery:9000:scan']);
        await tester.tap(recover);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Confirm recovery'));
        await tester.pumpAndSettle();
        expect(actions.last, 'recovery:9000:Sapling:first-chain');
        expect(recover, findsNothing);
        expect(find.text(status), findsOneWidget);
      },
    );
  }
}
