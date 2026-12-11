import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import '../../support/app_test_fonts.dart';
import 'package:zcash_wallet/src/core/layout/app_form_factor.dart';
import 'package:zcash_wallet/figma_compare/figma_compare_app.dart';
import 'package:zcash_wallet/figma_compare/figma_compare_scenarios.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/theme/app_theme_host.dart';
import 'package:zcash_wallet/src/core/widgets/app_tappable.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/core/widgets/mobile/mobile_radio_card.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/post_quantum_amount_view.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/post_quantum_vault_views.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/post_quantum_vault_background.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/quantum_vault_screens.dart';

void postQuantumControlTests() {
  setUpAll(loadAppTestFonts);
  testWidgets('Withdraw is enabled for a funded vault', (tester) async {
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
    expect(tester.widget<AppTappable>(withdraw).onTap, isNotNull);
    final send = find.ancestor(
      of: find.text('Send'),
      matching: find.byType(AppTappable),
    );
    expect(tester.widget<AppTappable>(send).onTap, isNotNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'vault keeps the Figma anchors and the canonical label on one line',
    (tester) async {
      final mobile = kAppFormFactor == AppFormFactor.mobile;
      await tester.binding.setSurfaceSize(
        mobile ? const Size(393, 852) : const Size(1080, 720),
      );
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        FigmaCompareApp(
          scenario: figmaCompareScenarios.firstWhere((s) => s.id == 'pq-vault'),
          themeMode: ThemeMode.light,
          captureBoundaryKey: GlobalKey(),
        ),
      );
      await tester.pump();
      final content = find.byType(PostQuantumVaultContent);
      Finder within(Finder f) => find.descendant(of: content, matching: f);
      final amount = within(
        find.byWidgetPredicate(
          (w) => w is Text && w.textSpan?.toPlainText() == '143.133312 ZEC',
        ),
      );
      expect(tester.getTopLeft(amount).dy, closeTo(mobile ? 365 : 322, 1));
      final caption = within(find.text('Withdraw'));
      expect(
        tester.getSize(caption).height,
        lessThanOrEqualTo(mobile ? 17.1 : 16.1),
      );
      final info = within(
        find.text('Protected by Bonsai keys\nVisible on-chain'),
      );
      final body = tester.getRect(content);
      expect(
        tester.getBottomLeft(info).dy,
        closeTo(body.bottom - (mobile ? 37 : 16), 1),
      );
      final help = tester.getRect(within(find.byType(AppButton)));
      expect(help.right, closeTo(mobile ? 373 : 1059, .1));
      expect(help.width, mobile ? 44 : 36);
      final background = tester.getRect(
        find.byType(PostQuantumVaultBackground),
      );
      expect(background.top, lessThan(body.top));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('vault content fits narrow, short and enlarged text layouts', (
    tester,
  ) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    for (final size in [
      const Size(320, 440),
      const Size(416, 600),
      const Size(800, 656),
    ]) {
      await tester.binding.setSurfaceSize(size);
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: appSupportedLocales(),
          builder: (context, child) =>
              AppThemeHost(themeMode: ThemeMode.dark, child: child!),
          home: PostQuantumVaultContent(
            amountText: '143.133312',
            hasFunds: true,
            phase: 0,
            onSend: () {},
            onDeposit: () {},
            onWithdraw: () {},
            onReceive: () {},
          ),
        ),
      );
      await tester.pump();
      final receive = find.ancestor(
        of: find.text('Receive'),
        matching: find.byType(AppTappable),
      );
      await tester.ensureVisible(receive);
      await tester.pump();
      expect(receive.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    }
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
