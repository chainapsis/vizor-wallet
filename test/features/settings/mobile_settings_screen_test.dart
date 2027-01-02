@Tags(['mobile'])
library;

import 'dart:async';

import 'package:zcash_wallet/src/features/migration/models/pool_crossing.dart';
import 'package:zcash_wallet/src/features/migration/screens/mobile/mobile_ironwood_migration_flow_screen.dart';
import 'package:zcash_wallet/src/providers/pq_discovery_provider.dart';
import 'package:zcash_wallet/src/providers/post_quantum_activation_provider.dart';

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/app_version_config.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/layout/mobile/app_mobile_sheet.dart';
import 'package:zcash_wallet/src/core/layout/mobile/app_mobile_shell.dart';
import 'package:zcash_wallet/src/core/layout/mobile/app_mobile_tab_bar.dart';
import 'package:zcash_wallet/src/core/profile_pictures.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/features/settings/widgets/near_swap_privacy_info.dart';
import 'package:zcash_wallet/src/features/settings/widgets/pq_discovery_setting.dart';
import 'package:zcash_wallet/src/features/settings/widgets/swap_history_check_control.dart';
import 'package:zcash_wallet/src/core/widgets/app_profile_picture.dart';
import 'package:zcash_wallet/src/core/widgets/mobile/mobile_list_row.dart';
import 'package:zcash_wallet/src/core/widgets/mobile/mobile_surface_card.dart';
import 'package:zcash_wallet/src/features/onboarding/shared/onboarding_welcome_art.dart';
import 'package:zcash_wallet/src/features/payment_links/providers/payment_link_cards_provider.dart';
import 'package:zcash_wallet/src/core/widgets/mobile/mobile_section.dart';
import 'package:zcash_wallet/src/features/settings/screens/mobile/mobile_settings_screen.dart';
import 'package:zcash_wallet/src/features/settings/settings_focus.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/hide_balance_on_unlock_provider.dart';
import 'package:zcash_wallet/src/providers/privacy_mode_provider.dart';
import '../../fakes/fake_pq_discovery_notifier.dart';
import '../../fakes/fake_hide_balance_on_unlock_notifier.dart';
import 'package:zcash_wallet/src/providers/app_language_provider.dart';
import 'package:zcash_wallet/src/providers/biometric_unlock_provider.dart';
import 'package:zcash_wallet/src/providers/enhance_pir_provider.dart';
import 'package:zcash_wallet/src/providers/swap_past_swaps_check_provider.dart';
import 'package:zcash_wallet/src/providers/network_privacy_provider.dart';
import 'package:zcash_wallet/src/providers/sync_keep_awake_provider.dart';
import 'package:zcash_wallet/src/providers/flip_to_hide_balance_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/providers/swap_history_check_provider.dart';
import 'package:zcash_wallet/src/providers/theme_mode_provider.dart';
import 'package:zcash_wallet/src/services/biometric_unlock.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';

import '../../fakes/fake_sync_notifier.dart';
import '../../figma_compare/figma_compare_font_loader.dart';
import '../../fakes/fake_app_language_notifier.dart';

import 'package:zcash_wallet/l10n/app_localizations.dart';

import '../../support/test_l10n.dart';
import 'orchard_settings_flow.dart';
import 'pir_endpoint_flow.dart';

final _en = lookupAppLocalizations(const Locale('en'));

const _accountState = AccountState(
  accounts: [
    AccountInfo(
      uuid: 'account-1',
      name: 'John',
      order: 0,
      profilePictureId: kDefaultProfilePictureId,
    ),
  ],
  activeAccountUuid: 'account-1',
  activeAddress: 'u1settingsaddress',
);

const _keystoneAccountState = AccountState(
  accounts: [
    AccountInfo(
      uuid: 'account-1',
      name: 'Keystone',
      order: 0,
      profilePictureId: kDefaultProfilePictureId,
      isHardware: true,
    ),
  ],
  activeAccountUuid: 'account-1',
  activeAddress: 'u1settingsaddress',
);

const _ledgerAccountState = AccountState(
  accounts: [
    AccountInfo(
      uuid: 'account-1',
      name: 'Ledger',
      order: 0,
      profilePictureId: kDefaultProfilePictureId,
      isHardware: true,
      hardwareSignerKind: HardwareSignerKind.ledger,
    ),
  ],
  activeAccountUuid: 'account-1',
  activeAddress: 'u1settingsaddress',
);

AppBootstrapState _bootstrap({
  AccountState accountState = _accountState,
  String network = 'main',
  bool enhancePirEnabled = false,
  bool nearSwapPrivacyEnabled = false,
}) => AppBootstrapState(
  initialLocation: '/settings',
  initialAccountState: accountState,
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: network,
  rpcEndpointConfig: defaultRpcEndpointConfig(network),
  themeMode: ThemeMode.dark,
  privacyModeEnabled: false,
  isPasswordConfigured: true,
  isUnlocked: true,
  passwordRotationRecoveryFailed: false,
  enhancePirEnabled: enhancePirEnabled,
  nearSwapPrivacyEnabled: nearSwapPrivacyEnabled,
);

/// Skips the secure-storage write so theme selection works without a
/// platform channel in widget tests.
class _FakeThemeModeNotifier extends ThemeModeNotifier {
  @override
  Future<void> set(ThemeMode mode) async {
    state = mode;
  }
}

class _FakeBiometricNotifier extends BiometricUnlockNotifier {
  _FakeBiometricNotifier(this.initialState);

  final BiometricUnlockState initialState;
  int disableCount = 0;

  @override
  Future<BiometricUnlockState> build() async => initialState;

  @override
  Future<void> disable() async {
    disableCount++;
    final current = state.value ?? initialState;
    state = AsyncData(current.copyWith(enabled: false));
  }
}

class _FakeFlipToHideNotifier extends FlipToHideBalanceNotifier {
  bool? lastEnabled;

  @override
  Future<void> set(bool enabled) async {
    lastEnabled = enabled;
    state = enabled;
  }
}

class _FakeSyncKeepAwakeNotifier extends SyncKeepAwakeNotifier {
  _FakeSyncKeepAwakeNotifier([
    this.initialState = const SyncKeepAwakeSettings(
      enabled: false,
      promptSeen: false,
    ),
  ]);

  final SyncKeepAwakeSettings initialState;
  bool? lastEnabled;
  bool? lastMarkPromptSeen;

  @override
  SyncKeepAwakeSettings build() => initialState;

  @override
  Future<void> setEnabled(bool enabled, {bool markPromptSeen = true}) async {
    lastEnabled = enabled;
    lastMarkPromptSeen = markPromptSeen;
    state = state.copyWith(
      enabled: enabled,
      promptSeen: markPromptSeen ? true : null,
    );
  }
}

/// Finds the swap history check at the end of the NEAR swap privacy
/// explanation.
final _historyCheck = find.byKey(
  const ValueKey('near_swap_privacy_history_check'),
);

/// Opens the NEAR swap privacy explanation from its info button in Settings
/// and finds the sheet.
Future<Finder> _openNearSwapPrivacyInfo(WidgetTester tester) async {
  final info = find.byKey(const ValueKey('near_swap_privacy_learn_more'));
  await tester.scrollUntilVisible(info, 200);
  await tester.ensureVisible(info);
  await tester.pumpAndSettle();
  await tester.tap(info);
  await tester.pumpAndSettle();
  return find.byKey(const ValueKey('near_swap_privacy_info_sheet'));
}

Widget _app({
  AccountState accountState = _accountState,
  BiometricUnlockState? biometric,
  BiometricUnlockNotifier Function()? biometricNotifier,
  _FakeSyncKeepAwakeNotifier? syncKeepAwakeNotifier,
  NetworkPrivacyState? networkPrivacyState,
  List<bool>? networkPrivacyCalls,
  AppThemeData? themeData,
  bool withTabBar = false,
  double textScale = 1,
  GoRouter? router,
  String network = 'main',
  bool enhancePirEnabled = false,
  bool nearSwapPrivacyEnabled = false,
  EnhancePirNotifier Function()? enhancePir,
  bool walletTransparentPrivate = false,
  List<Override> extraOverrides = const [],
}) {
  Widget themedBuilder(BuildContext context, Widget? child) => AppTheme(
    data: themeData ?? AppThemeData.dark,
    child: MediaQuery(
      data: MediaQuery.of(
        context,
      ).copyWith(textScaler: TextScaler.linear(textScale)),
      child: child!,
    ),
  );
  final app = router == null
      ? MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          builder: themedBuilder,
          home: withTabBar
              ? AppMobileShell(
                  body: const MobileSettingsScreen(),
                  tabBar: AppMobileTabBar(
                    items: const [
                      AppMobileTabItem(iconName: AppIcons.home, label: 'Home'),
                      AppMobileTabItem(
                        iconName: AppIcons.cog,
                        label: 'Settings',
                      ),
                    ],
                    currentIndex: 1,
                    onSelect: (_) {},
                  ),
                )
              : const MobileSettingsScreen(),
        )
      : MaterialApp.router(
          localizationsDelegates: appLocalizationsDelegates,
          routerConfig: router,
          builder: themedBuilder,
        );
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(
        _bootstrap(
          accountState: accountState,
          network: network,
          enhancePirEnabled: enhancePirEnabled,
          nearSwapPrivacyEnabled: nearSwapPrivacyEnabled,
        ),
      ),
      if (networkPrivacyState != null)
        networkPrivacyProvider.overrideWith(
          () => _FakeNetworkPrivacyNotifier(
            networkPrivacyState,
            networkPrivacyCalls ?? <bool>[],
          ),
        ),
      syncProvider.overrideWith(() => FakeSyncNotifier(SyncState())),
      if (enhancePir != null) enhancePirProvider.overrideWith(enhancePir),
      if (walletTransparentPrivate)
        walletTransparentPrivateProvider.overrideWith(_PrivateWallet.new),
      themeModeProvider.overrideWith(_FakeThemeModeNotifier.new),
      syncKeepAwakeProvider.overrideWith(
        () => syncKeepAwakeNotifier ?? _FakeSyncKeepAwakeNotifier(),
      ),
      if (biometricNotifier != null)
        biometricUnlockProvider.overrideWith(biometricNotifier)
      else if (biometric != null)
        biometricUnlockProvider.overrideWith(
          () => _FakeBiometricNotifier(biometric),
        ),
      ...extraOverrides,
    ],
    child: app,
  );
}

/// Settings opened at the Private queries row.
class _PrivateQueriesFocus extends SettingsFocusRequest {
  @override
  SettingsFocus? build() => SettingsFocus.privateQueries;
}

/// Setting feedback fixed at `transition`.
class _Feedback extends EnhancePirTransitionNotifier {
  _Feedback(this.transition);

  final EnhancePirTransition? transition;

  @override
  EnhancePirTransition? build() => transition;
}

Widget _routedApp({
  Locale locale = const Locale('en'),
  PaymentLinkCardsLoader? cardsLoader,
  List<Override> extraOverrides = const [],
}) {
  // Mirrors the production mobile tree: /settings and /home are branches of
  // an indexed-stack shell, and /payment-links is pushed over it. Sheets go
  // to the root navigator, so a flat router would not reproduce them.
  final router = GoRouter(
    initialLocation: '/settings',
    routes: [
      pirEndpointRoute,
      StatefulShellRoute.indexedStack(
        pageBuilder: (_, state, navigationShell) =>
            NoTransitionPage(key: state.pageKey, child: navigationShell),
        branches: [
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/settings',
                pageBuilder: (_, state) => NoTransitionPage(
                  key: state.pageKey,
                  child: const MobileSettingsScreen(),
                ),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/home',
                pageBuilder: (_, state) => NoTransitionPage(
                  key: state.pageKey,
                  child: const Text('home route'),
                ),
              ),
            ],
          ),
        ],
      ),
      GoRoute(
        path: PoolCrossing.orchardToIronwood.reviewRoute,
        builder: (_, _) => const MobilePoolMigrationReviewScreen(
          crossing: PoolCrossing.orchardToIronwood,
        ),
      ),
      GoRoute(path: '/voting', builder: (_, _) => const Text('voting route')),
      GoRoute(
        path: '/accounts',
        builder: (_, _) => const Text('accounts route'),
      ),
      GoRoute(
        path: '/payment-links',
        builder: (_, state) => Text(
          state.extra is PaymentLinkCardsSnapshot
              ? 'payment links route with cards'
              : 'payment links route',
        ),
      ),
    ],
  );
  return ProviderScope(
    overrides: [
      ...extraOverrides,
      appBootstrapProvider.overrideWithValue(_bootstrap()),
      syncProvider.overrideWith(() => FakeSyncNotifier(SyncState())),
      themeModeProvider.overrideWith(_FakeThemeModeNotifier.new),
      syncKeepAwakeProvider.overrideWith(_FakeSyncKeepAwakeNotifier.new),
      paymentLinkCardsLoaderProvider.overrideWithValue(
        cardsLoader ??
            () async =>
                const PaymentLinkCardsSnapshot(created: [], received: []),
      ),
    ],
    child: MaterialApp.router(
      locale: locale,
      supportedLocales: [locale],
      localizationsDelegates: appLocalizationsDelegates,
      routerConfig: router,
      builder: (context, child) =>
          AppTheme(data: AppThemeData.dark, child: child!),
    ),
  );
}

class _FakeNetworkPrivacyNotifier extends NetworkPrivacyNotifier {
  _FakeNetworkPrivacyNotifier(this._state, this.calls);

  final NetworkPrivacyState _state;

  /// Routes requested by the card. `retry()` funnels through here too.
  final List<bool> calls;

  @override
  NetworkPrivacyState build() => _state;

  @override
  Future<void> setTorEnabled(bool enabled) async {
    calls.add(enabled);
  }
}

void main() {
  runOrchardSettingsTests(
    (overrides, locale) =>
        _routedApp(extraOverrides: overrides, locale: locale),
    const Size(393, 852),
  );
  runPirEndpointTests((overrides) => _routedApp(extraOverrides: overrides));
  testWidgets('the PQ discovery recovery screen fades where it is cut', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        home: AppTheme(
          data: AppThemeData.dark,
          child: PqDiscoveryChoiceScreen(
            onRetry: () async {},
            onSave: (_) async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final top = find.byKey(const ValueKey('mobile_scroll_edge_fade_top'));
    final bottom = find.byKey(const ValueKey('mobile_scroll_edge_fade_bottom'));
    expect(top, findsNothing);
    expect(bottom, findsOneWidget);
    await tester.ensureVisible(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(top, findsOneWidget);
  });

  testWidgets('PQ payment discovery changes in its sheet', (tester) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _app(
        extraOverrides: [
          pqDiscoveryAvailableProvider.overrideWithValue(true),
          pqDiscoveryProvider.overrideWith(FakePqDiscoveryNotifier.new),
          pqDiscoveryNoticeProvider.overrideWith((_) => null),
        ],
      ),
    );
    await tester.pumpAndSettle();
    final row = find.byKey(const ValueKey('mobile_settings_pq_discovery'));
    Finder inRow(String text) =>
        find.descendant(of: row, matching: find.text(text));
    await tester.scrollUntilVisible(row, 200);
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    expect(inRow('Full scan'), findsOneWidget);
    await tester.tap(row);
    await tester.pumpAndSettle();
    final update = find.byKey(const ValueKey('pq_discovery_update'));
    expect(tester.widget<AppButton>(update).onPressed, isNull);
    await tester.tap(find.byKey(const ValueKey('pq_discovery_option_pir')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Share your new PQ address'), findsOneWidget);
    expect(find.textContaining('Full scan or Run both'), findsOneWidget);
    expect(tester.widget<AppButton>(update).onPressed, isNotNull);
    final both = find.byKey(const ValueKey('pq_discovery_option_both'));
    await tester.ensureVisible(both);
    await tester.tap(both);
    await tester.pump();
    expect(find.textContaining('Share your new PQ address'), findsNothing);
    expect(find.textContaining('Try to use one mode'), findsOneWidget);
    expect(
      find.textContaining('Runs full scan and PIR together'),
      findsOneWidget,
    );
    await tester.ensureVisible(update);
    await tester.pumpAndSettle();
    await tester.tap(update);
    await tester.pumpAndSettle();
    expect(update, findsNothing);
    expect(inRow('Run both'), findsOneWidget);
  });

  testWidgets(
    'hide on unlock toggles independently of current balance visibility',
    (tester) async {
      final notifier = FakeHideBalanceOnUnlockNotifier();
      await tester.pumpWidget(
        _app(
          extraOverrides: [
            hideBalanceOnUnlockProvider.overrideWith(() => notifier),
          ],
        ),
      );
      await tester.pump();
      final toggle = find.byKey(
        const ValueKey('mobile_settings_hide_on_unlock_row'),
      );
      await tester.scrollUntilVisible(toggle, 200);
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(tester.element(toggle));
      expect(container.read(hideBalanceOnUnlockProvider), isFalse);
      final privacy = container.read(privacyModeProvider);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(container.read(hideBalanceOnUnlockProvider), isTrue);
      expect(container.read(privacyModeProvider), privacy);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(container.read(hideBalanceOnUnlockProvider), isFalse);
    },
  );

  testWidgets('hide on unlock save failure leaves the toggle off', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        extraOverrides: [
          hideBalanceOnUnlockProvider.overrideWith(
            () => FakeHideBalanceOnUnlockNotifier(failSave: true),
          ),
        ],
      ),
    );
    await tester.pump();
    final toggle = find.byKey(
      const ValueKey('mobile_settings_hide_on_unlock_row'),
    );
    await tester.scrollUntilVisible(toggle, 200);
    await tester.pumpAndSettle();
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(
      ProviderScope.containerOf(
        tester.element(toggle),
      ).read(hideBalanceOnUnlockProvider),
      isFalse,
    );
    expect(
      find.text(_en.settingsHideBalanceOnUnlockUpdateFailed),
      findsOneWidget,
    );
  });

  for (final active in [false, true]) {
    testWidgets('Post-quantum row follows NU8 activation: $active', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          networkPrivacyState: const NetworkPrivacyState.off(),
          extraOverrides: [postQuantumActiveProvider.overrideWithValue(active)],
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(
          const ValueKey('mobile_settings_quantum_safe_storage_row'),
          skipOffstage: false,
        ),
        active ? findsOneWidget : findsNothing,
      );
    });
  }
  group('opened at Private queries', () {
    // Settings builds its whole list, rows below the screen included.
    final row = find.byKey(
      const ValueKey('mobile_settings_enhance_pir_row'),
      skipOffstage: false,
    );
    double screenHeight(WidgetTester tester) =>
        tester.view.physicalSize.height / tester.view.devicePixelRatio;

    void expectRowOnScreen(WidgetTester tester) {
      final rect = tester.getRect(row);
      expect(rect.top, greaterThanOrEqualTo(0));
      expect(rect.bottom, lessThanOrEqualTo(screenHeight(tester)));
    }

    testWidgets('scrolls there as Settings opens', (tester) async {
      await tester.pumpWidget(
        _app(
          enhancePirEnabled: true,
          extraOverrides: [
            settingsFocusRequestProvider.overrideWith(_PrivateQueriesFocus.new),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expectRowOnScreen(tester);
      expect(
        ProviderScope.containerOf(
          tester.element(row),
        ).read(settingsFocusRequestProvider),
        isNull,
      );
    });

    testWidgets('scrolls there when Settings is already open', (tester) async {
      await tester.pumpWidget(_app(enhancePirEnabled: true));
      await tester.pumpAndSettle();
      expect(tester.getRect(row).top, greaterThan(screenHeight(tester)));

      ProviderScope.containerOf(tester.element(row))
          .read(settingsFocusRequestProvider.notifier)
          .request(SettingsFocus.privateQueries);
      await tester.pumpAndSettle();

      expectRowOnScreen(tester);
    });
  });

  testWidgets('mobile private recovery is labelled experimental', (
    tester,
  ) async {
    await tester.pumpWidget(_app(enhancePirEnabled: true));
    await tester.pump();
    final note = find.textContaining('Experimental.');
    await tester.scrollUntilVisible(note, 200);
    expect(note, findsOneWidget);
    expect(find.textContaining('suspended'), findsNothing);
    expect(find.textContaining('transparent funds'), findsOneWidget);
    expect(find.text(testL10n.settingsPrivateQueriesCopy), findsOneWidget);
  });

  for (final (platform, copy) in [
    (
      TargetPlatform.iOS,
      '${testL10n.settingsPrivateQueriesCopy} '
          '${testL10n.settingsPrivateQueriesIosNote}',
    ),
    (TargetPlatform.android, testL10n.settingsPrivateQueriesCopy),
  ]) {
    testWidgets(
      'private queries uses the shared settings copy on ${platform.name}, '
      'noting foreground-only migration confirmations on iOS',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        await tester.pumpWidget(_app(enhancePirEnabled: true));
        await tester.pump();
        final note = find.byKey(
          const ValueKey('mobile_settings_enhance_pir_description'),
        );
        await tester.scrollUntilVisible(note, 200);
        expect(tester.widget<Text>(note).data, copy);
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }

  testWidgets('the account card opens Manage accounts as a page', (
    tester,
  ) async {
    await tester.pumpWidget(_routedApp());
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('mobile_settings_account_card')),
    );
    await tester.pumpAndSettle();
    expect(find.text('accounts route'), findsOneWidget);
  });

  testWidgets('Settings always opens coinholder voting', (tester) async {
    await tester.pumpWidget(_routedApp());
    await tester.pumpAndSettle();
    final row = find.byKey(
      const ValueKey('mobile_settings_coinholder_voting_row'),
    );
    expect(row, findsOneWidget);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.text('voting route'), findsOneWidget);
  });
  setUp(() {
    // Phone-sized surface so the lazily-built list renders every group.
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    binding.platformDispatcher.views.first
      ..physicalSize = const Size(520, 1200)
      ..devicePixelRatio = 1.0;
  });

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final network in ['main', 'test', 'regtest']) {
      testWidgets(
        'Support Vizor is only visible on Android mainnet: $platform, $network',
        (tester) async {
          await tester.pumpWidget(
            _app(
              network: network,
              networkPrivacyState: const NetworkPrivacyState.off(),
            ),
          );
          await tester.pumpAndSettle();
          await tester.drag(
            find.byType(ListView).first,
            const Offset(0, -2000),
          );
          await tester.pumpAndSettle();
          final expected =
              platform == TargetPlatform.android && network == 'main'
              ? findsOneWidget
              : findsNothing;
          expect(find.text(_en.commonSupportVizor), expected);
          expect(find.text(_en.settingsSectionMisc), expected);
        },
        variant: TargetPlatformVariant.only(platform),
      );
    }

    for (final isDark in [false, true]) {
      for (final compact in [false, true]) {
        testWidgets(
          'branded version footer clears the tab bar: $platform, '
          '${isDark ? 'dark' : 'light'}, ${compact ? 'compact' : 'large text'}',
          (tester) async {
            await loadFigmaCompareFonts();
            tester.view.physicalSize = compact
                ? const Size(320, 640)
                : const Size(393, 852);
            tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
            tester.view.viewPadding = const FakeViewPadding(
              top: 47,
              bottom: 34,
            );
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetPadding);
            addTearDown(tester.view.resetViewPadding);
            final theme = isDark ? AppThemeData.dark : AppThemeData.light;
            await tester.pumpWidget(
              _app(
                themeData: theme,
                withTabBar: true,
                textScale: compact ? 1 : 1.5,
                biometric: BiometricUnlockState.initial,
                networkPrivacyState: const NetworkPrivacyState.off(),
              ),
            );
            await tester.pumpAndSettle();
            final footer = find.byKey(
              const ValueKey('mobile_settings_version'),
            );
            await tester.scrollUntilVisible(footer, 300);
            await tester.pumpAndSettle();

            final value = find.descendant(
              of: footer,
              matching: find.text('v$kVizorReleaseVersion'),
            );
            final text = tester.widget<Text>(value);
            expect(
              text.style,
              AppTypography.codeMedium.copyWith(
                color: theme.colors.text.secondary,
              ),
            );
            expect(text.maxLines, isNull, reason: 'Long versions may wrap');
            expect(
              text.overflow,
              isNull,
              reason: 'Do not truncate prereleases',
            );
            // Ordering against the last card above the footer is asserted
            // below. Rows further up (Theme) are unmounted by the scroll
            // once the privacy section carries its full set of toggles.
            expect(
              tester.getBottomLeft(footer).dy,
              lessThanOrEqualTo(
                tester.getTopLeft(find.byType(AppMobileTabBar)).dy -
                    AppSpacing.md,
              ),
            );
            expect(
              tester.getTopLeft(footer).dy -
                  tester
                      .getBottomLeft(
                        find.ancestor(
                          of: find.text(
                            platform == TargetPlatform.iOS
                                ? _en.settingsHideBalanceTitle
                                : _en.settingsSectionMisc,
                          ),
                          matching: find.byType(MobileSection),
                        ),
                      )
                      .dy,
              AppSpacing.base,
            );
            expect(
              find.ancestor(
                of: footer,
                matching: find.byType(MobileSurfaceCard),
              ),
              findsNothing,
            );
            final wordmark = find.descendant(
              of: footer,
              matching: find.byType(VizorWordmark),
            );
            expect(wordmark, findsOneWidget);
            expect(
              tester.widget<VizorWordmark>(wordmark).color,
              theme.colors.text.secondary,
            );
            expect(
              (tester.getTopLeft(wordmark).dx + tester.getTopRight(value).dx) /
                  2,
              closeTo(tester.view.physicalSize.width / 2, 0.01),
            );
            expect(
              find.descendant(
                of: footer,
                matching: find.byType(GestureDetector),
              ),
              findsNothing,
            );
            expect(find.text('About Vizor'), findsNothing);
            final semantics = tester.ensureSemantics();
            try {
              await tester.pump();
              expect(
                find.bySemanticsLabel('Vizor, version $kVizorReleaseVersion'),
                findsOneWidget,
              );
            } finally {
              semantics.dispose();
            }
            expect(tester.takeException(), isNull);
          },
          variant: TargetPlatformVariant({platform}),
        );
      }
    }
  }

  testWidgets('the Tor card reports the off route', (tester) async {
    await tester.pumpWidget(
      _app(networkPrivacyState: const NetworkPrivacyState.off()),
    );
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('mobile_settings_tor_row')),
      200,
    );
    expect(find.text('Privacy'), findsOneWidget);
    expect(find.text('Use Tor'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('mobile_settings_tor_row')),
        matching: find.text('Off'),
      ),
      findsOneWidget,
    );
    expect(
      tester
          .widget<Text>(
            find.byKey(const ValueKey('mobile_settings_tor_description')),
          )
          .data,
      contains('connect directly'),
    );
  });

  testWidgets('tapping the Tor row asks for the other route', (tester) async {
    final calls = <bool>[];
    await tester.pumpWidget(
      _app(
        networkPrivacyState: const NetworkPrivacyState.off(),
        networkPrivacyCalls: calls,
      ),
    );
    await tester.pumpAndSettle();

    final row = find.byKey(const ValueKey('mobile_settings_tor_row'));
    await tester.scrollUntilVisible(row, 200);
    await tester.ensureVisible(row);
    await tester.pump();
    await tester.tap(row);
    await tester.pumpAndSettle();

    expect(calls, [true]);
  });

  testWidgets('NEAR swap privacy explains itself', (tester) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    final description = find.byKey(
      const ValueKey('mobile_settings_near_swap_privacy_description'),
    );
    await tester.scrollUntilVisible(description, 200);
    // Private queries are off, which doesn't affect it.
    expect(find.text(testL10n.settingsNearSwapPrivacyOff), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(
          const ValueKey('mobile_settings_near_swap_privacy_sub_option'),
        ),
        matching: find.byKey(
          const ValueKey('mobile_settings_near_swap_privacy_row'),
        ),
      ),
      findsOneWidget,
      reason: 'shown as an option of Private queries',
    );

    final info = find.byKey(const ValueKey('near_swap_privacy_learn_more'));
    await tester.ensureVisible(info);
    await tester.pumpAndSettle();
    await tester.tap(info);
    await tester.pumpAndSettle();
    final sheet = find.byKey(const ValueKey('near_swap_privacy_info_sheet'));
    expect(sheet, findsOneWidget);
    expect(
      find.descendant(
        of: sheet,
        matching: find.text(testL10n.settingsNearSwapPrivacyLabel),
      ),
      findsOneWidget,
    );
    expect(find.text(testL10n.settingsNearSwapPrivacyInfoLead), findsOneWidget);
    for (final section in nearSwapPrivacyInfoSections(testL10n)) {
      expect(find.text(section.title), findsOneWidget);
      expect(find.text(section.body), findsOneWidget);
    }
    // It names what one-time Zcash addresses leave linkable, including the
    // reuse the design allows.
    expect(find.textContaining('Ethereum address you reuse'), findsOneWidget);
    expect(
      find.textContaining('expired unpaid can be used again'),
      findsOneWidget,
    );
    expect(find.textContaining('two devices'), findsOneWidget);
    expect(
      find.textContaining('Keystone and Ledger accounts use regular addresses'),
      findsOneWidget,
    );
  });

  testWidgets('NEAR swap privacy describes one-time addresses', (tester) async {
    await tester.pumpWidget(
      _app(enhancePirEnabled: true, nearSwapPrivacyEnabled: true),
    );
    await tester.pumpAndSettle();
    final description = find.byKey(
      const ValueKey('mobile_settings_near_swap_privacy_description'),
    );
    await tester.scrollUntilVisible(description, 200);
    expect(find.text(testL10n.settingsNearSwapPrivacyOn), findsOneWidget);
    expect(find.text(testL10n.settingsNearSwapPrivacyVault), findsNothing);
    expect(find.text(testL10n.settingsNearSwapPrivacyOff), findsNothing);
  });

  testWidgets('NEAR swap privacy off describes regular addresses', (
    tester,
  ) async {
    await tester.pumpWidget(_app(enhancePirEnabled: true));
    await tester.pumpAndSettle();
    final description = find.byKey(
      const ValueKey('mobile_settings_near_swap_privacy_description'),
    );
    await tester.scrollUntilVisible(description, 200);
    expect(
      tester.widget<Text>(description).data,
      testL10n.settingsNearSwapPrivacyOff,
    );
    expect(find.text(testL10n.settingsNearSwapPrivacyOn), findsNothing);
    // Checking swap history doesn't need NEAR swap privacy.
    final sheet = await _openNearSwapPrivacyInfo(tester);
    expect(sheet, findsOneWidget);
    expect(
      find.text(nearSwapPrivacyInfoSections(testL10n).last.body),
      findsOneWidget,
    );
    expect(_historyCheck, findsOneWidget);
  });

  for (final (name, own) in [
    ('while it changes', EnhancePirTransition.changing),
    ('when it fails', EnhancePirTransition.unchanged),
  ]) {
    testWidgets('NEAR swap privacy feedback shows under its own row $name', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          enhancePirEnabled: true,
          nearSwapPrivacyEnabled: true,
          extraOverrides: [
            nearSwapPrivacyTransitionProvider.overrideWith(
              () => _Feedback(own),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      final feedback = find.byKey(
        const ValueKey('mobile_settings_near_swap_privacy_transition'),
      );
      await tester.scrollUntilVisible(feedback, 200);
      expect(tester.widget<Text>(feedback).data, own.message(testL10n));
      expect(
        find.descendant(
          of: find.byKey(
            const ValueKey('mobile_settings_near_swap_privacy_sub_option'),
          ),
          matching: feedback,
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('mobile_settings_enhance_pir_transition')),
        findsNothing,
      );
    });
  }

  testWidgets('Check swap history sits where the sheet buttons go', (
    tester,
  ) async {
    // Real glyph widths, on a small phone where the explanation scrolls.
    await loadFigmaCompareFonts();
    tester.view.physicalSize = const Size(320, 568);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      _app(enhancePirEnabled: true, nearSwapPrivacyEnabled: true),
    );
    await tester.pumpAndSettle();
    final description = find.byKey(
      const ValueKey('mobile_settings_near_swap_privacy_description'),
    );
    await tester.scrollUntilVisible(description, 200);
    // Settings keeps only the toggle and its info button.
    expect(find.byType(SwapHistoryCheckControl), findsNothing);
    for (final key in [
      'settings_check_swap_history',
      'settings_cancel_swap_history',
      'settings_check_swap_history_status',
    ]) {
      expect(find.byKey(ValueKey(key)), findsNothing, reason: key);
    }

    final sheet = await _openNearSwapPrivacyInfo(tester);
    final section = find.descendant(of: sheet, matching: _historyCheck);
    expect(section, findsOneWidget);
    // Pinned below the scrolling body, so it needs no scrolling to reach.
    final body = find.descendant(
      of: sheet,
      matching: find.byType(SingleChildScrollView),
    );
    expect(find.descendant(of: body, matching: section), findsNothing);
    expect(
      find.descendant(
        of: section,
        matching: find.text(
          swapHistoryCheckStatus(testL10n, SwapHistoryCheck.idle),
        ),
      ),
      findsOneWidget,
    );
    for (final key in [
      'settings_check_swap_history',
      'settings_check_swap_history_status',
    ]) {
      expect(
        find.descendant(of: section, matching: find.byKey(ValueKey(key))),
        findsOneWidget,
        reason: key,
      );
    }
    final start = find.byKey(const ValueKey('settings_check_swap_history'));
    expect(tester.getBottomLeft(start).dy, lessThanOrEqualTo(568));
    expect(
      tester.getTopLeft(section).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(body).dy),
      reason: 'below the explanation',
    );
    // A full-width button, as sheet actions are.
    expect(tester.getSize(start).width, tester.getSize(section).width);
  });

  testWidgets('the NEAR swap privacy explanation leaves the screen in view', (
    tester,
  ) async {
    // Real glyph widths, on a phone the explanation is taller than.
    await loadFigmaCompareFonts();
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      _app(enhancePirEnabled: true, nearSwapPrivacyEnabled: true),
    );
    await tester.pumpAndSettle();

    final sheet = await _openNearSwapPrivacyInfo(tester);
    expect(
      tester.getSize(sheet).height,
      closeTo(844 * NearSwapPrivacyInfoSheet.maxHeightFactor, 0.01),
    );
    // The rest of the explanation scrolls, above the pinned history check.
    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: sheet, matching: find.byType(Scrollable)),
    );
    expect(scrollable.position.maxScrollExtent, greaterThan(0));
    final start = find.byKey(const ValueKey('settings_check_swap_history'));
    expect(tester.getBottomLeft(start).dy, lessThanOrEqualTo(844));
  });

  testWidgets('Vault keeps history checks but cannot enable one-time swaps', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        accountState: const AccountState(
          accounts: [
            AccountInfo(
              uuid: 'vault',
              name: 'Vault',
              order: 0,
              isHardware: true,
              hardwareSignerKind: HardwareSignerKind.vault,
              zip32AccountIndex: 0,
            ),
          ],
          activeAccountUuid: 'vault',
        ),
        nearSwapPrivacyEnabled: true,
        extraOverrides: [
          swapPastSwapsCheckProvider.overrideWith(_CheckingPastSwaps.new),
        ],
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.scrollUntilVisible(
      find.byKey(
        const ValueKey('mobile_settings_near_swap_privacy_description'),
      ),
      200,
    );
    expect(
      find.byKey(const ValueKey('mobile_settings_near_swap_privacy_toggle')),
      findsNothing,
    );
    expect(find.text(testL10n.settingsNearSwapPrivacyHardware), findsOneWidget);
    expect(find.text(testL10n.settingsNearSwapPrivacyVault), findsNothing);
    expect(
      find.text(testL10n.settingsNearSwapPrivacyCheckingPastSwaps),
      findsNothing,
    );
    await _openNearSwapPrivacyInfo(tester);
    expect(_historyCheck, findsOneWidget);
  });

  for (final (name, accountState) in [
    ('Keystone', _keystoneAccountState),
    ('Ledger', _ledgerAccountState),
    (
      'unavailable',
      _ledgerAccountState.copyWith(
        accounts: [
          _ledgerAccountState.accounts.first.copyWith(
            hardwareSignerKind: HardwareSignerKind.unavailable,
          ),
        ],
      ),
    ),
  ]) {
    testWidgets('NEAR swap privacy names the $name account exception', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          enhancePirEnabled: true,
          nearSwapPrivacyEnabled: true,
          accountState: accountState,
        ),
      );
      await tester.pumpAndSettle();
      final description = find.byKey(
        const ValueKey('mobile_settings_near_swap_privacy_description'),
      );
      await tester.scrollUntilVisible(description, 200);
      expect(
        find.text(testL10n.settingsNearSwapPrivacyHardware),
        findsOneWidget,
      );
      expect(find.text(testL10n.settingsNearSwapPrivacyOn), findsNothing);
      expect(
        tester
            .widget<Text>(
              find.byKey(
                const ValueKey('mobile_settings_near_swap_privacy_status'),
              ),
            )
            .data,
        testL10n.settingsNearSwapPrivacyUnavailable,
      );
      expect(
        find.byKey(const ValueKey('mobile_settings_near_swap_privacy_toggle')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('settings_check_swap_history')),
        findsNothing,
      );
    });
  }

  testWidgets('the NEAR swap privacy label fits at 320px and 130% text', (
    tester,
  ) async {
    await loadFigmaCompareFonts();
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      _app(
        enhancePirEnabled: true,
        nearSwapPrivacyEnabled: true,
        textScale: 1.3,
      ),
    );
    await tester.pumpAndSettle();
    final row = find.byKey(
      const ValueKey('mobile_settings_near_swap_privacy_row'),
    );
    await tester.scrollUntilVisible(row, 200);
    final label = find.descendant(
      of: row,
      matching: find.text(testL10n.settingsNearSwapPrivacyLabel),
    );
    expect(
      tester.renderObject<RenderParagraph>(label).didExceedMaxLines,
      isFalse,
    );
    // Even beside the same icon as on desktop.
    expect(
      tester
          .widget<AppIcon>(
            find.descendant(of: row, matching: find.byType(AppIcon)),
          )
          .name,
      AppIcons.linkOff,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('the running history check wraps at 320px and 130% text', (
    tester,
  ) async {
    await loadFigmaCompareFonts();
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      _app(
        enhancePirEnabled: true,
        nearSwapPrivacyEnabled: true,
        textScale: 1.3,
        extraOverrides: [
          swapPastSwapsCheckProvider.overrideWith(_CheckingPastSwaps.new),
        ],
      ),
    );
    // The check's loader turns from the start, so the screen never settles.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    final status = find.byKey(
      const ValueKey('near_swap_privacy_checking_past_swaps'),
    );
    await tester.scrollUntilVisible(status, 200);
    expect(
      find.descendant(
        of: status,
        matching: find.text(testL10n.settingsNearSwapPrivacyCheckingPastSwaps),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('the Tor toggle matches the keep-awake toggle', (tester) async {
    await tester.pumpWidget(
      _app(
        networkPrivacyState: const NetworkPrivacyState(
          torEnabled: true,
          status: NetworkPrivacyConnectionStatus.connected,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final torThumb = find.byKey(
      const ValueKey('mobile_settings_tor_toggle_thumb'),
    );
    final torTrack = find.byKey(const ValueKey('mobile_settings_tor_toggle'));
    await tester.scrollUntilVisible(torThumb, 200);
    expect(
      tester.getSize(torThumb),
      tester.getSize(
        find.byKey(
          const ValueKey('mobile_settings_sync_keep_awake_toggle_thumb'),
        ),
      ),
    );
    expect(
      tester.getSize(torTrack),
      tester.getSize(
        find.byKey(const ValueKey('mobile_settings_sync_keep_awake_toggle')),
      ),
    );
    expect(
      tester.getCenter(torThumb).dx,
      greaterThan(tester.getCenter(torTrack).dx),
    );

    final pirThumb = find.byKey(
      const ValueKey('mobile_settings_enhance_pir_toggle_thumb'),
    );
    final pirTrack = find.byKey(
      const ValueKey('mobile_settings_enhance_pir_toggle'),
    );
    await tester.scrollUntilVisible(pirThumb, 200);
    expect(find.text('Advanced'), findsNothing);
    expect(find.text('Private queries'), findsOneWidget);
    expect(find.text(testL10n.settingsNearSwapPrivacyLabel), findsOneWidget);
    final swapRow = tester.widget<GestureDetector>(
      find.byKey(const ValueKey('mobile_settings_near_swap_privacy_row')),
    );
    // Private queries being off doesn't stop turning it on.
    expect(swapRow.onTap, isNotNull);
    expect(tester.getSize(pirThumb), tester.getSize(torThumb));
    expect(tester.getSize(pirTrack), tester.getSize(torTrack));
  });

  testWidgets('a connected Tor route names the iOS migration exception', (
    tester,
  ) async {
    final previousPlatformOverride = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      await tester.pumpWidget(
        _app(
          networkPrivacyState: const NetworkPrivacyState(
            torEnabled: true,
            status: NetworkPrivacyConnectionStatus.connected,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('mobile_settings_tor_row')),
        200,
      );
      expect(find.text('Connected'), findsOneWidget);
      final description = tester
          .widget<Text>(
            find.byKey(const ValueKey('mobile_settings_tor_description')),
          )
          .data;
      expect(
        description,
        'Vizor uses Tor to protect your IP address. Ironwood private migration '
        'uses a direct connection while Vizor is closed. Links opened in other '
        'apps use those apps’ network settings.',
      );
    } finally {
      debugDefaultTargetPlatformOverride = previousPlatformOverride;
    }
  });

  testWidgets('private queries are hidden off mainnet', (tester) async {
    await tester.pumpWidget(_app(network: 'regtest', enhancePirEnabled: true));
    await tester.pumpAndSettle();

    expect(find.text('Private queries'), findsNothing);
    expect(
      find.byKey(const ValueKey('mobile_settings_enhance_pir_toggle')),
      findsNothing,
    );
  });

  testWidgets('off mainnet a durably private wallet can still be returned to '
      'public lookups', (tester) async {
    final enhancePir = _RecordingToggle(false);
    await tester.pumpWidget(
      _app(
        network: 'regtest',
        enhancePir: () => enhancePir,
        walletTransparentPrivate: true,
      ),
    );
    await tester.pumpAndSettle();

    final button = find.byKey(
      const ValueKey('mobile_settings_enhance_pir_row'),
    );
    // The account card and taller rows put the privacy card further down.
    await tester.scrollUntilVisible(button, 200);
    expect(
      find.byKey(const ValueKey('mobile_settings_enhance_pir_toggle')),
      findsOneWidget,
    );
    await tester.scrollUntilVisible(button, 200);
    expect(button, findsOneWidget);
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    // Turning off sends transparent lookups to the server, so it asks.
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(_turnOffSheet, findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('private_queries_turn_off_confirm')),
    );
    await tester.pumpAndSettle();
    expect(enhancePir.toggles, 1);
  });

  group('turning private queries off on mobile', () {
    Future<_RecordingToggle> tapToggle(
      WidgetTester tester, {
      required bool enabled,
      required bool walletPrivate,
    }) async {
      final enhancePir = _RecordingToggle(enabled);
      await tester.pumpWidget(
        _app(
          enhancePirEnabled: enabled,
          enhancePir: () => enhancePir,
          walletTransparentPrivate: walletPrivate,
        ),
      );
      await tester.pumpAndSettle();
      final row = find.byKey(const ValueKey('mobile_settings_enhance_pir_row'));
      await tester.scrollUntilVisible(row, 200);
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      await tester.tap(row);
      await tester.pumpAndSettle();
      return enhancePir;
    }

    testWidgets('a private wallet asks in a sheet that names what is sent', (
      tester,
    ) async {
      final enhancePir = await tapToggle(
        tester,
        enabled: true,
        walletPrivate: true,
      );
      expect(_turnOffSheet, findsOneWidget);
      expect(find.text(_en.settingsPrivateQueriesTurnOffTitle), findsOneWidget);
      expect(find.text(_en.settingsPrivateQueriesTurnOffBody), findsOneWidget);
      expect(
        find.text(_en.settingsPrivateQueriesTurnOffDisclosure),
        findsOneWidget,
      );

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(_turnOffSheet, findsNothing);
      expect(enhancePir.toggles, 0);

      final row = find.byKey(const ValueKey('mobile_settings_enhance_pir_row'));
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      await tester.tap(row);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('private_queries_turn_off_confirm')),
      );
      await tester.pumpAndSettle();
      expect(enhancePir.toggles, 1);
    });

    testWidgets('an existing wallet asks before its first private read', (
      tester,
    ) async {
      final enhancePir = await tapToggle(
        tester,
        enabled: true,
        walletPrivate: false,
      );
      expect(_turnOffSheet, findsOneWidget);
      expect(enhancePir.toggles, 0);
    });

    testWidgets('turning on never asks', (tester) async {
      final enhancePir = await tapToggle(
        tester,
        enabled: false,
        walletPrivate: false,
      );
      expect(_turnOffSheet, findsNothing);
      expect(enhancePir.toggles, 1);
    });
  });

  testWidgets('off mainnet a public wallet shows no private queries control', (
    tester,
  ) async {
    await tester.pumpWidget(_app(network: 'regtest'));
    await tester.pumpAndSettle();
    // The privacy card is built; the private queries control is absent.
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('mobile_settings_tor_description')),
      200,
    );
    expect(
      find.byKey(const ValueKey('mobile_settings_enhance_pir_toggle')),
      findsNothing,
    );
  });

  testWidgets('a connected Tor route omits the iOS exception on Android', (
    tester,
  ) async {
    final previousPlatformOverride = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      await tester.pumpWidget(
        _app(
          networkPrivacyState: const NetworkPrivacyState(
            torEnabled: true,
            status: NetworkPrivacyConnectionStatus.connected,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('mobile_settings_tor_row')),
        200,
      );
      expect(find.text('Connected'), findsOneWidget);
      final description = tester
          .widget<Text>(
            find.byKey(const ValueKey('mobile_settings_tor_description')),
          )
          .data;
      expect(
        description,
        'Vizor uses Tor to protect your IP address. Links opened in other '
        'apps use those apps’ network settings.',
      );
      expect(description, isNot(contains('migration')));
    } finally {
      debugDefaultTargetPlatformOverride = previousPlatformOverride;
    }
  });

  testWidgets('a connecting Tor route says requests are paused', (
    tester,
  ) async {
    final calls = <bool>[];
    await tester.pumpWidget(
      _app(
        networkPrivacyState: const NetworkPrivacyState(
          torEnabled: true,
          status: NetworkPrivacyConnectionStatus.connecting,
        ),
        networkPrivacyCalls: calls,
      ),
    );
    // pump() only: a connecting card must never be pumpAndSettle'd if it ever
    // animates.
    await tester.pump();

    final row = find.byKey(const ValueKey('mobile_settings_tor_row'));
    await tester.scrollUntilVisible(row, 200);
    await tester.ensureVisible(row);
    await tester.pump();
    expect(find.text('Connecting…'), findsOneWidget);
    expect(
      tester
          .widget<Text>(
            find.byKey(const ValueKey('mobile_settings_tor_description')),
          )
          .data,
      contains('wait until the Tor connection is ready'),
    );
    // The bootstrap runs to a three-minute deadline with every request failing
    // closed, and relaunching starts the same wait, so switching to direct has
    // to stay reachable for the whole of it.
    expect(tester.widget<GestureDetector>(row).onTap, isNotNull);
    await tester.tap(row);
    await tester.pump();
    expect(calls, [false]);
  });

  testWidgets('a switch to direct cannot be driven back into Tor', (
    tester,
  ) async {
    final calls = <bool>[];
    await tester.pumpWidget(
      _app(
        networkPrivacyState: const NetworkPrivacyState(
          torEnabled: true,
          status: NetworkPrivacyConnectionStatus.connecting,
          targetTorEnabled: false,
        ),
        networkPrivacyCalls: calls,
      ),
    );
    await tester.pump();

    final row = find.byKey(const ValueKey('mobile_settings_tor_row'));
    await tester.scrollUntilVisible(row, 200);
    await tester.ensureVisible(row);
    await tester.pump();
    // Nothing to escape from here: the route is already on its way to direct.
    expect(tester.widget<GestureDetector>(row).onTap, isNull);
    await tester.tap(row);
    await tester.pump();
    expect(calls, isEmpty);
  });

  testWidgets('a failed Tor route stays blocked and offers a retry', (
    tester,
  ) async {
    final calls = <bool>[];
    await tester.pumpWidget(
      _app(
        networkPrivacyState: const NetworkPrivacyState(
          torEnabled: true,
          status: NetworkPrivacyConnectionStatus.failed,
        ),
        networkPrivacyCalls: calls,
      ),
    );
    await tester.pumpAndSettle();

    final retry = find.byKey(const ValueKey('mobile_settings_tor_retry'));
    await tester.scrollUntilVisible(retry, 200);
    expect(find.text('Failed'), findsOneWidget);
    expect(
      tester
          .widget<Text>(
            find.byKey(const ValueKey('mobile_settings_tor_description')),
          )
          .data,
      contains('Requests stay blocked'),
    );
    expect(find.text('Try again'), findsOneWidget);

    await tester.ensureVisible(retry);
    await tester.pumpAndSettle();
    await tester.tap(retry);
    await tester.pumpAndSettle();

    expect(calls, [true]);
  });

  testWidgets('a failed switch to direct says Tor is still carrying traffic', (
    tester,
  ) async {
    final calls = <bool>[];
    await tester.pumpWidget(
      _app(
        networkPrivacyState: const NetworkPrivacyState(
          torEnabled: true,
          status: NetworkPrivacyConnectionStatus.failed,
          targetTorEnabled: false,
        ),
        networkPrivacyCalls: calls,
      ),
    );
    await tester.pumpAndSettle();

    final retry = find.byKey(const ValueKey('mobile_settings_tor_retry'));
    await tester.scrollUntilVisible(retry, 200);
    expect(find.text('Switch failed'), findsOneWidget);
    final description = tester
        .widget<Text>(
          find.byKey(const ValueKey('mobile_settings_tor_description')),
        )
        .data;
    expect(description, contains('could not switch to a direct connection'));
    expect(description, contains('Tor is still on'));
    expect(description, isNot(contains('Requests stay blocked')));
    expect(find.text('Try direct connection'), findsOneWidget);

    await tester.ensureVisible(retry);
    await tester.pumpAndSettle();
    await tester.tap(retry);
    await tester.pumpAndSettle();

    expect(calls, [false]);
  });

  testWidgets('an aborted enable never claims requests are blocked', (
    tester,
  ) async {
    // The write-first ordering aborts an enable whose save failed before the
    // process changes at all, so requests keep flowing directly. The
    // bootstrap-failure copy — requests stay blocked — would describe the
    // opposite of what is happening.
    await tester.pumpWidget(
      _app(
        networkPrivacyState: const NetworkPrivacyState(
          torEnabled: false,
          status: NetworkPrivacyConnectionStatus.failed,
          targetTorEnabled: true,
        ),
        networkPrivacyCalls: <bool>[],
      ),
    );
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('mobile_settings_tor_retry')),
      200,
    );
    final description = tester
        .widget<Text>(
          find.byKey(const ValueKey('mobile_settings_tor_description')),
        )
        .data;
    expect(description, isNot(contains('stay blocked')));
    expect(description, contains('was not turned on'));
    expect(find.text('Setting not saved'), findsOneWidget);
  });

  testWidgets('a save-only failure never claims Tor is carrying traffic', (
    tester,
  ) async {
    // The transport did switch and only the preference write failed, so this
    // shares `(failed, target: false)` with the case above while carrying the
    // opposite privacy guarantee. Reading the target alone told the user Tor
    // was still on while their requests were going out directly.
    await tester.pumpWidget(
      _app(
        networkPrivacyState: const NetworkPrivacyState(
          torEnabled: false,
          status: NetworkPrivacyConnectionStatus.failed,
          targetTorEnabled: false,
        ),
        networkPrivacyCalls: <bool>[],
      ),
    );
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('mobile_settings_tor_retry')),
      200,
    );
    final description = tester
        .widget<Text>(
          find.byKey(const ValueKey('mobile_settings_tor_description')),
        )
        .data;
    expect(description, isNot(contains('Tor is still on')));
    expect(description, contains('direct connection'));
    // The saved route stays at Tor — the stricter half — so the next launch
    // comes back on Tor rather than silently staying direct.
    expect(description, contains('next time you open the app'));
  });

  testWidgets('the Tor row publishes its status to assistive technology', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      _app(
        networkPrivacyState: const NetworkPrivacyState(
          torEnabled: true,
          status: NetworkPrivacyConnectionStatus.failed,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('mobile_settings_tor_retry')),
      200,
    );
    expect(
      tester.getSemantics(
        find.byKey(const ValueKey('mobile_settings_tor_row')),
      ),
      isSemantics(label: 'Use Tor', value: 'Failed', isButton: true),
    );
    expect(
      tester.getSemantics(
        find.byKey(const ValueKey('mobile_settings_tor_retry')),
      ),
      isSemantics(label: 'Try again', isButton: true, hasTapAction: true),
    );
    semantics.dispose();
  });

  testWidgets('the Tor retry action is a touch-sized target', (tester) async {
    await tester.pumpWidget(
      _app(
        networkPrivacyState: const NetworkPrivacyState(
          torEnabled: true,
          status: NetworkPrivacyConnectionStatus.failed,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final retry = find.byKey(const ValueKey('mobile_settings_tor_retry'));
    await tester.scrollUntilVisible(retry, 200);
    expect(tester.getSize(retry).height, greaterThanOrEqualTo(44));
  });

  testWidgets('renders the grouped settings with live values', (tester) async {
    await tester.pumpWidget(_app());
    await tester.pump();

    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('Account'), findsOneWidget);
    expect(find.text('System'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_settings_gift_cards_row')),
      findsOneWidget,
    );
    expect(find.text('My gift cards'), findsOneWidget);
    expect(find.text('New'), findsOneWidget);
    // The account card and the Account Name row both show the name.
    expect(find.text('John'), findsNWidgets(2));
    expect(find.text('Knight'), findsOneWidget);
    final pfpRow = find.byKey(const ValueKey('mobile_settings_pfp_row'));
    final pfp = find.descendant(
      of: pfpRow,
      matching: find.byType(AppProfilePicture),
    );
    expect(
      tester.getTopLeft(pfp).dx,
      lessThan(tester.getTopLeft(find.text('Knight')).dx),
    );
    // Chevrons are the muted affordance; the leading glyphs carry contrast.
    expect(
      _chevronIn(tester, const ValueKey('mobile_settings_seed_row')).color,
      AppThemeData.dark.colors.icon.muted,
    );
    expect(
      _chevronIn(tester, const ValueKey('mobile_settings_pfp_row')).color,
      AppThemeData.dark.colors.icon.muted,
    );
    expect(find.text('Theme'), findsOneWidget);
    expect(find.text('Dark'), findsOneWidget);
    expect(find.text('Syncing'), findsOneWidget);
    final keepAwakeRow = find.byKey(
      const ValueKey('mobile_settings_sync_keep_awake_row'),
    );
    expect(keepAwakeRow, findsOneWidget);
    expect(
      find.descendant(
        of: keepAwakeRow,
        matching: find.text('Keep screen awake'),
      ),
      findsOneWidget,
    );
    expect(
      find.text(
        'Prevents your phone from sleeping so sync can finish faster. The app '
        'still locks after 1 minute of inactivity.',
      ),
      findsOneWidget,
    );
    // The About entry stays hidden until the legal documents are ready.
    expect(find.text('About Vizor'), findsNothing);
    // The default preference is automatic, rather than a fixed physical host.
    expect(find.text('Automatic'), findsOneWidget);
    expect(find.text('Explorer'), findsOneWidget);
    expect(find.text('ZecBlock'), findsOneWidget);
  });

  testWidgets('settings groups run Personal, Account, System, Privacy', (
    tester,
  ) async {
    // Tall viewport so every group is laid out and comparable at once.
    await tester.binding.setSurfaceSize(const Size(800, 2000));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    await tester.pumpWidget(_app());
    await tester.pump();

    double top(String text) => tester.getTopLeft(find.text(text)).dy;

    // The System group is located by its first row because "System" is
    // also a theme value.
    expect(top('Personal'), lessThan(top('Account')));
    expect(top('Account'), lessThan(top('Endpoint')));
    expect(top('Endpoint'), lessThan(top('Privacy')));

    // Personal owns the gift cards and address book entries.
    expect(find.text('Address book'), findsOneWidget);
    expect(find.text('Contacts'), findsNothing);
    expect(top('My gift cards'), lessThan(top('Address book')));
    expect(top('Address book'), lessThan(top('Account')));

    // Mobile keeps its own pieces and never offers to link to itself.
    expect(find.text('Syncing'), findsOneWidget);
    expect(find.textContaining('Link Vizor'), findsNothing);
  });

  testWidgets('Gift Cards settings row opens the feature', (tester) async {
    await tester.pumpWidget(_routedApp());
    await tester.pump();

    final row = find.byKey(const ValueKey('mobile_settings_gift_cards_row'));
    await tester.scrollUntilVisible(row, 200);
    await tester.ensureVisible(row);
    await tester.pump();
    await tester.tap(row);
    await tester.pumpAndSettle();

    expect(find.text('payment links route with cards'), findsOneWidget);
  });

  testWidgets('Gift Cards does not navigate after leaving settings', (
    tester,
  ) async {
    final cards = Completer<PaymentLinkCardsSnapshot>();
    await tester.pumpWidget(_routedApp(cardsLoader: () => cards.future));
    await tester.pump();

    final row = find.byKey(const ValueKey('mobile_settings_gift_cards_row'));
    await tester.scrollUntilVisible(row, 200);
    await tester.ensureVisible(row);
    await tester.pump();
    final router = GoRouter.of(tester.element(row));
    await tester.tap(row);
    await tester.pump();

    router.go('/home');
    await tester.pumpAndSettle();
    cards.complete(const PaymentLinkCardsSnapshot(created: [], received: []));
    await tester.pumpAndSettle();

    expect(find.text('home route'), findsOneWidget);
    expect(find.textContaining('payment links route'), findsNothing);
  });

  testWidgets('Gift Cards drops a slow open once a sheet takes over', (
    tester,
  ) async {
    final cards = Completer<PaymentLinkCardsSnapshot>();
    await tester.pumpWidget(_routedApp(cardsLoader: () => cards.future));
    await tester.pump();

    final row = find.byKey(const ValueKey('mobile_settings_gift_cards_row'));
    await tester.scrollUntilVisible(row, 200);
    await tester.ensureVisible(row);
    await tester.pump();
    await tester.tap(row);
    await tester.pump();

    // The screen stays interactive while the cards load, and the sheet goes
    // to the root navigator over the shell, not to this branch.
    await tester.ensureVisible(find.text('Theme'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Theme'));
    await tester.pumpAndSettle();
    expect(find.text('System (Auto)'), findsOneWidget);

    cards.complete(const PaymentLinkCardsSnapshot(created: [], received: []));
    await tester.pumpAndSettle();

    expect(find.text('System (Auto)'), findsOneWidget);
    expect(find.textContaining('payment links route'), findsNothing);
  });

  testWidgets('theme row opens the sheet and applies the selection', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    await tester.pump();

    await tester.ensureVisible(find.text('Theme'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Theme'));
    await tester.pumpAndSettle();

    expect(find.text('System (Auto)'), findsOneWidget);
    final modal = find.byType(MobileModalScaffold);
    final modalTitle = find.descendant(of: modal, matching: find.text('Theme'));
    final closeIcon = find.descendant(
      of: modal,
      matching: find.byWidgetPredicate(
        (widget) => widget is AppIcon && widget.name == AppIcons.cross,
      ),
    );
    final titleCenterY = tester.getCenter(modalTitle).dy;
    final closeCenterY = tester.getCenter(closeIcon).dy;
    expect(titleCenterY, greaterThan(closeCenterY));
    expect(titleCenterY - closeCenterY, lessThanOrEqualTo(16));
    expect(tester.widget<AppIcon>(closeIcon).size, 20);
    expect(
      _leadingIconOpacityIn(
        tester,
        const ValueKey('mobile_theme_option_light'),
      ),
      0.5,
    );
    expect(
      tester
          .getSize(find.byKey(const ValueKey('mobile_theme_option_system')))
          .height,
      64,
    );
    expect(
      tester
              .getTopLeft(
                find.byKey(const ValueKey('mobile_theme_option_light')),
              )
              .dy -
          tester
              .getBottomLeft(
                find.byKey(const ValueKey('mobile_theme_option_system')),
              )
              .dy,
      AppSpacing.xs,
    );
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('mobile_theme_update'))).dy -
          tester
              .getBottomLeft(
                find.byKey(const ValueKey('mobile_theme_option_dark')),
              )
              .dy,
      AppSpacing.md,
    );
    expect(
      find.byKey(const ValueKey('mobile_theme_option_light')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('mobile_theme_option_dark')),
      findsOneWidget,
    );

    // Selection commits through Update, not on tap.
    await tester.tap(find.byKey(const ValueKey('mobile_theme_option_light')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('mobile_theme_update')));
    await tester.pumpAndSettle();

    // Sheet closed and the row value reflects the new mode.
    expect(find.text('System (Auto)'), findsNothing);
    expect(find.text('Light'), findsOneWidget);
  });

  testWidgets('sync keep-awake row toggles the persisted setting', (
    tester,
  ) async {
    final notifier = _FakeSyncKeepAwakeNotifier();
    await tester.pumpWidget(_app(syncKeepAwakeNotifier: notifier));
    await tester.pump();

    final row = find.byKey(
      const ValueKey('mobile_settings_sync_keep_awake_row'),
    );
    expect(
      find.descendant(of: row, matching: find.text('Keep screen awake')),
      findsOneWidget,
    );
    final thumb = find.byKey(
      const ValueKey('mobile_settings_sync_keep_awake_toggle_thumb'),
    );
    final track = find.byKey(
      const ValueKey('mobile_settings_sync_keep_awake_toggle'),
    );
    final offThumbLeft = tester.getTopLeft(thumb).dx;
    final trackCenterX = tester.getCenter(track).dx;

    await tester.tap(row);
    await tester.pumpAndSettle();

    expect(notifier.lastEnabled, isTrue);
    expect(notifier.lastMarkPromptSeen, isTrue);
    expect(tester.getTopLeft(thumb).dx, greaterThan(offThumbLeft));
    expect(tester.getCenter(thumb).dx, greaterThan(trackCenterX));
  });

  testWidgets('flip to hide row is off by default and can be toggled', (
    tester,
  ) async {
    final notifier = _FakeFlipToHideNotifier();
    await tester.pumpWidget(
      _app(
        extraOverrides: [
          flipToHideBalanceProvider.overrideWith(() => notifier),
        ],
      ),
    );
    await tester.pump();

    final row = find.byKey(const ValueKey('mobile_settings_flip_to_hide_row'));
    await tester.scrollUntilVisible(row, 200);
    await tester.pumpAndSettle();
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: row, matching: find.text('Flip phone to hide')),
      findsOneWidget,
    );
    final thumb = find.byKey(
      const ValueKey('mobile_settings_flip_to_hide_toggle_thumb'),
    );
    final track = find.byKey(
      const ValueKey('mobile_settings_flip_to_hide_toggle'),
    );
    expect(tester.getCenter(thumb).dx, lessThan(tester.getCenter(track).dx));

    await tester.tap(row);
    await tester.pumpAndSettle();

    expect(notifier.lastEnabled, isTrue);
    expect(tester.getCenter(thumb).dx, greaterThan(tester.getCenter(track).dx));

    await tester.tap(row);
    await tester.pumpAndSettle();

    expect(notifier.lastEnabled, isFalse);
    expect(tester.getCenter(thumb).dx, lessThan(tester.getCenter(track).dx));
  });

  testWidgets('sync keep-awake row reflects persisted enabled state', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        syncKeepAwakeNotifier: _FakeSyncKeepAwakeNotifier(
          const SyncKeepAwakeSettings(enabled: true, promptSeen: true),
        ),
      ),
    );
    await tester.pump();

    final row = find.byKey(
      const ValueKey('mobile_settings_sync_keep_awake_row'),
    );
    final thumb = find.byKey(
      const ValueKey('mobile_settings_sync_keep_awake_toggle_thumb'),
    );
    final track = find.byKey(
      const ValueKey('mobile_settings_sync_keep_awake_toggle'),
    );
    expect(
      find.descendant(of: row, matching: find.text('Keep screen awake')),
      findsOneWidget,
    );
    expect(tester.getCenter(thumb).dx, greaterThan(tester.getCenter(track).dx));
  });

  testWidgets('every settings row renders active', (tester) async {
    await tester.pumpWidget(_app());
    await tester.pump();

    for (final label in [
      'Address book',
      'Secret Passphrase',
      'Viewing Key',
      'Keep screen awake',
    ]) {
      final row = tester.widget<Text>(find.text(label));
      expect(
        row.style?.color,
        isNot(AppThemeData.dark.colors.text.disabled),
        reason: '$label should be enabled',
      );
    }
  });

  testWidgets('mnemonic account keeps the enabled secret passphrase route', (
    tester,
  ) async {
    final router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (_, _) => const MobileSettingsScreen()),
        GoRoute(
          path: '/settings/seed-phrase',
          builder: (_, _) => const Text('seed phrase route'),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(_app(router: router));
    await tester.pump();

    final row = tester.widget<MobileListRow>(
      find.byKey(const ValueKey('mobile_settings_seed_row')),
    );
    expect(find.text('Secret Passphrase'), findsOneWidget);
    expect(find.text('Account Details'), findsNothing);
    expect(row.enabled, isTrue);
    expect(row.onTap, isNotNull);

    await tester.tap(find.byKey(const ValueKey('mobile_settings_seed_row')));
    await tester.pumpAndSettle();
    expect(find.text('seed phrase route'), findsOneWidget);
  });

  for (final (signerName, accountState) in const [
    ('Keystone', _keystoneAccountState),
    ('Ledger', _ledgerAccountState),
  ]) {
    testWidgets('$signerName account disables secret passphrase', (
      tester,
    ) async {
      await tester.pumpWidget(_app(accountState: accountState));
      await tester.pump();

      final row = tester.widget<MobileListRow>(
        find.byKey(const ValueKey('mobile_settings_seed_row')),
      );
      expect(find.text('Account Details'), findsNothing);
      expect(find.text('Secret Passphrase'), findsOneWidget);
      expect(row.enabled, isFalse);
      expect(row.onTap, isNull);
      expect(
        tester.widget<Text>(find.text('Secret Passphrase')).style?.color,
        AppThemeData.dark.colors.text.disabled,
      );
    });
  }

  testWidgets('hardware accounts still allow the viewing key row', (
    tester,
  ) async {
    // Unlike the secret passphrase, a UFVK export never grants spend
    // authority, so hardware accounts keep this row enabled.
    await tester.pumpWidget(_app(accountState: _keystoneAccountState));
    await tester.pump();

    final rowFinder = find.byKey(
      const ValueKey('mobile_settings_viewing_key_row'),
    );
    final row = tester.widget<MobileListRow>(rowFinder);
    final label = tester.widget<Text>(find.text('Viewing Key'));

    expect(row.enabled, isTrue);
    expect(row.onTap, isNotNull);
    expect(label.style?.color, isNot(AppThemeData.dark.colors.text.disabled));
  });

  testWidgets('labels Face ID hardware by brand', (tester) async {
    await tester.pumpWidget(
      _app(
        biometric: const BiometricUnlockState(
          availability: BiometricAvailability(
            supported: true,
            enrolled: true,
            kind: BiometricKind.face,
          ),
          enabled: true,
        ),
      ),
    );
    await tester.pump();

    final row = find.byKey(const ValueKey('mobile_settings_biometric_row'));
    expect(row, findsOneWidget);
    expect(
      find.descendant(of: row, matching: find.text('Face ID')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: row, matching: find.text('Biometrics')),
      findsNothing,
    );
    expect(find.descendant(of: row, matching: find.text('On')), findsOneWidget);
  });

  testWidgets('asks before turning off Face ID unlock', (tester) async {
    final biometricNotifier = _FakeBiometricNotifier(
      const BiometricUnlockState(
        availability: BiometricAvailability(
          supported: true,
          enrolled: true,
          kind: BiometricKind.face,
        ),
        enabled: true,
      ),
    );

    await tester.pumpWidget(_app(biometricNotifier: () => biometricNotifier));
    await tester.pump();

    await tester.ensureVisible(
      find.byKey(const ValueKey('mobile_settings_biometric_row')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('mobile_settings_biometric_row')),
    );
    await tester.pumpAndSettle();

    expect(find.text('Turn off Face ID unlock?'), findsOneWidget);
    expect(find.textContaining('You will use your passcode'), findsOneWidget);
    for (final label in ['Turn off', 'Cancel']) {
      expect(
        tester.widget<Text>(find.text(label)).style?.fontSize,
        AppTypography.labelLarge.fontSize,
      );
    }
    expect(biometricNotifier.disableCount, 0);

    await tester.tap(
      find.byKey(const ValueKey('mobile_biometric_disable_confirm')),
    );
    await tester.pumpAndSettle();

    expect(biometricNotifier.disableCount, 1);
    expect(find.text('Turn off Face ID unlock?'), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('mobile_settings_biometric_row')),
        matching: find.text('Off'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('cancel keeps biometric unlock enabled', (tester) async {
    final biometricNotifier = _FakeBiometricNotifier(
      const BiometricUnlockState(
        availability: BiometricAvailability(
          supported: true,
          enrolled: true,
          kind: BiometricKind.fingerprint,
        ),
        enabled: true,
      ),
    );

    await tester.pumpWidget(_app(biometricNotifier: () => biometricNotifier));
    await tester.pump();

    await tester.ensureVisible(
      find.byKey(const ValueKey('mobile_settings_biometric_row')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('mobile_settings_biometric_row')),
    );
    await tester.pumpAndSettle();

    expect(find.text('Turn off fingerprint unlock?'), findsOneWidget);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(biometricNotifier.disableCount, 0);
    expect(find.text('Turn off fingerprint unlock?'), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('mobile_settings_biometric_row')),
        matching: find.text('On'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('Touch ID settings and disable sheet use Apple naming', (
    tester,
  ) async {
    final biometricNotifier = _FakeBiometricNotifier(
      const BiometricUnlockState(
        availability: BiometricAvailability(
          supported: true,
          enrolled: true,
          kind: BiometricKind.touchId,
        ),
        enabled: true,
      ),
    );

    await tester.pumpWidget(_app(biometricNotifier: () => biometricNotifier));
    await tester.pump();

    await tester.ensureVisible(
      find.byKey(const ValueKey('mobile_settings_biometric_row')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('mobile_settings_biometric_row')),
    );
    await tester.pumpAndSettle();

    expect(find.text('Turn off Touch ID unlock?'), findsOneWidget);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(biometricNotifier.disableCount, 0);
    expect(find.text('Turn off Touch ID unlock?'), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('mobile_settings_biometric_row')),
        matching: find.text('On'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('close keeps biometric unlock enabled', (tester) async {
    final biometricNotifier = _FakeBiometricNotifier(
      const BiometricUnlockState(
        availability: BiometricAvailability(
          supported: true,
          enrolled: true,
          kind: BiometricKind.face,
        ),
        enabled: true,
      ),
    );

    await tester.pumpWidget(_app(biometricNotifier: () => biometricNotifier));
    await tester.pump();

    await tester.ensureVisible(
      find.byKey(const ValueKey('mobile_settings_biometric_row')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('mobile_settings_biometric_row')),
    );
    await tester.pumpAndSettle();

    expect(find.text('Turn off Face ID unlock?'), findsOneWidget);

    await tester.tap(_modalCloseIcon());
    await tester.pumpAndSettle();

    expect(biometricNotifier.disableCount, 0);
    expect(find.text('Turn off Face ID unlock?'), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('mobile_settings_biometric_row')),
        matching: find.text('On'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('labels fingerprint hardware by modality', (tester) async {
    await tester.pumpWidget(
      _app(
        biometric: const BiometricUnlockState(
          availability: BiometricAvailability(
            supported: true,
            enrolled: true,
            kind: BiometricKind.fingerprint,
          ),
          enabled: false,
        ),
      ),
    );
    await tester.pump();

    final row = find.byKey(const ValueKey('mobile_settings_biometric_row'));
    expect(row, findsOneWidget);
    expect(
      find.descendant(of: row, matching: find.text('Fingerprint')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: row, matching: find.text('Biometrics')),
      findsNothing,
    );
    expect(
      find.descendant(of: row, matching: find.text('Off')),
      findsOneWidget,
    );
  });

  group('language', () {
    testWidgets(
      'the Language row is hidden while English is the only language',
      (tester) async {
        await tester.pumpWidget(
          _app(
            extraOverrides: [
              availableAppLanguagesProvider.overrideWithValue(const [
                AppLanguage.en,
              ]),
            ],
          ),
        );
        await tester.pump();

        expect(
          find.byKey(const ValueKey('mobile_settings_language_row')),
          findsNothing,
        );
      },
    );

    testWidgets('the sheet saves the chosen language', (tester) async {
      final saved = <AppLanguage>[];
      await tester.pumpWidget(
        _app(extraOverrides: languagePreviewOverrides(saved)),
      );
      await tester.pump();

      final row = find.byKey(const ValueKey('mobile_settings_language_row'));
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      await tester.tap(row);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('mobile_language_option_en')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('mobile_language_option_system')),
        findsNothing,
      );
      await tester.tap(find.byKey(const ValueKey('mobile_language_option_zh')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('mobile_language_update')));
      await tester.pumpAndSettle();

      expect(saved, [AppLanguage.zh]);
      expect(find.byType(MobileModalScaffold), findsNothing);
    });

    testWidgets('closing the sheet keeps the language', (tester) async {
      final saved = <AppLanguage>[];
      await tester.pumpWidget(
        _app(extraOverrides: languagePreviewOverrides(saved)),
      );
      await tester.pump();

      final row = find.byKey(const ValueKey('mobile_settings_language_row'));
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      await tester.tap(row);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('mobile_language_option_ko')));
      await tester.pump();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(saved, isEmpty);
    });
  });
}

Finder _modalCloseIcon() {
  return find.descendant(
    of: find.byType(MobileModalScaffold),
    matching: find.byWidgetPredicate(
      (widget) => widget is AppIcon && widget.name == AppIcons.cross,
    ),
  );
}

AppIcon _chevronIn(WidgetTester tester, ValueKey<String> rowKey) {
  return tester.widget<AppIcon>(
    find.descendant(
      of: find.byKey(rowKey),
      matching: find.byWidgetPredicate(
        (widget) => widget is AppIcon && widget.name == AppIcons.chevronForward,
      ),
    ),
  );
}

double _leadingIconOpacityIn(WidgetTester tester, ValueKey<String> rowKey) {
  return tester
      .widget<Opacity>(
        find.descendant(of: find.byKey(rowKey), matching: find.byType(Opacity)),
      )
      .opacity;
}

final _turnOffSheet = find.byKey(
  const ValueKey('private_queries_turn_off_sheet'),
);

class _RecordingToggle extends EnhancePirNotifier {
  _RecordingToggle(this.enabled);

  final bool enabled;
  int toggles = 0;

  @override
  bool build() => enabled;

  @override
  Future<void> set(bool enabled) async {
    toggles++;
    state = enabled;
  }
}

class _PrivateWallet extends WalletTransparentPrivateNotifier {
  @override
  bool build() => true;
}

/// The wallet's automatic lookup of past swaps is running.
class _CheckingPastSwaps extends SwapPastSwapsCheck {
  @override
  bool build() => true;
}
