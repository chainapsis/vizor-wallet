import 'package:zcash_wallet/src/core/l10n/app_language.dart';
// Actual production desktop route at the supported small window size.
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/app.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/layout/app_layout.dart';
import 'package:zcash_wallet/src/core/layout/app_desktop_shell.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/theme/legacy_material_theme.dart';
import 'package:zcash_wallet/src/providers/app_security_provider.dart';
import '../../support/vault_account_setup_test_support.dart';
import '../../support/vault_ui_capture.dart';
import '../../figma_compare/figma_compare_font_loader.dart';

final routes = Provider(appDesktopOnboardingRoutes);

class SmallLayout extends AppLayoutNotifier {
  @override
  AppLayoutState build() => const AppLayoutState(AppLayoutMode.small);
}

class LargeLayout extends AppLayoutNotifier {
  @override
  AppLayoutState build() => const AppLayoutState(AppLayoutMode.large);
}

void main() {
  setUpAll(loadFigmaCompareFonts);
  for (final size in [
    const Size(416, 851),
    const Size(1080, 720),
    const Size(1296, 864),
  ]) {
    for (final dark in [false, true]) {
      testWidgets('actual desktop route stays usable at $size dark=$dark', (
        tester,
      ) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final container = ProviderContainer(
          overrides: [
            appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
            appSecurityProvider.overrideWith(() => VaultSetupSecurity(true)),
            appLayoutProvider.overrideWith(
              size.width == 416 ? SmallLayout.new : LargeLayout.new,
            ),
          ],
        );
        addTearDown(container.dispose);
        final router = GoRouter(
          initialLocation: '/onboarding/vault/intro',
          routes: container.read(routes),
        );
        addTearDown(router.dispose);
        const boundary = ValueKey('c01_actual_route');
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp.router(
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: appSupportedLocales(),

              routerConfig: router,
              theme: buildLegacyLightTheme(),
              darkTheme: buildLegacyDarkTheme(),
              themeMode: dark ? ThemeMode.dark : ThemeMode.light,
              builder: (_, child) => AppTheme(
                data: dark ? AppThemeData.dark : AppThemeData.light,
                child: RepaintBoundary(key: boundary, child: child!),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          container.read(appLayoutProvider).mode,
          size.width == 416 ? AppLayoutMode.small : AppLayoutMode.large,
        );
        expect(find.byType(AppDesktopShell), findsOneWidget);
        final shell = tester.widget<AppDesktopShell>(
          find.byType(AppDesktopShell),
        );
        final action = find.text('Scan the account QR');
        expect(action, findsOneWidget);
        for (final label in ['On Vizor Vault', 'Tap Connect wallet.']) {
          final text = find.text(label);
          final card = tester.widget<DecoratedBox>(
            find.ancestor(of: text, matching: find.byType(DecoratedBox)).first,
          );
          final background = (card.decoration as BoxDecoration).color!;
          final foreground = tester.widget<Text>(text).style!.color!;
          final luminances = [
            background.computeLuminance(),
            foreground.computeLuminance(),
          ]..sort();
          expect(
            (luminances.last + .05) / (luminances.first + .05),
            greaterThanOrEqualTo(4.5),
            reason: 'Vault instruction contrast for "$label" (dark=$dark)',
          );
        }
        final box = tester.getRect(action);
        await saveVaultUiCapture(
          tester,
          find.byKey(boundary),
          'vault-intro-desktop-${size.width.toInt()}-${dark ? 'dark' : 'light'}',
        );
        expect(tester.takeException(), isNull);
        expect(action.hitTestable(), findsOneWidget);
        expect(box.left, greaterThanOrEqualTo(0));
        expect(box.right, lessThanOrEqualTo(size.width));
        expect(shell.hideSidebarWhenNarrow, isTrue);
        expect(shell.sidebarWidth, 256);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        debugDefaultTargetPlatformOverride = null;
      });
    }
  }
}
