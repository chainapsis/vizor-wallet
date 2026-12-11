import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import '../../support/app_test_fonts.dart';
import 'package:zcash_wallet/src/core/layout/app_form_factor.dart';
import 'package:zcash_wallet/figma_compare/figma_compare_app.dart';
import 'package:zcash_wallet/figma_compare/figma_compare_scenarios.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/theme/app_theme_host.dart';
import 'package:zcash_wallet/src/core/widgets/app_tappable.dart';
import 'package:zcash_wallet/src/core/widgets/mobile/mobile_radio_card.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/post_quantum_amount_view.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/quantum_vault_screens.dart';

void postQuantumControlTests() {
  setUpAll(loadAppTestFonts);
  testWidgets('Withdraw stays visible but cannot start a move', (tester) async {
    await tester.binding.setSurfaceSize(
      kAppFormFactor == AppFormFactor.mobile
          ? const Size(393, 852)
          : const Size(1080, 850),
    );
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      FigmaCompareApp(
        scenario: figmaCompareScenarios.firstWhere((s) => s.id == 'pq-vault'),
        themeMode: ThemeMode.light,
        captureBoundaryKey: GlobalKey(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    final withdraw = find.ancestor(
      of: find.text('Withdraw'),
      matching: find.byType(AppTappable),
    );
    expect(withdraw, findsOneWidget);
    expect(tester.widget<AppTappable>(withdraw).onTap, isNull);
    final send = find.ancestor(
      of: find.text('Send'),
      matching: find.byType(AppTappable),
    );
    expect(tester.widget<AppTappable>(send).onTap, isNotNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Entire balance stays visible and cannot replace the source', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(
      (kAppFormFactor == AppFormFactor.mobile
          ? const Size(393, 852)
          : const Size(1080, 850)),
    );
    addTearDown(() => tester.binding.setSurfaceSize(null));
    QuantumVaultSource? result;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: appSupportedLocales(),
        builder: (context, child) =>
            AppThemeHost(themeMode: ThemeMode.light, child: child!),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                result = await choosePostQuantumSource(
                  context,
                  selected: QuantumVaultSource.transparent,
                  shielded: '1 ZEC',
                  transparent: '2 ZEC',
                  entire: '3 ZEC',
                );
              },
              child: const Text('Open picker'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open picker'));
    await tester.pumpAndSettle();
    final entire = find.ancestor(
      of: find.textContaining('Entire balance:'),
      matching: find.byType(MobileRadioCard),
    );
    expect(entire, findsOneWidget);
    expect(tester.widget<MobileRadioCard>(entire).enabled, isFalse);
    await tester.tap(entire, warnIfMissed: false);
    await tester.pump();
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    expect(result, QuantumVaultSource.transparent);
  });
}

void main() => postQuantumControlTests();
