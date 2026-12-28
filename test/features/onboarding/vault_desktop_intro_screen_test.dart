import 'package:zcash_wallet/src/features/onboarding/vault/vault_account_scan_screen.dart'
    show vaultQuantumSafeAvailableProvider;
import 'package:zcash_wallet/src/core/widgets/vault_app_icon.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/l10n/l10n.dart';
import 'package:zcash_wallet/src/core/l10n/locale_typography.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/onboarding/vault/vault_intro_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/vault/vault_onboarding_flow.dart';
import 'package:zcash_wallet/src/features/onboarding/shared/onboarding_chrome.dart';

import '../../support/app_test_fonts.dart';
import '../../support/vault_ui_capture.dart';

void main() {
  const boundary = ValueKey('desktop-intro');

  Future<GoRouter> pump(
    WidgetTester tester, {
    Locale? locale,
    Size size = const Size(1100, 860),
    double textScale = 1,
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final router = GoRouter(
      initialLocation:
          '/onboarding/vault/intro?entry=hardware-method&from=gift',
      routes: [
        ShellRoute(
          builder: (_, state, child) => VaultOnboardingShell(
            location: state.matchedLocation,
            showPasswordStep: true,
            child: child,
          ),
          routes: [
            GoRoute(
              path: '/onboarding/vault/intro',
              builder: (_, _) => const VaultIntroScreen(
                backTarget: OnboardingBackTarget.route(
                  label: 'Hardware wallets',
                  routePath: '/import/hardware?from=gift',
                ),
              ),
            ),
            GoRoute(
              path: '/onboarding/vault/scan',
              builder: (_, _) => const Text('scan destination'),
            ),
          ],
        ),
        GoRoute(
          path: '/import/hardware',
          builder: (_, _) => const Text('hardware destination'),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          vaultQuantumSafeAvailableProvider.overrideWithValue(true),
          appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
        ],
        child: MaterialApp.router(
          locale: locale,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: appSupportedLocales(),

          routerConfig: router,
          builder: (context, child) => AppTheme(
            data: AppThemeData.light,
            child: MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(textScale)),
              child: RepaintBoundary(
                key: boundary,
                child: LocaleTypography(child: child!),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return router;
  }

  for (final language in ['en', 'ko', 'zh']) {
    testWidgets(
      'desktop intro keeps the scan action visible at 2x text in $language',
      (tester) async {
        final locale = Locale(language);
        final l = lookupAppLocalizations(locale);
        await tester.runAsync(loadAppTestFonts);
        await pump(
          tester,
          locale: locale,
          size: const Size(1080, 720),
          textScale: 2,
        );

        final action = find.text(l.keystoneImReadyNow);
        final lastStep = find.text(l.vaultScanTheAccountQROnVizorVault);
        expect(action.hitTestable(), findsOneWidget);
        final actionRect = tester.getRect(action);
        await saveVaultUiCapture(
          tester,
          find.byKey(boundary),
          'intro-2x-$language-start',
        );

        await tester.ensureVisible(lastStep);
        await tester.pumpAndSettle();
        expect(lastStep.hitTestable(), findsOneWidget);
        expect(
          tester.getRect(lastStep).bottom,
          lessThanOrEqualTo(actionRect.top),
        );
        expect(tester.getRect(action), actionRect);
        await saveVaultUiCapture(
          tester,
          find.byKey(boundary),
          'intro-2x-$language-end',
        );

        await tester.tap(action);
        await tester.pumpAndSettle();
        expect(find.text('scan destination'), findsOneWidget);
      },
    );
  }

  testWidgets('desktop intro mirrors Keystone How to Connect', (tester) async {
    await pump(tester);

    expect(
      find.text(
        'Keep Shielded + Quantum-Safe keys selected or choose Shielded only. Tap Show QR.',
      ),
      findsOneWidget,
    );
    expect(find.text('How to Connect'), findsOneWidget);
    expect(find.text('Scan Account QR'), findsOneWidget);
    expect(find.byType(VaultAppIcon), findsOneWidget);
    expect(find.text('Connect Vizor Vault'), findsOneWidget);
    expect(find.text('Prepare your Vizor Vault'), findsOneWidget);
    expect(find.text('1. Check what Vizor can see'), findsOneWidget);
    expect(
      find.text(
        "Vizor gets viewing access to this account's activity, amounts and "
        'memos. Signing keys stay in Vizor Vault.',
      ),
      findsOneWidget,
    );
    expect(find.text('2. Prepare to connect'), findsOneWidget);
    expect(find.text('On Vizor Vault'), findsOneWidget);
    expect(find.text('Tap Connect wallet.'), findsOneWidget);
    expect(find.text('On Vizor'), findsOneWidget);
    expect(find.text('Scan the account QR on Vizor Vault.'), findsOneWidget);
    expect(find.textContaining('Keystone'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('desktop intro continues to the scan with its entry', (
    tester,
  ) async {
    final router = await pump(tester);

    await tester.tap(find.text("I'm ready now"));
    await tester.pumpAndSettle();

    expect(find.text('scan destination'), findsOneWidget);
    expect(
      router.routeInformationProvider.value.uri.toString(),
      '/onboarding/vault/scan?entry=hardware-method&from=gift',
    );
  });

  testWidgets('adding Quantum-Safe lists only its own two steps', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1080, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: appSupportedLocales(),
        home: AppTheme(
          data: AppThemeData.light,
          child: VaultOnboardingShell(
            location: '/onboarding/vault/account',
            showPasswordStep: true,
            addingQuantumSafe: true,
            child: SizedBox.shrink(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Scan Account QR'), findsOneWidget);
    expect(find.text('Add Quantum-Safe'), findsOneWidget);
    for (final step in ['How to Connect', 'Wallet Birthday Height']) {
      expect(find.text(step), findsNothing);
    }
  });

  testWidgets('desktop intro returns to the hardware selector', (tester) async {
    await pump(tester);

    await tester.tap(find.text('Hardware wallets'));
    await tester.pumpAndSettle();

    expect(find.text('hardware destination'), findsOneWidget);
  });
}
