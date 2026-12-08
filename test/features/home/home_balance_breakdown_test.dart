import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/features/home/widgets/home_balance_breakdown.dart';

void main() {
  // Regression: a zero-duration AnimatedSize re-dirtied its own layout.
  testWidgets('breakdown toggles under Reduce Motion without layout errors', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        home: AppTheme(
          data: AppThemeData.dark,
          child: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: Scaffold(
              body: HomeBalanceBreakdown(
                rows: [
                  HomeBalanceBreakdownRow(
                    icon: AppIcons.shieldKeyhole,
                    label: 'Shielded',
                    qualifier: 'Private',
                    value: const Text('1.00 ZEC'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    final toggle = find.byKey(const ValueKey('home_balance_breakdown_toggle'));
    expect(find.text('1.00 ZEC'), findsNothing);

    await tester.tap(toggle);
    await tester.pump();
    expect(find.text('1.00 ZEC'), findsOneWidget);

    await tester.tap(toggle);
    await tester.pump();
    expect(find.text('1.00 ZEC'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
