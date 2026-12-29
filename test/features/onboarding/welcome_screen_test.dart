import 'dart:async';

import 'dart:ui' show Size, Offset, SemanticsAction, Tristate;

import 'package:flutter/material.dart' show MaterialApp, TextButton;
import 'package:flutter/services.dart'
    show FontLoader, rootBundle, LogicalKeyboardKey;
import 'package:flutter/widgets.dart'
    show
        BorderRadius,
        BoxDecoration,
        DecoratedBox,
        Focus,
        Text,
        ValueKey,
        Widget;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/storage/enhance_pir_preference_store.dart';
import 'package:zcash_wallet/src/providers/app_language_provider.dart';
import 'package:zcash_wallet/src/providers/enhance_pir_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/frb_generated.dart';

import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/features/onboarding/welcome.dart';
import 'package:zcash_wallet/src/providers/network_privacy_provider.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import '../../fakes/fake_app_language_notifier.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  final api = _PrivacyApi();
  setUpAll(() async {
    await _loadAppFonts();
    RustLib.initMock(api: api);
  });
  tearDownAll(RustLib.dispose);
  setUp(() => api.enabled.clear());

  testWidgets('only seven consecutive tagline taps unlock Vault', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(_welcomeScreen());
    final tagline = find.text('Shielded\nby default');
    final toast = find.text('Vizor Vault beta enabled.');
    for (var i = 0; i < 6; i++) {
      await tester.tap(tagline);
    }
    await tester.pump(const Duration(seconds: 2));
    await tester.tap(tagline);
    await tester.pump();
    expect(toast, findsNothing);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.containsKey('vizor_vault_beta'), isFalse);
    for (var i = 0; i < 6; i++) {
      await tester.tap(tagline);
    }
    await tester.pumpAndSettle();
    expect(toast, findsOneWidget);
    expect(prefs.getBool('vizor_vault_beta'), isTrue);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
  });

  testWidgets('hides Back on first wallet creation entry', (tester) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(_welcomeScreen());

    expect(find.text('Back'), findsNothing);
    expect(find.text('Get started'), findsOneWidget);
    expect(find.text('Import wallet'), findsOneWidget);
    expect(find.text('Activate gift card'), findsOneWidget);
  });

  testWidgets('Gift activation is an enabled action', (tester) async {
    final semantics = tester.ensureSemantics();
    try {
      await _setDesktopViewport(tester);
      await tester.pumpWidget(_welcomeScreen());
      final node = tester.getSemantics(
        find.byKey(const ValueKey('welcome_redeem_card_button')),
      );
      expect(node.flagsCollection.isButton, isTrue);
      expect(node.flagsCollection.isEnabled, Tristate.isTrue);
      expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('shows endpoint settings on first wallet creation entry', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(_welcomeScreen());

    expect(
      find.byKey(const ValueKey('welcome_endpoint_settings_button')),
      findsOneWidget,
    );
  });

  testWidgets('keeps endpoint settings visible over the light hero', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(_welcomeScreen());

    final button = find.byKey(
      const ValueKey('welcome_endpoint_settings_button'),
    );
    expect(tester.getSize(button), const Size(32, 32));

    final decoratedBox = tester.widget<DecoratedBox>(
      find.descendant(of: button, matching: find.byType(DecoratedBox)),
    );
    final icon = tester.widget<AppIcon>(
      find.descendant(of: button, matching: find.byType(AppIcon)),
    );

    expect(
      (decoratedBox.decoration as BoxDecoration).color,
      AppBackgroundColors.light.neutralScrim,
    );
    expect(icon.color, AppIconColors.light.inverse);
  });

  testWidgets('does not show placeholder legal links', (tester) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(_welcomeScreen());

    expect(find.text('Terms'), findsNothing);
    expect(find.text('Privacy'), findsNothing);

    final footerSpace = find.byKey(
      const ValueKey('welcome_legal_footer_space'),
    );
    expect(footerSpace, findsNothing);
  });

  testWidgets('opens endpoint settings modal from welcome', (tester) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(_welcomeScreen());

    await tester.tap(
      find.byKey(const ValueKey('welcome_endpoint_settings_button')),
    );
    await tester.pump();

    expect(
      find.byKey(const ValueKey('welcome_endpoint_settings_modal')),
      findsOneWidget,
    );
    expect(find.text('Network settings'), findsOneWidget);
    expect(find.text('Privacy'), findsOneWidget);
    expect(find.text('Use Tor'), findsOneWidget);
    expect(find.text('Direct'), findsOneWidget);
    expect(find.text('Custom endpoint'), findsOneWidget);
    expect(find.text('Update endpoint'), findsOneWidget);

    final surface = tester.widget<DecoratedBox>(
      find.byKey(const ValueKey('network_privacy_surface')),
    );
    final decoration = surface.decoration as BoxDecoration;
    expect(decoration.borderRadius, BorderRadius.circular(AppRadii.large));
    expect(decoration.boxShadow, hasLength(4));
    expect(
      tester.getSize(
        find.byKey(const ValueKey('network_privacy_toggle_track')),
      ),
      const Size(44, 20),
    );
  });

  testWidgets('uses the darker modal layer in dark mode', (tester) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(_welcomeScreen(theme: AppThemeData.dark));

    await tester.tap(
      find.byKey(const ValueKey('welcome_endpoint_settings_button')),
    );
    await tester.pump();

    final panel = tester.widget<DecoratedBox>(
      find.byKey(const ValueKey('network_settings_panel_surface')),
    );
    final panelDecoration = panel.decoration as BoxDecoration;
    expect(panelDecoration.color, AppThemeData.dark.colors.background.window);

    final privacySurface = tester.widget<DecoratedBox>(
      find.byKey(const ValueKey('network_privacy_surface')),
    );
    final privacyDecoration = privacySurface.decoration as BoxDecoration;
    expect(privacyDecoration.color, AppThemeData.dark.colors.background.ground);
    expect(privacyDecoration.border, isNull);
  });

  testWidgets(
    'welcome network settings can enable Tor before wallet creation',
    (tester) async {
      final calls = <bool>[];
      await _setDesktopViewport(tester);
      await tester.pumpWidget(_welcomeScreen(networkPrivacyCalls: calls));

      await tester.tap(
        find.byKey(const ValueKey('welcome_endpoint_settings_button')),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('network_privacy_toggle')));
      await tester.pump();

      expect(calls, [true]);
    },
  );

  testWidgets('private queries commit before welcome can be dismissed', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final store = _PrivacyStore()..pending = Completer<void>();
    final torCalls = <bool>[];
    await tester.pumpWidget(
      _welcomeScreen(privacyStore: store, networkPrivacyCalls: torCalls),
    );
    await tester.tap(
      find.byKey(const ValueKey('welcome_endpoint_settings_button')),
    );
    await tester.pump();
    final toggle = find.byKey(const ValueKey('settings_enhance_pir_toggle'));
    expect(find.text('Private queries'), findsOneWidget);
    await tester.tap(toggle);
    await tester.pump();
    expect(find.text('Changing setting…'), findsOneWidget);
    expect(find.bySemanticsLabel('Close endpoint settings'), findsNothing);
    expect(api.enabled, isEmpty);
    final createFocus = Focus.of(tester.element(find.text('Get started')));
    expect(createFocus.canRequestFocus, isFalse);
    createFocus.requestFocus();
    await tester.pump();
    expect(createFocus.hasFocus, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.tapAt(const Offset(10, 10));
    await tester.pump();
    expect(
      find.byKey(const ValueKey('welcome_endpoint_settings_modal')),
      findsOneWidget,
    );
    store.pending!.complete();
    await tester.pumpAndSettle();
    expect(store.value, isTrue);
    expect(api.enabled, [true]);
    expect(torCalls, isEmpty);
    expect(find.text('On'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(
      find.byKey(const ValueKey('welcome_endpoint_settings_modal')),
      findsNothing,
    );
    await tester.tap(
      find.byKey(const ValueKey('welcome_endpoint_settings_button')),
    );
    await tester.pump();
    expect(find.text('On'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('network_privacy_toggle')));
    await tester.pump();
    expect(torCalls, [true]);
    expect(api.enabled, [true]);
    expect(find.text('On'), findsOneWidget);
  });

  testWidgets('failed private preference stays off and can be retried', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final store = _PrivacyStore()..fail = true;
    await tester.pumpWidget(_welcomeScreen(privacyStore: store));
    await tester.tap(
      find.byKey(const ValueKey('welcome_endpoint_settings_button')),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('settings_enhance_pir_toggle')));
    await tester.pumpAndSettle();
    expect(find.text('Setting unchanged. Try again.'), findsOneWidget);
    expect(find.text('Off'), findsOneWidget);
    expect(api.enabled, isEmpty);
    store.fail = false;
    await tester.tap(find.byKey(const ValueKey('settings_enhance_pir_toggle')));
    await tester.pumpAndSettle();
    expect(find.text('On'), findsOneWidget);
    expect(api.enabled, [true]);
  });

  testWidgets('private queries are hidden on an unsupported network', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(_welcomeScreen(privacyAvailable: false));
    await tester.tap(
      find.byKey(const ValueKey('welcome_endpoint_settings_button')),
    );
    await tester.pump();
    expect(find.text('Private queries'), findsNothing);
    expect(find.text('Use Tor'), findsOneWidget);
  });

  testWidgets('network panel scrolls in a short desktop window', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1080, 520));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_welcomeScreen());
    await tester.tap(
      find.byKey(const ValueKey('welcome_endpoint_settings_button')),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    final warning = find.textContaining(
      'If the endpoint is configured wrong',
      findRichText: true,
    );
    await tester.ensureVisible(warning);
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(
      tester.getBottomRight(find.text('Update endpoint')).dy,
      lessThan(520),
    );
  });

  testWidgets('shows Back when adding an account to an existing wallet', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(_welcomeScreen(showBackButton: true));

    expect(find.text('Back'), findsOneWidget);
    expect(find.text('Activate gift card'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('welcome_endpoint_settings_button')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('welcome_import_wallet_button')),
      findsOneWidget,
    );
  });

  testWidgets('Back returns to the pushed accounts route', (tester) async {
    await _setDesktopViewport(tester);
    final router = GoRouter(
      initialLocation: '/accounts',
      routes: [
        GoRoute(path: '/home', builder: (_, _) => const Text('Home')),
        GoRoute(
          path: '/accounts',
          builder: (context, _) => TextButton(
            onPressed: () => context.push('/add-account'),
            child: const Text('Open add account'),
          ),
        ),
        GoRoute(
          path: '/add-account',
          builder: (_, _) => const WelcomeScreen(
            showBackButton: true,
            animateBackground: false,
          ),
        ),
      ],
    );

    await tester.pumpWidget(_welcomeRouter(router));
    await tester.tap(find.text('Open add account'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Back'));
    await tester.pumpAndSettle();

    expect(find.text('Open add account'), findsOneWidget);
    expect(find.text('Home'), findsNothing);
  });

  group('language', () {
    testWidgets('no language button while English is the only language', (
      tester,
    ) async {
      await tester.pumpWidget(
        _welcomeScreen(
          extraOverrides: [
            availableAppLanguagesProvider.overrideWithValue(const [
              AppLanguage.en,
            ]),
          ],
        ),
      );
      await tester.pump();

      expect(
        find.byKey(const ValueKey('welcome_language_button')),
        findsNothing,
      );
    });

    testWidgets('the add-account Welcome has no language button', (
      tester,
    ) async {
      await tester.pumpWidget(
        _welcomeScreen(
          showBackButton: true,
          extraOverrides: languagePreviewOverrides([]),
        ),
      );
      await tester.pump();

      expect(
        find.byKey(const ValueKey('welcome_language_button')),
        findsNothing,
      );
    });

    testWidgets('the language button opens the picker and applies on Update', (
      tester,
    ) async {
      final saved = <AppLanguage>[];
      await tester.pumpWidget(
        _welcomeScreen(extraOverrides: languagePreviewOverrides(saved)),
      );
      await tester.pump();

      final button = find.byKey(const ValueKey('welcome_language_button'));
      expect(
        find.descendant(of: button, matching: find.text('English')),
        findsOneWidget,
      );
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('welcome_language_modal')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('language_option_ko')));
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('account_modal_action_button')),
      );
      await tester.pumpAndSettle();

      expect(saved, [AppLanguage.ko]);
      expect(
        find.byKey(const ValueKey('welcome_language_modal')),
        findsNothing,
      );
    });
  });
}

Future<void> _loadAppFonts() async {
  final youngSerif = FontLoader('Young Serif')
    ..addFont(rootBundle.load('assets/fonts/YoungSerif-Regular.ttf'));
  final geist = FontLoader('Geist')
    ..addFont(rootBundle.load('assets/fonts/Geist-Regular.ttf'))
    ..addFont(rootBundle.load('assets/fonts/Geist-Medium.ttf'));

  await Future.wait([youngSerif.load(), geist.load()]);
}

Future<void> _setDesktopViewport(WidgetTester tester) async {
  await tester.binding.setSurfaceSize(const Size(1280, 900));
  addTearDown(() async {
    await tester.binding.setSurfaceSize(null);
  });
}

Widget _welcomeScreen({
  bool showBackButton = false,
  List<bool>? networkPrivacyCalls,
  AppThemeData theme = AppThemeData.light,
  _PrivacyStore? privacyStore,
  bool privacyAvailable = true,
  List<Override> extraOverrides = const [],
}) {
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
      enhancePirAvailableProvider.overrideWithValue(privacyAvailable),
      enhancePirPreferenceStoreProvider.overrideWithValue(
        privacyStore ?? _PrivacyStore(),
      ),
      enhancePirBackgroundSinkProvider.overrideWithValue((_) async {}),
      transparentOptOutStoreProvider.overrideWithValue(_NoOptOutStore()),
      // No wallet exists before onboarding; nothing to reconcile.
      transparentPolicyReconcilerProvider.overrideWithValue((_) async => null),
      syncProvider.overrideWith(_OnboardingSync.new),
      networkPrivacyProvider.overrideWith(
        () => _FakeNetworkPrivacyNotifier(networkPrivacyCalls ?? <bool>[]),
      ),
      ...extraOverrides,
    ],
    child: MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      home: AppTheme(
        data: theme,
        child: WelcomeScreen(
          showBackButton: showBackButton,
          animateBackground: false,
        ),
      ),
    ),
  );
}

class _FakeNetworkPrivacyNotifier extends NetworkPrivacyNotifier {
  _FakeNetworkPrivacyNotifier(this.calls);

  final List<bool> calls;

  @override
  NetworkPrivacyState build() => const NetworkPrivacyState.off();

  @override
  Future<void> setTorEnabled(bool enabled) async {
    calls.add(enabled);
  }
}

Widget _welcomeRouter(GoRouter router) {
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
    ],
    child: MaterialApp.router(
      localizationsDelegates: appLocalizationsDelegates,
      routerConfig: router,
      builder: (_, child) => AppTheme(data: AppThemeData.light, child: child!),
    ),
  );
}

class _PrivacyApi extends RustLibApi {
  final enabled = <bool>[];
  @override
  void crateApiSyncSetEnhancePirEnabled({required bool enabled}) =>
      this.enabled.add(enabled);
  @override
  void crateApiSyncSetEnhancePirPreferenceConfirmed({
    required bool confirmed,
  }) {}
  @override
  bool crateApiSyncIsSyncRunning() => false;
  @override
  bool crateApiSyncIsMempoolObserverRunning() => false;

  /// Accepts the receiver-round cancellation the sync notifier sends.
  @override
  void crateApiOneTimeIvkCancelSwapRecovery({required bool accountSwitch}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PrivacyStore implements EnhancePirPreferenceStore {
  bool? value;
  bool fail = false;
  Completer<void>? pending;
  @override
  Future<bool?> readEnabled() async => value;
  @override
  Future<void> writeEnabled(bool enabled) async {
    if (pending != null) await pending!.future;
    if (fail) throw StateError('storage unavailable');
    value = enabled;
  }
}

class _OnboardingSync extends SyncNotifier {
  @override
  Future<SyncState> build() async => SyncState();
  @override
  void startSync({int? latestTipHeight}) => fail('No wallet exists to sync');
}

class _NoOptOutStore implements TransparentOptOutStore {
  bool pending = false;

  @override
  Future<bool> readPending() async => pending;

  @override
  Future<void> writePending(bool value) async => pending = value;
}
