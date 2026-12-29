@Tags(['mobile'])
library;

import 'package:zcash_wallet/src/core/l10n/app_language.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/core/widgets/vault_app_icon.dart';
import '../../figma_compare/figma_compare_font_loader.dart';
import '../../support/vault_ui_capture.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_onboarding_progress.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_onboarding_progress_scope.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_onboarding_scaffold.dart';
import 'package:zcash_wallet/src/features/onboarding/vault/vault_account_scan_screen.dart'
    show vaultQuantumSafeAvailableProvider;
import 'package:zcash_wallet/src/features/onboarding/vault/vault_intro_screen.dart';

Widget _app({
  bool dark = false,
  double textScale = 1,
  bool quantumSafe = false,
}) {
  final router = GoRouter(
    initialLocation: '/onboarding/vault/intro',
    routes: [
      GoRoute(
        path: '/onboarding/vault/intro',
        builder: (_, _) => const VaultIntroScreen(),
      ),
      GoRoute(
        path: '/onboarding/vault/scan',
        builder: (_, _) => const SizedBox(key: ValueKey('scan-screen')),
      ),
    ],
  );
  addTearDown(router.dispose);
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
      vaultQuantumSafeAvailableProvider.overrideWithValue(quantumSafe),
    ],
    child: MaterialApp.router(
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: appSupportedLocales(),

      routerConfig: router,
      builder: (context, child) => AppTheme(
        data: dark ? AppThemeData.dark : AppThemeData.light,
        child: RepaintBoundary(
          key: const ValueKey('vault_intro_capture'),
          child: MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: MobileOnboardingProgressFrame(child: child!),
          ),
        ),
      ),
    ),
  );
}

void main() {
  setUpAll(loadFigmaCompareFonts);
  setUp(() {
    final view = TestWidgetsFlutterBinding.ensureInitialized()
        .platformDispatcher
        .views
        .first;
    view
      ..physicalSize = const Size(393, 852)
      ..devicePixelRatio = 1;
  });
  tearDown(() {
    TestWidgetsFlutterBinding.ensureInitialized().platformDispatcher.views.first
      ..resetPhysicalSize()
      ..resetDevicePixelRatio();
  });

  for (final viewport in [
    (size: const Size(375, 812), scale: 1.0),
    (size: const Size(411, 914), scale: 1.0),
    (size: const Size(320, 568), scale: 2.0),
  ]) {
    for (final dark in [false, true]) {
      testWidgets(
        'Vault intro remains reachable ${viewport.size} scale=${viewport.scale} dark=$dark',
        (tester) async {
          tester.view.physicalSize = viewport.size;
          await tester.pumpWidget(_app(dark: dark, textScale: viewport.scale));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.byType(VaultAppIcon), findsOneWidget);
          expect(
            find.byWidgetPredicate(
              (widget) => widget is AppIcon && widget.name == AppIcons.eye,
            ),
            findsOneWidget,
          );
          await saveVaultUiCapture(
            tester,
            find.byKey(const ValueKey('vault_intro_capture')),
            'intro-mobile-${viewport.size.width.toInt()}-${dark ? 'dark' : 'light'}-${viewport.scale}x-start',
          );
          final instruction = find.text('Scan the account QR on Vizor Vault.');
          await tester.ensureVisible(instruction);
          await tester.pumpAndSettle();
          final action = find.byKey(const ValueKey('vault_intro_continue'));
          expect(action.hitTestable(), findsOneWidget);
          expect(
            tester.getRect(instruction).bottom,
            lessThanOrEqualTo(tester.getRect(action).top),
          );
          expect(tester.takeException(), isNull);
          await saveVaultUiCapture(
            tester,
            find.byKey(const ValueKey('vault_intro_capture')),
            'intro-mobile-${viewport.size.width.toInt()}-${dark ? 'dark' : 'light'}-${viewport.scale}x',
          );
        },
      );
    }
  }

  testWidgets('intro explains viewing access and how to connect', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();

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
    // Numbering continues across the two groups.
    expect(find.text('1.'), findsOneWidget);
    expect(find.text('2.'), findsOneWidget);
    expect(find.text('3.'), findsNothing);
    expect(find.textContaining('Keystone'), findsNothing);

    const accessCard = ValueKey('vault_intro_access_card');
    const prepareCard = ValueKey('vault_intro_prepare_card');
    expect(tester.getSize(find.byKey(accessCard)).width, 353);
    expect(tester.getSize(find.byKey(prepareCard)).width, 353);
    expect(
      tester.getTopLeft(find.byKey(prepareCard)).dy -
          tester.getBottomLeft(find.byKey(accessCard)).dy,
      AppSpacing.sm,
    );
    expect(
      tester
          .widget<MobileOnboardingStepScaffold>(
            find.byType(MobileOnboardingStepScaffold),
          )
          .progress,
      OnboardingProgressPlan.forFlow(
        OnboardingFlow.vault,
        setupMode: OnboardingSetupMode.createPasscode,
      ).at(OnboardingStage.deviceIntro).value,
    );
  });

  testWidgets('a build with Quantum-Safe adds its Vault step', (tester) async {
    await tester.pumpWidget(_app(quantumSafe: true));
    await tester.pumpAndSettle();
    expect(find.text('Tap Connect wallet.'), findsOneWidget);
    expect(
      find.text(
        'Keep Shielded + Quantum-Safe keys selected or choose Shielded only. Tap Show QR.',
      ),
      findsOneWidget,
    );
    expect(find.text('3.'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await saveVaultUiCapture(
      tester,
      find.byKey(const ValueKey('vault_intro_capture')),
      'vault-intro-mobile-quantum-safe',
      pixelRatio: 2,
    );
  });

  testWidgets('Continue opens the account scan', (tester) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();

    expect(find.text('Continue'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('vault_intro_continue')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('scan-screen')), findsOneWidget);
  });
}
