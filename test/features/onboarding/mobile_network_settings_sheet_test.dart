@Tags(['mobile'])
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/app.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/storage/enhance_pir_preference_store.dart';
import 'package:zcash_wallet/src/core/widgets/app_toast.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_welcome_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_network_settings_sheet.dart';
import 'package:zcash_wallet/src/features/onboarding/providers/welcome_network_settings_provider.dart';
import 'package:zcash_wallet/src/features/payment_links/providers/payment_link_intake_provider.dart';
import 'package:zcash_wallet/src/providers/network_privacy_provider.dart';
import 'package:zcash_wallet/src/providers/enhance_pir_provider.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/frb_generated.dart';
import 'package:zcash_wallet/src/services/incoming_uri_service.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';

import '../../figma_compare/figma_compare_font_loader.dart';
import '../../support/payment_link_navigation_support.dart';
import '../../support/test_l10n.dart';

class _QueriesApi extends RustLibApi {
  final enabled = <bool>[];
  @override
  void crateApiSyncPausePrivatePostQuantumDiscovery({required bool paused}) {}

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

class _QueriesStore implements EnhancePirPreferenceStore {
  bool value = false;
  bool fail = false;
  int writes = 0;
  Completer<void>? pending;
  @override
  Future<bool?> readEnabled() async => value;
  @override
  Future<void> writeEnabled(bool enabled) async {
    writes++;
    if (pending != null) await pending!.future;
    if (fail) throw StateError('storage unavailable');
    value = enabled;
  }
}

class _OptOutStore implements TransparentOptOutStore {
  bool pending = false;
  @override
  Future<bool> readPending() async => pending;
  @override
  Future<void> writePending(bool value) async => pending = value;
}

class _OnboardingSync extends SyncNotifier {
  @override
  Future<SyncState> build() async => SyncState();
  @override
  void startSync({int? latestTipHeight}) => fail('No wallet exists to sync');
}

class _Privacy extends NetworkPrivacyNotifier {
  _Privacy([this.initial = const NetworkPrivacyState.off()]);
  final NetworkPrivacyState initial;
  final connecting = Completer<void>();
  @override
  NetworkPrivacyState build() => initial;
  void publish(NetworkPrivacyState next) => state = next;
  @override
  Future<void> setTorEnabled(bool enabled) async {
    state = enabled
        ? const NetworkPrivacyState(
            torEnabled: true,
            status: NetworkPrivacyConnectionStatus.connecting,
          )
        : const NetworkPrivacyState.off();
    if (enabled) await connecting.future;
  }
}

class _Endpoint extends RpcEndpointNotifier {
  _Endpoint({this.initial});
  final RpcEndpointConfig? initial;
  final pending = Completer<void>();
  int submissions = 0;
  @override
  RpcEndpointConfig build() => initial ?? defaultRpcEndpointConfig('main');
  @override
  Future<void> setAutomatic() async => state = defaultRpcEndpointConfig('main');
  @override
  Future<void> setCustom(String input) async {
    submissions++;
    await pending.future;
    state = state.copyWith(
      lightwalletdUrl: normalizeRpcEndpointUrl(input, allowDefaultPort: true),
      presetId: kCustomRpcEndpointPresetId,
    );
  }
}

class _Uris extends IncomingUriService {
  @override
  Stream<String> get uriStream => const Stream.empty();
  @override
  Future<void> initialize() async {}
}

Future<(ProviderContainer, GoRouter)> _pump(
  WidgetTester tester,
  _Privacy privacy,
  _Endpoint endpoint, {
  bool additional = false,
  bool incoming = false,
  double keyboard = 0,
  double scale = 1,
  _QueriesStore? queriesStore,
}) async {
  final router = GoRouter(
    initialLocation: additional ? '/add-account' : '/welcome',
    routes: [
      GoRoute(
        path: '/welcome',
        builder: (_, _) => const MobileWelcomeScreen(animateBackground: false),
      ),
      GoRoute(
        path: '/add-account',
        builder: (_, _) => const MobileWelcomeScreen(
          animateBackground: false,
          showBackButton: true,
        ),
      ),
      GoRoute(
        path: '/gift',
        builder: (_, _) => const Scaffold(body: Text('gift-route')),
      ),
      GoRoute(
        path: '/onboarding/intro',
        builder: (_, _) => const Scaffold(body: Text('create-route')),
      ),
    ],
  );
  addTearDown(router.dispose);
  late ProviderContainer container;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
        enhancePirPreferenceStoreProvider.overrideWithValue(
          queriesStore ?? _QueriesStore(),
        ),
        transparentOptOutStoreProvider.overrideWithValue(_OptOutStore()),
        enhancePirBackgroundSinkProvider.overrideWithValue((_) async {}),
        transparentPolicyReconcilerProvider.overrideWithValue(
          (_) async => null,
        ),
        syncProvider.overrideWith(_OnboardingSync.new),
        networkPrivacyProvider.overrideWith(() => privacy),
        rpcEndpointProvider.overrideWith(() => endpoint),
        incomingUriServiceProvider.overrideWithValue(_Uris()),
      ],
      child: Consumer(
        builder: (context, ref, _) {
          container = ProviderScope.containerOf(context);
          return MaterialApp.router(
            localizationsDelegates: appLocalizationsDelegates,
            routerConfig: router,
            builder: (context, child) => AppTheme(
              data: AppThemeData.dark,
              child: MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  viewInsets: EdgeInsets.only(bottom: keyboard),
                  textScaler: TextScaler.linear(scale),
                ),
                child: AppToastHost(
                  child: incoming
                      ? buildIncomingLinkHostForTest(
                          router: router,
                          child: child!,
                        )
                      : child!,
                ),
              ),
            ),
          );
        },
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (container, router);
}

Future<void> _open(WidgetTester tester) async {
  await tester.tap(
    find.byKey(const ValueKey('mobile_welcome_network_settings')),
  );
  await tester.pumpAndSettle();
}

Future<void> _tryDismiss(WidgetTester tester) async {
  await tester.tap(find.bySemanticsLabel('Close'));
  await tester.pumpAndSettle();
  await tester.tapAt(const Offset(3, 3));
  await tester.pumpAndSettle();
  await tester.drag(find.text('Network settings'), const Offset(0, 450));
  await tester.pumpAndSettle();
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
}

void main() {
  final api = _QueriesApi();
  setUpAll(() async {
    await loadFigmaCompareFonts();
    RustLib.initMock(api: api);
  });
  tearDownAll(RustLib.dispose);
  setUp(() => api.enabled.clear());

  testWidgets('automatic selection does not present its seed URL as current', (
    tester,
  ) async {
    await _pump(tester, _Privacy(), _Endpoint());
    await _open(tester);
    expect(find.text('Current: Automatic'), findsOneWidget);
    final field = tester.widget<EditableText>(
      find.descendant(
        of: find.byKey(const ValueKey('welcome_endpoint_input')),
        matching: find.byType(EditableText),
      ),
    );
    expect(field.controller.text, isEmpty);
  });

  testWidgets('custom endpoint can return to automatic without verification', (
    tester,
  ) async {
    final endpoint = _Endpoint(
      initial: const RpcEndpointConfig(
        networkName: 'main',
        lightwalletdUrl: 'https://custom.example:443',
        presetId: kCustomRpcEndpointPresetId,
      ),
    );
    final (container, _) = await _pump(tester, _Privacy(), endpoint);
    await _open(tester);
    final automatic = find.byKey(const ValueKey('welcome_endpoint_automatic'));
    await tester.ensureVisible(automatic);
    await tester.tap(automatic);
    await tester.pumpAndSettle();
    expect(
      isAutomaticRpcEndpointConfig(container.read(rpcEndpointProvider)),
      isTrue,
    );
    expect(endpoint.submissions, 0);
    expect(find.byType(MobileNetworkSettingsSheet), findsNothing);
  });

  testWidgets('private queries save immediately without an account and survive '
      'reopening the sheet', (tester) async {
    final store = _QueriesStore();
    final endpoint = _Endpoint();
    final (container, _) = await _pump(
      tester,
      _Privacy(),
      endpoint,
      queriesStore: store,
    );
    await _open(tester);
    final row = find.byKey(const ValueKey('mobile_settings_enhance_pir_row'));
    await tester.ensureVisible(row);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(store.value, isTrue);
    expect(container.read(enhancePirProvider), isTrue);
    expect(api.enabled, [true]);
    expect(endpoint.submissions, 0);
    await tester.tap(find.bySemanticsLabel('Close'));
    await tester.pumpAndSettle();
    await _open(tester);
    expect(
      tester
          .widget<Text>(
            find.byKey(const ValueKey('mobile_settings_enhance_pir_status')),
          )
          .data,
      'On',
    );
    await tester.ensureVisible(row);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(store.value, isFalse);
    expect(api.enabled, [true, false]);
    expect(
      find.byKey(const ValueKey('private_queries_turn_off_sheet')),
      findsNothing,
    );
    expect(endpoint.submissions, 0);
  });

  testWidgets(
    'private queries save blocks exits and competing changes',
    (tester) async {
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = _QueriesStore()..pending = Completer<void>();
      final privacy = _Privacy();
      final endpoint = _Endpoint();
      final (container, _) = await _pump(
        tester,
        privacy,
        endpoint,
        queriesStore: store,
      );
      await _open(tester);
      await tester.enterText(
        find.byKey(const ValueKey('welcome_endpoint_input')),
        'rpc.example:443',
      );
      final row = find.byKey(const ValueKey('mobile_settings_enhance_pir_row'));
      await tester.ensureVisible(row);
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(find.text(testL10n.enhancePirChanging), findsOneWidget);
      await _tryDismiss(tester);
      expect(find.byType(MobileNetworkSettingsSheet), findsOneWidget);
      expect(container.read(welcomeNetworkSettingsPresentedProvider), isTrue);
      await tester.ensureVisible(row);
      await tester.tap(row);
      final tor = find.byKey(const ValueKey('mobile_settings_tor_row'));
      await tester.ensureVisible(tor);
      await tester.tap(tor);
      await tester.ensureVisible(
        find.byKey(const ValueKey('welcome_endpoint_update')),
      );
      await tester.tap(find.byKey(const ValueKey('welcome_endpoint_update')));
      await tester.pumpAndSettle();
      expect(store.writes, 1);
      expect(endpoint.submissions, 0);
      expect(privacy.state.torEnabled, isFalse);
      expect(api.enabled, isEmpty);
      store.pending!.complete();
      await tester.pumpAndSettle();
      expect(store.value, isTrue);
      expect(api.enabled, [true]);
      await tester.tap(find.bySemanticsLabel('Close'));
      await tester.pumpAndSettle();
      expect(find.byType(MobileNetworkSettingsSheet), findsNothing);
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets('private queries save failure stays off and can retry', (
    tester,
  ) async {
    final store = _QueriesStore()..fail = true;
    await _pump(tester, _Privacy(), _Endpoint(), queriesStore: store);
    await _open(tester);
    final row = find.byKey(const ValueKey('mobile_settings_enhance_pir_row'));
    await tester.ensureVisible(row);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.text(testL10n.enhancePirUnchanged), findsOneWidget);
    expect(store.value, isFalse);
    expect(api.enabled, isEmpty);
    store.fail = false;
    await tester.ensureVisible(row);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(store.value, isTrue);
    expect(find.text(testL10n.enhancePirUnchanged), findsNothing);
    await tester.tap(find.bySemanticsLabel('Close'));
    await tester.pumpAndSettle();
    expect(find.byType(MobileNetworkSettingsSheet), findsNothing);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets(
      '$platform blocks every exit while connecting and cancellation unlocks the sheet',
      (tester) async {
        tester.view.physicalSize = const Size(393, 852);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final privacy = _Privacy();
        final (container, _) = await _pump(tester, privacy, _Endpoint());
        await _open(tester);
        expect(find.text('Private queries'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('mobile_settings_tor_row')));
        await tester.pumpAndSettle();
        expect(container.read(welcomeNetworkSettingsPresentedProvider), isTrue);
        expect(
          tester.widget<BottomSheet>(find.byType(BottomSheet)).enableDrag,
          isFalse,
        );
        await _tryDismiss(tester);
        expect(find.byType(MobileNetworkSettingsSheet), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('mobile_settings_tor_row')));
        await tester.pumpAndSettle();
        expect(
          tester.widget<BottomSheet>(find.byType(BottomSheet)).enableDrag,
          isTrue,
        );
        // The superseded enable is still pending. It must not hold the direct
        // route hostage or clear the newer operation's state when it finishes.
        await tester.tap(find.bySemanticsLabel('Close'));
        await tester.pumpAndSettle();
        expect(find.byType(MobileNetworkSettingsSheet), findsNothing);
        expect(
          container.read(welcomeNetworkSettingsPresentedProvider),
          isFalse,
        );
        privacy.connecting.complete();
        await tester.pump();
      },
      variant: TargetPlatformVariant({platform}),
    );
  }

  testWidgets('connected Tor stays open; RPC verifies then closes once', (
    tester,
  ) async {
    final privacy = _Privacy();
    final endpoint = _Endpoint();
    await _pump(tester, privacy, endpoint);
    await _open(tester);
    await tester.tap(find.byKey(const ValueKey('mobile_settings_tor_row')));
    await tester.pumpAndSettle();
    privacy.publish(
      const NetworkPrivacyState(
        torEnabled: true,
        status: NetworkPrivacyConnectionStatus.connected,
      ),
    );
    privacy.connecting.complete();
    await tester.pumpAndSettle();
    expect(find.byType(MobileNetworkSettingsSheet), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('welcome_endpoint_input')),
      'rpc.example:443',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('welcome_endpoint_update')));
    await tester.pumpAndSettle();
    expect(find.text('Checking endpoint…'), findsOneWidget);
    final queries = find.byKey(
      const ValueKey('mobile_settings_enhance_pir_row'),
    );
    await tester.ensureVisible(queries);
    await tester.tap(queries);
    await tester.pumpAndSettle();
    expect(api.enabled, isEmpty);
    await _tryDismiss(tester);
    expect(find.byType(MobileNetworkSettingsSheet), findsOneWidget);
    expect(endpoint.submissions, 1);
    endpoint.pending.complete();
    await tester.pumpAndSettle();
    expect(find.byType(MobileNetworkSettingsSheet), findsNothing);
    expect(find.text('Endpoint updated'), findsOneWidget);
    expect(endpoint.state.hostPort, 'rpc.example:443');
  });

  for (final error in [
    RpcEndpointNetworkMismatch(endpointNetwork: 'test', walletNetwork: 'main'),
    const RpcEndpointSaveException('storage unavailable'),
  ]) {
    testWidgets('RPC error keeps draft and distinguishes $error', (
      tester,
    ) async {
      final endpoint = _Endpoint();
      await _pump(tester, _Privacy(), endpoint);
      await _open(tester);
      await tester.enterText(
        find.byKey(const ValueKey('welcome_endpoint_input')),
        'rpc.example:443',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('welcome_endpoint_update')));
      await tester.pump();
      endpoint.pending.completeError(error);
      await tester.pumpAndSettle();
      expect(find.byType(MobileNetworkSettingsSheet), findsOneWidget);
      final field = tester.widget<TextField>(
        find.byKey(const ValueKey('welcome_endpoint_input')),
      );
      expect(field.controller!.text, 'rpc.example:443');
      expect(
        find.text(
          error is FormatException
              ? error.message
              : "Couldn't save the endpoint. Try again.",
        ),
        findsOneWidget,
      );
      await tester.tap(find.bySemanticsLabel('Close'));
      await tester.pumpAndSettle();
    });
  }

  testWidgets(
    'saved Tor opens a single sheet; Gift waits until ready and closed',
    (tester) async {
      final privacy = _Privacy(
        const NetworkPrivacyState(
          torEnabled: true,
          status: NetworkPrivacyConnectionStatus.connecting,
        ),
      );
      final (container, router) = await _pump(
        tester,
        privacy,
        _Endpoint(),
        incoming: true,
      );
      expect(find.byType(MobileNetworkSettingsSheet), findsOneWidget);
      container
          .read(paymentLinkIntakeProvider.notifier)
          .receive(paymentLinkNavigationLink.toUri().toString());
      await tester.pumpAndSettle();
      expect(router.state.matchedLocation, '/welcome');
      privacy.publish(
        const NetworkPrivacyState(
          torEnabled: true,
          status: NetworkPrivacyConnectionStatus.connected,
        ),
      );
      await tester.pumpAndSettle();
      expect(router.state.matchedLocation, '/welcome');
      await tester.tap(find.bySemanticsLabel('Close'));
      await tester.pumpAndSettle();
      expect(find.text('gift-route'), findsOneWidget);
      expect(find.byType(MobileNetworkSettingsSheet), findsNothing);
    },
  );

  for (final scale in [1.0, 1.4]) {
    testWidgets(
      'normal Tor transitions keep the sheet still without reserved space at scale $scale',
      (tester) async {
        tester.view.physicalSize = scale == 1
            ? const Size(393, 852)
            : const Size(320, 640);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final privacy = _Privacy();
        await _pump(tester, privacy, _Endpoint(), scale: scale);
        await _open(tester);
        final sheet = find.byType(MobileNetworkSettingsContent);
        final endpoint = find.byKey(const ValueKey('welcome_endpoint_input'));
        final update = find.byKey(const ValueKey('welcome_endpoint_update'));
        final description = find.byKey(
          const ValueKey('mobile_settings_tor_description'),
        );
        final initialDescription = tester.widget<Text>(description).data;
        final sheetRect = tester.getRect(sheet);
        final endpointTop = tester.getTopLeft(endpoint);
        final updateRect = tester.getRect(update);
        for (final state in [
          const NetworkPrivacyState(
            torEnabled: true,
            status: NetworkPrivacyConnectionStatus.connecting,
          ),
          const NetworkPrivacyState(
            torEnabled: true,
            status: NetworkPrivacyConnectionStatus.connected,
          ),
          const NetworkPrivacyState(
            torEnabled: true,
            status: NetworkPrivacyConnectionStatus.connecting,
            targetTorEnabled: false,
          ),
          const NetworkPrivacyState.off(),
        ]) {
          privacy.publish(state);
          await tester.pumpAndSettle();
          expect(tester.getRect(sheet), sheetRect, reason: state.status.name);
          expect(
            tester.getTopLeft(endpoint),
            endpointTop,
            reason: state.status.name,
          );
          expect(tester.getRect(update), updateRect, reason: state.status.name);
          expect(tester.widget<Text>(description).data, initialDescription);
          expect(tester.takeException(), isNull);
        }
        privacy.publish(
          const NetworkPrivacyState(
            torEnabled: true,
            status: NetworkPrivacyConnectionStatus.failed,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Try again'), findsOneWidget);
        expect(
          tester.widget<Text>(description).data,
          contains('Requests stay blocked'),
        );
        expect(tester.takeException(), isNull);
        // Let the optional native corner lookup finish after the sheet resizes.
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
      },
      variant: TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.iOS,
      }),
    );
  }

  testWidgets('additional account does not expose network settings', (
    tester,
  ) async {
    await _pump(tester, _Privacy(), _Endpoint(), additional: true);
    expect(
      find.byKey(const ValueKey('mobile_welcome_network_settings')),
      findsNothing,
    );
  });

  testWidgets('short keyboard viewport keeps the editor and action reachable', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _pump(
      tester,
      _Privacy(
        const NetworkPrivacyState(
          torEnabled: false,
          status: NetworkPrivacyConnectionStatus.failed,
          targetTorEnabled: true,
        ),
      ),
      _Endpoint(),
      keyboard: 240,
      scale: 1.4,
    );
    await _open(tester);
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(
      find.byKey(const ValueKey('welcome_endpoint_input')),
    );
    await tester.enterText(
      find.byKey(const ValueKey('welcome_endpoint_input')),
      'rpc.example:443',
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('welcome_endpoint_update')).hitTestable(),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
