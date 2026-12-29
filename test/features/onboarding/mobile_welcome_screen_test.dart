@Tags(['mobile'])
library;

import 'dart:async';
import '../../support/vault_ui_capture.dart';
import 'dart:ui' show SemanticsAction, Tristate;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/providers/app_language_provider.dart';
import 'package:zcash_wallet/src/providers/app_security_provider.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/navigation/mobile_onboarding_routes.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/ledger/ledger_capability.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_import_screens.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_hardware_selection_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_keystone_screens.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_method_selection_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/vault/vault_account_scan_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/vault/vault_intro_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_wallet_link_screens.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_welcome_backdrop.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_welcome_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/shared/welcome_art_assets.dart';
import 'package:zcash_wallet/src/features/payment_links/screens/gift_claim_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/shared/welcome_button_tokens.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import '../../figma_compare/figma_compare_font_loader.dart';
import '../../fakes/fake_app_language_notifier.dart';

Widget _app({
  bool existingWallet = false,
  AppSecurityNotifier? security,
  String initialLocation = '/welcome',
  AppThemeData theme = AppThemeData.light,
  String network = 'main',
  TargetPlatform platform = TargetPlatform.iOS,
  EdgeInsets padding = EdgeInsets.zero,
  EdgeInsets viewInsets = EdgeInsets.zero,
  double textScale = 1,
  List<Override> extraOverrides = const [],
}) {
  final router = GoRouter(
    initialLocation: initialLocation,
    routes: [
      ...mobileOnboardingRoutes(),
      GoRoute(path: '/home', builder: (_, _) => const Text('home-route')),
      GoRoute(
        path: '/accounts',
        builder: (_, _) => const Text('accounts-route'),
      ),
    ],
  );
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(
        AppBootstrapState(
          initialLocation: initialLocation,
          initialAccountState: AppBootstrapState.empty.initialAccountState,
          initialSyncSnapshot: AppSyncSnapshot.empty,
          network: network,
          rpcEndpointConfig: defaultRpcEndpointConfig(network),
          themeMode: ThemeMode.system,
          privacyModeEnabled: false,
          isPasswordConfigured: existingWallet,
          isUnlocked: existingWallet,
          passwordRotationRecoveryFailed: false,
        ),
      ),
      if (security != null) appSecurityProvider.overrideWith(() => security),
      ledgerTargetPlatformProvider.overrideWithValue(platform),
      ...extraOverrides,
    ],
    child: MaterialApp.router(
      debugShowCheckedModeBanner: false,
      localizationsDelegates: appLocalizationsDelegates,
      routerConfig: router,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          disableAnimations: true,
          padding: padding,
          viewPadding: padding,
          viewInsets: viewInsets,
          textScaler: TextScaler.linear(textScale),
        ),
        child: AppTheme(data: theme, child: child!),
      ),
    ),
  );
}

/// Welcome → Import wallet → import method selection.
Future<void> _openMethodSelection(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('mobile_welcome_import')));
  await tester.pumpAndSettle();
}

double _stepsProgress(WidgetTester tester) {
  final fill = tester.widget<FractionallySizedBox>(
    find.byType(FractionallySizedBox).first,
  );
  return fill.widthFactor!;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  setUpAll(loadFigmaCompareFonts);
  setUp(() {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    binding.platformDispatcher.views.first
      ..physicalSize = const Size(520, 1000)
      ..devicePixelRatio = 1.0;
  });

  for (final existing in [false, true]) {
    for (final entry in ['link', 'keystone', 'ledger']) {
      testWidgets('$entry advances after selection (existing=$existing)', (
        tester,
      ) async {
        await tester.pumpWidget(
          _app(
            existingWallet: existing,
            initialLocation: existing ? '/add-account' : '/welcome',
          ),
        );
        await tester.pumpAndSettle();
        await _openMethodSelection(tester);
        if (entry != 'link') {
          await tester.tap(
            find.byKey(const ValueKey('mobile_import_hardware')),
          );
          await tester.pumpAndSettle();
          expect(_stepsProgress(tester), closeTo(60 / 196, 1e-8));
        }
        await tester.tap(
          find.byKey(
            ValueKey(
              entry == 'link'
                  ? 'mobile_welcome_link_desktop'
                  : 'mobile_welcome_$entry',
            ),
          ),
        );
        await tester.pumpAndSettle();
        final expected = switch (entry) {
          'link' => existing ? 0.44489795918 : 0.42176870748,
          'keystone' => existing ? 0.42176870748 : 0.40524781341,
          'ledger' => existing ? 0.47959183673 : 0.44489795918,
          _ => throw StateError(entry),
        };
        expect(_stepsProgress(tester), closeTo(expected, 1e-8));
        await tester.tap(find.bySemanticsLabel('Back'));
        await tester.pumpAndSettle();
        expect(_stepsProgress(tester), closeTo(60 / 196, 1e-8));
      });
    }
  }

  testWidgets('new creation opens only passcode and Back returns to Welcome', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mobile_welcome_get_started')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('mobile_intro_continue')), findsNothing);
    expect(
      find.byKey(const ValueKey('mobile_secret_passphrase_primary')),
      findsNothing,
    );
    expect(_stepsProgress(tester), closeTo((1 + 60 / 196) / 2, 1e-8));
    await tester.tap(find.bySemanticsLabel('Back'));
    await tester.pumpAndSettle();
    expect(find.byType(MobileWelcomeScreen), findsOneWidget);
  });

  testWidgets('welcome exposes create and import without the method cards', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('mobile_welcome_get_started')),
      findsOneWidget,
    );
    expect(find.text('Get started'), findsOneWidget);
    // Method cards are shown after choosing Import wallet.
    expect(find.text('Create Wallet'), findsNothing);
  });

  for (final existing in [false, true]) {
    testWidgets('tagline enables Vault import (existing=$existing)', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          existingWallet: existing,
          initialLocation: existing ? '/add-account' : '/welcome',
        ),
      );
      await tester.pumpAndSettle();
      final tagline = find.text('Shielded\nby default');
      for (var i = 0; i < 7; i++) {
        await tester.tap(tagline);
      }
      await tester.pumpAndSettle();
      expect(find.text('Vizor Vault beta enabled.'), findsOneWidget);
      await _openMethodSelection(tester);
      expect(find.byKey(const ValueKey('mobile_import_vault')), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
    });
  }

  testWidgets('Vault and Keystone cards each announce one button label', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'vizor_vault_beta': true});
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await _openMethodSelection(tester);

    void expectButton(String key, String label) {
      final node = tester.getSemantics(find.byKey(ValueKey(key)));
      expect(node.flagsCollection.isButton, isTrue);
      expect(node.getSemanticsData().label, label);
      expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    }

    expectButton(
      'mobile_import_vault',
      'Connect Vizor Vault. Keys stay on another phone.',
    );
    await tester.tap(find.byKey(const ValueKey('mobile_import_hardware')));
    await tester.pumpAndSettle();
    expectButton(
      'mobile_welcome_keystone',
      'Connect Keystone. Import from Keystone wallet',
    );
  });

  testWidgets('Vault import picker layout', (tester) async {
    SharedPreferences.setMockInitialValues({'vizor_vault_beta': true});
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const boundary = ValueKey('mobile-picker');
    await tester.pumpWidget(RepaintBoundary(key: boundary, child: _app()));
    await tester.pumpAndSettle();
    await _openMethodSelection(tester);
    expect(find.text('Import secret passphrase'), findsOneWidget);
    await saveVaultUiCapture(tester, find.byKey(boundary), 'mobile-picker');
    await tester.tap(find.byKey(const ValueKey('mobile_import_hardware')));
    await tester.pumpAndSettle();
    expect(find.text('Connect Keystone'), findsOneWidget);
    await saveVaultUiCapture(tester, find.byKey(boundary), 'mobile-hardware');
  });

  testWidgets('Import wallet opens the supported import methods and '
      'no legal footer', (tester) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await _openMethodSelection(tester);

    expect(find.byType(MobileMethodSelectionScreen), findsOneWidget);
    expect(find.byKey(const ValueKey('mobile_import_vault')), findsNothing);
    expect(find.text('Import secret passphrase'), findsOneWidget);
    expect(find.text('Import Account\nto Vizor'), findsOneWidget);
    expect(find.text('Link Vizor Desktop'), findsOneWidget);
    expect(find.text('Connect hardware wallet'), findsOneWidget);
    expect(_stepsProgress(tester), closeTo(60 / 196, 0.0001));
    expect(find.textContaining('you agree to our'), findsNothing);
    expect(find.text('Terms'), findsNothing);
    expect(find.text('Privacy'), findsNothing);
  });

  testWidgets('method selection content scrolls on short screens', (
    tester,
  ) async {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    binding.platformDispatcher.views.first.physicalSize = const Size(393, 480);

    await tester.pumpWidget(_app(initialLocation: '/onboarding/method'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);

    const hardwareKey = ValueKey('mobile_import_hardware');
    final scrollable = find.byKey(
      const ValueKey('mobile_method_selection_scroll'),
    );
    expect(scrollable, findsOneWidget);

    final screenHeight =
        tester.view.physicalSize.height / tester.view.devicePixelRatio;
    expect(
      tester.getRect(find.byKey(hardwareKey)).bottom,
      greaterThan(screenHeight),
    );

    await tester.scrollUntilVisible(
      find.byKey(hardwareKey),
      160,
      scrollable: find.descendant(
        of: scrollable,
        matching: find.byType(Scrollable),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(
      tester.getRect(find.byKey(hardwareKey)).bottom,
      lessThanOrEqualTo(screenHeight),
    );
  });

  testWidgets('regtest import skips Vault and keeps desktop linking', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'vizor_vault_beta': true});
    await tester.pumpWidget(
      _app(network: 'regtest', initialLocation: '/onboarding/method'),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('mobile_import_vault')), findsNothing);
    expect(
      find.byKey(const ValueKey('mobile_welcome_link_desktop')),
      findsOneWidget,
    );
  });

  testWidgets('testnet import offers a direct Vizor Vault route', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'vizor_vault_beta': true});
    await tester.pumpWidget(
      _app(network: 'test', initialLocation: '/onboarding/method'),
    );
    await tester.pumpAndSettle();

    final vault = find.byKey(const ValueKey('mobile_import_vault'));
    expect(vault, findsOneWidget);
    expect(find.text('Connect Vizor Vault'), findsOneWidget);
    final passphrase = find.byKey(const ValueKey('mobile_import_passphrase'));
    final desktop = find.byKey(const ValueKey('mobile_welcome_link_desktop'));
    final hardware = find.byKey(const ValueKey('mobile_import_hardware'));
    expect(
      tester.getBottomLeft(passphrase).dy,
      lessThan(tester.getTopLeft(vault).dy),
    );
    expect(
      tester.getBottomLeft(vault).dy,
      lessThan(tester.getTopLeft(desktop).dy),
    );
    expect(
      tester.getBottomLeft(desktop).dy,
      lessThan(tester.getTopLeft(hardware).dy),
    );
    await tester.ensureVisible(vault);
    await tester.pumpAndSettle();
    await tester.tap(vault);
    await tester.pumpAndSettle();
    expect(find.byType(VaultIntroScreen), findsOneWidget);
    expect(find.byType(VaultAccountScanScreen), findsNothing);
    await tester.tap(find.byKey(const ValueKey('vault_intro_continue')));
    await tester.pumpAndSettle();
    expect(find.byType(VaultAccountScanScreen), findsOneWidget);
  });

  testWidgets(
    'direct Vizor Vault card wraps and stays reachable at 200% text',
    (tester) async {
      SharedPreferences.setMockInitialValues({'vizor_vault_beta': true});
      final binding = TestWidgetsFlutterBinding.ensureInitialized();
      binding.platformDispatcher.views.first.physicalSize = const Size(
        320,
        568,
      );
      await tester.pumpWidget(
        _app(
          network: 'test',
          initialLocation: '/onboarding/method',
          textScale: 2,
        ),
      );
      await tester.pumpAndSettle();

      final vault = find.byKey(const ValueKey('mobile_import_vault'));
      await tester.ensureVisible(vault);
      await tester.pumpAndSettle();
      expect(vault.hitTestable(), findsOneWidget);
      expect(tester.getSize(vault).height, greaterThan(80));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('import pushes the import entry step', (tester) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await _openMethodSelection(tester);
    final selectionProgress = _stepsProgress(tester);

    await tester.tap(find.byKey(const ValueKey('mobile_import_passphrase')));
    await tester.pumpAndSettle();
    expect(find.byType(MobileImportScreen), findsOneWidget);
    expect(_stepsProgress(tester), greaterThan(selectionProgress));
    await tester.tap(find.bySemanticsLabel('Back'));
    await tester.pumpAndSettle();
    expect(_stepsProgress(tester), selectionProgress);
  });

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final network in ['main', 'test']) {
      testWidgets(
        '$platform $network hardware summary matches its destination',
        (tester) async {
          await tester.pumpWidget(_app(network: network, platform: platform));
          await tester.pumpAndSettle();
          await _openMethodSelection(tester);
          expect(
            find.text(
              network == 'main'
                  ? 'Ledger or Keystone wallet'
                  : 'Keystone wallet',
            ),
            findsOneWidget,
          );
          await tester.tap(
            find.byKey(const ValueKey('mobile_import_hardware')),
          );
          await tester.pumpAndSettle();
          expect(find.text('Connect Keystone'), findsOneWidget);
          expect(
            find.text('Connect Ledger'),
            network == 'main' ? findsOneWidget : findsNothing,
          );
        },
      );
    }
  }

  testWidgets('link desktop pushes the wallet link intro step', (tester) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await _openMethodSelection(tester);

    await tester.tap(find.byKey(const ValueKey('mobile_welcome_link_desktop')));
    await tester.pumpAndSettle();

    expect(find.byType(MobileWalletLinkIntroScreen), findsOneWidget);
    expect(find.text('Link with Desktop'), findsOneWidget);
    expect(find.text('Copy your desktop wallet to this phone'), findsOneWidget);
    expect(
      find.text(
        'This copies the wallet and contacts to the phone. Nothing on the computer changes, and you can use both.',
      ),
      findsOneWidget,
    );
    expect(find.text('Go to Settings → Link Vizor Mobile'), findsOneWidget);
    expect(
      find.text('Scan the QR code on your desktop from the next screen.'),
      findsOneWidget,
    );
  });

  testWidgets('keystone pushes the keystone intro step', (tester) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await _openMethodSelection(tester);

    await tester.tap(find.byKey(const ValueKey('mobile_import_hardware')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mobile_welcome_keystone')));
    await tester.pumpAndSettle();

    expect(find.byType(MobileKeystoneIntroScreen), findsOneWidget);
    expect(find.text('Connect Keystone'), findsOneWidget);
  });

  Future<void> pump(
    WidgetTester tester, {
    String location = '/welcome',
    AppThemeData theme = AppThemeData.light,
  }) async {
    tester.view.physicalSize = const Size(393, 852);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(_app(initialLocation: location, theme: theme));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'initial Welcome shows the current copy and accessible action sizes',
    (tester) async {
      await pump(tester);
      expect(find.text('Shielded\nby default'), findsOneWidget);
      expect(find.text('Activate gift card'), findsOneWidget);
      for (final key in [
        'mobile_welcome_get_started',
        'mobile_welcome_import',
        'mobile_welcome_redeem_card',
      ]) {
        final size = tester.getSize(find.byKey(ValueKey(key)));
        expect(size.width, 240);
        expect(size.height, greaterThanOrEqualTo(44));
      }
    },
  );

  testWidgets('Gift Card activation opens the first-wallet entry', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pump(tester);
    final button = find.byKey(const ValueKey('mobile_welcome_redeem_card'));
    final node = tester.getSemantics(button);
    expect(node.flagsCollection.isButton, isTrue);
    expect(node.flagsCollection.isEnabled, Tristate.isTrue);
    expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(
      find.text('Create wallet by redeeming Vizor Gift Card'),
      findsOneWidget,
    );
    semantics.dispose();
  });

  for (final entry in ['/welcome', '/add-account']) {
    testWidgets('$entry retains its caller through every import '
        'choice', (tester) async {
      await pump(tester, location: entry);
      await tester.tap(find.byKey(const ValueKey('mobile_welcome_import')));
      await tester.pumpAndSettle();
      expect(
        GoRouterState.of(
          tester.element(find.byType(MobileMethodSelectionScreen)),
        ).uri.path,
        '/onboarding/method',
      );
      final selectionProgress = _stepsProgress(tester);
      for (final choice in [
        (key: 'mobile_import_passphrase', screen: MobileImportScreen),
        (
          key: 'mobile_welcome_link_desktop',
          screen: MobileWalletLinkIntroScreen,
        ),
        (key: 'mobile_import_hardware', screen: MobileHardwareSelectionScreen),
      ]) {
        await tester.tap(find.byKey(ValueKey(choice.key)));
        await tester.pumpAndSettle();
        expect(find.byType(choice.screen), findsOneWidget);
        if (choice.screen == MobileImportScreen) {
          expect(_stepsProgress(tester), greaterThan(selectionProgress));
        }
        await tester.tap(find.bySemanticsLabel('Back'));
        await tester.pumpAndSettle();
        expect(find.byType(MobileMethodSelectionScreen), findsOneWidget);
        expect(_stepsProgress(tester), selectionProgress);
      }
      await tester.tap(find.bySemanticsLabel('Back'));
      await tester.pumpAndSettle();
      final welcome = find.byKey(const ValueKey('mobile_welcome_get_started'));
      expect(GoRouterState.of(tester.element(welcome)).uri.path, entry);
      expect(
        find.byKey(const ValueKey('mobile_welcome_redeem_card')),
        findsOneWidget,
      );
    });
  }

  testWidgets('add-account Welcome offers Gift Card and returns home', (
    tester,
  ) async {
    await pump(tester, location: '/add-account');
    expect(find.text('Activate gift card'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_welcome_redeem_card')),
      findsOneWidget,
    );
    await tester.tap(find.bySemanticsLabel('Back'));
    await tester.pumpAndSettle();
    expect(find.text('home-route'), findsOneWidget);
  });

  testWidgets('add-account Welcome goes back to the screen that opened it', (
    tester,
  ) async {
    // Settings → Accounts pushes Add account; Back returns to Accounts
    // instead of jumping to the Home tab.
    await pump(tester, location: '/accounts');
    unawaited(
      GoRouter.of(
        tester.element(find.text('accounts-route')),
      ).push('/add-account'),
    );
    await tester.pumpAndSettle();
    expect(find.text('Activate gift card'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Back'));
    await tester.pumpAndSettle();
    expect(find.text('accounts-route'), findsOneWidget);
    expect(find.text('home-route'), findsNothing);
  });

  testWidgets('reduced motion uses the poster at the Figma video slot', (
    tester,
  ) async {
    await pump(tester);
    final poster = find.byWidgetPredicate(
      (widget) =>
          widget is Image &&
          widget.image is AssetImage &&
          (widget.image as AssetImage).assetName == kMobileWelcomePosterAsset,
    );
    expect(poster, findsOneWidget);
    expect(tester.getSize(poster).width, 394);
  });

  for (final entry in ['/welcome', '/add-account']) {
    testWidgets('$entry adapts its composition without replacing route state', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(466, 678);
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(_app(initialLocation: entry));
      await tester.pumpAndSettle();
      final welcomeState = tester.state(find.byType(MobileWelcomeScreen));
      final originalButton = tester.getRect(
        find.byKey(const ValueKey('mobile_welcome_get_started')),
      );

      tester.view.physicalSize = const Size(951, 669);
      await tester.pumpAndSettle();
      expect(
        tester.state(find.byType(MobileWelcomeScreen)),
        same(welcomeState),
      );
      final image = tester.widget<Image>(find.byType(Image).first);
      expect(
        (image.image as AssetImage).assetName,
        kLandscapeWelcomePosterAsset,
      );
      final art = tester.getSize(find.byWidget(image));
      expect(art.height, 669);
      expect(art.width / art.height, closeTo(16 / 9, 0.0001));
      for (final key in [
        'mobile_welcome_get_started',
        'mobile_welcome_import',
        'mobile_welcome_redeem_card',
      ]) {
        final rect = tester.getRect(find.byKey(ValueKey(key)));
        expect(rect.width, closeTo(240, 1e-8));
        expect(rect.right, lessThan(420));
        expect(rect.bottom, lessThanOrEqualTo(669));
        expect(rect.top, greaterThanOrEqualTo(0));
      }
      expect(tester.takeException(), isNull);

      tester.view.physicalSize = const Size(466, 678);
      await tester.pumpAndSettle();
      expect(
        tester.state(find.byType(MobileWelcomeScreen)),
        same(welcomeState),
      );
      expect(
        tester.getRect(
          find.byKey(const ValueKey('mobile_welcome_get_started')),
        ),
        originalButton,
      );

      // The expanded composition keeps the same onboarding entry and return.
      tester.view.physicalSize = const Size(951, 669);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('mobile_welcome_import')));
      await tester.pumpAndSettle();
      expect(find.byType(MobileMethodSelectionScreen), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Back'));
      await tester.pumpAndSettle();
      expect(
        GoRouterState.of(
          tester.element(find.byType(MobileWelcomeScreen)),
        ).uri.path,
        entry,
      );
    });
  }

  testWidgets('wide short windows can scroll to the final welcome action', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(951, 320);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(_app(initialLocation: '/add-account'));
    await tester.pumpAndSettle();
    final gift = find.byKey(const ValueKey('mobile_welcome_redeem_card'));
    await tester.ensureVisible(gift);
    await tester.pumpAndSettle();
    expect(tester.getRect(gift).bottom, lessThanOrEqualTo(320));
    expect(tester.takeException(), isNull);
    await tester.tap(gift);
    await tester.pumpAndSettle();
    expect(
      GoRouterState.of(
        tester.element(find.byType(GiftClaimScreen)),
      ).uri.queryParameters['addAccount'],
      'true',
    );
  });

  testWidgets('composition and corner controls honor available safe width', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(650, 500);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(_app(padding: const EdgeInsets.only(right: 120)));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<MobileWelcomeBackdrop>(find.byType(MobileWelcomeBackdrop))
          .landscape,
      isFalse,
    );

    tester.view.physicalSize = const Size(951, 669);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<MobileWelcomeBackdrop>(find.byType(MobileWelcomeBackdrop))
          .landscape,
      isTrue,
    );
    expect(
      tester
          .getRect(
            find.byKey(const ValueKey('mobile_welcome_network_settings')),
          )
          .right,
      lessThanOrEqualTo(951 - 120),
    );
    expect(tester.takeException(), isNull);
  });

  for (final sample in [
    (size: const Size(690, 829), wide: false),
    (size: const Size(800, 800), wide: false),
    (size: const Size(829, 690), wide: true),
    (size: const Size(700, 600), wide: true),
    (size: const Size(568, 400), wide: true),
  ]) {
    testWidgets('welcome uses the common window ratio at ${sample.size}', (
      tester,
    ) async {
      tester.view.physicalSize = sample.size;
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(_app(initialLocation: '/add-account'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<MobileWelcomeBackdrop>(find.byType(MobileWelcomeBackdrop))
            .landscape,
        sample.wide,
      );
      expect(tester.takeException(), isNull);
      if (sample.wide) {
        expect(
          tester
              .getSize(find.byKey(const ValueKey('mobile_welcome_import')))
              .width,
          closeTo(240, 1e-8),
        );
      }
    });
  }

  testWidgets('keyboard resize preserves the portrait welcome composition', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(690, 829);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      _app(
        initialLocation: '/add-account',
        viewInsets: const EdgeInsets.only(bottom: 500),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<MobileWelcomeBackdrop>(find.byType(MobileWelcomeBackdrop))
          .landscape,
      isFalse,
    );
    expect(tester.takeException(), isNull);
  });

  for (final theme in {
    'light': AppThemeData.light,
    'dark': AppThemeData.dark,
  }.entries) {
    testWidgets('keyboard focus keeps the fixed dark palette (${theme.key})', (
      tester,
    ) async {
      await pump(tester, theme: theme.value);
      for (final key in [
        'mobile_welcome_get_started',
        'mobile_welcome_import',
      ]) {
        final target = find.byKey(ValueKey(key));
        final label = find
            .descendant(of: target, matching: find.byType(Text))
            .first;
        Focus.of(tester.element(label)).requestFocus();
        await tester.pumpAndSettle();
        final opacity = find.descendant(
          of: target,
          matching: find.byType(AnimatedOpacity),
        );
        expect(tester.widget<AnimatedOpacity>(opacity).opacity, 1);
        final ring = tester.widget<DecoratedBox>(
          find.descendant(of: opacity, matching: find.byType(DecoratedBox)),
        );
        expect(
          ((ring.decoration as ShapeDecoration).shape as OutlinedBorder)
              .side
              .color,
          WelcomeButtonTokens.focusRing,
        );
      }
    });
  }

  testWidgets('touch feedback retains label contrast and cancels cleanly', (
    tester,
  ) async {
    await pump(tester);
    for (final entry in {
      'Get started': WelcomeButtonTokens.accentLabel,
      'Import wallet': WelcomeButtonTokens.secondaryLabel,
      'Activate gift card': WelcomeButtonTokens.accentLabel,
    }.entries) {
      final label = find.text(entry.key);
      final gesture = await tester.startGesture(tester.getCenter(label));
      await tester.pump(const Duration(milliseconds: 200));
      expect(
        DefaultTextStyle.of(tester.element(label)).style.color,
        entry.value,
      );
      await gesture.cancel();
      await tester.pumpAndSettle();
      expect(find.text('Shielded\nby default'), findsOneWidget);
    }
  });

  group('language', () {
    Future<void> pumpWelcome(
      WidgetTester tester, {
      List<Override> extraOverrides = const [],
      String location = '/welcome',
    }) async {
      tester.view.physicalSize = const Size(393, 852);
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        _app(initialLocation: location, extraOverrides: extraOverrides),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('no language button while English is the only language', (
      tester,
    ) async {
      await pumpWelcome(
        tester,
        extraOverrides: [
          availableAppLanguagesProvider.overrideWithValue(const [
            AppLanguage.en,
          ]),
        ],
      );

      expect(
        find.byKey(const ValueKey('mobile_welcome_language')),
        findsNothing,
      );
    });

    testWidgets('the language button opens the sheet and saves the choice', (
      tester,
    ) async {
      final saved = <AppLanguage>[];
      await pumpWelcome(
        tester,
        extraOverrides: languagePreviewOverrides(saved),
      );

      final button = find.byKey(const ValueKey('mobile_welcome_language'));
      expect(tester.getSize(button).height, greaterThanOrEqualTo(44));
      await tester.tap(button);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('mobile_language_option_zh')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('mobile_language_update')));
      await tester.pumpAndSettle();

      expect(saved, [AppLanguage.zh]);
    });
  });
}
