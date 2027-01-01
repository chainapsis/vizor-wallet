import 'package:flutter/material.dart' show MaterialApp;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/nu9_devnet/test_wallet_picker.dart';
import 'package:zcash_wallet/src/features/onboarding/shared/onboarding_flow_args.dart';

void main() {
  testWidgets('starts the import with the words of the chosen copy', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(
        load: () async => Nu9TestWallets.parse(
          '{"birthday": 100, "wallets": ['
          '{"name": "Empty", "use": "First use.", "words": ["e 1", "e 2"]},'
          '{"name": "Dust", "use": "Small notes.", "words": ["d 1", "d 2"]}'
          ']}',
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('NU9 test wallet'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('2'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Dust'));
    await tester.pumpAndSettle();
    expect(find.text('d 2 from 100'), findsOneWidget);
  });

  testWidgets('stays away without the wallet list', (tester) async {
    await tester.pumpWidget(_harness(load: () async => null));
    await tester.pumpAndSettle();
    expect(find.text('NU9 test wallet'), findsNothing);
  });
}

/// The card on a page whose birthday step prints what the card passed on.
Widget _harness({required Future<Nu9TestWallets?> Function() load}) =>
    MaterialApp.router(
      localizationsDelegates: appLocalizationsDelegates,
      routerConfig: GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) =>
                Nu9TestWalletCard(birthdayRoute: '/birthday', load: load),
          ),
          GoRoute(
            path: '/birthday',
            builder: (_, state) {
              final args = state.extra as ImportBirthdayArgs;
              return Text(
                '${args.mnemonic} from ${args.initialBirthdayHeight}',
              );
            },
          ),
        ],
      ),
      builder: (_, child) => AppTheme(data: AppThemeData.light, child: child!),
    );
