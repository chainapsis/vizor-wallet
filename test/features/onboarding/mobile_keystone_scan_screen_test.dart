@Tags(['mobile'])
library;

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_onboarding_progress_scope.dart';

import 'package:go_router/go_router.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/onboarding/keystone/keystone_onboarding_flow.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_keystone_screens.dart';
import 'package:zcash_wallet/src/rust/frb_generated.dart';
import 'package:zcash_wallet/src/rust/wallet/keystone.dart';
import 'package:zcash_wallet/src/services/qr_scanner.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';

class _RustApiFake implements RustLibApi {
  List<KeystoneAccountInfo> decodedAccounts = const <KeystoneAccountInfo>[];
  Object? decodeError;

  @override
  void crateApiKeystoneResetUrSession() {}

  @override
  Future<List<KeystoneAccountInfo>> crateApiKeystoneDecodeAccountsFromCbor({
    required List<int> cbor,
  }) async {
    final error = decodeError;
    if (error != null) throw error;
    return decodedAccounts;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _rustApi = _RustApiFake();
const _phoneViewPadding = EdgeInsets.only(top: 55);

Widget _app({MobileScannerController? controller}) {
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
    ],
    child: MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      home: MobileKeystoneScanScreen(scannerController: controller),
      builder: (context, child) {
        final mediaQuery = MediaQuery.of(
          context,
        ).copyWith(padding: _phoneViewPadding, viewPadding: _phoneViewPadding);
        return AppTheme(
          data: AppThemeData.dark,
          child: MediaQuery(
            data: mediaQuery,
            child: MobileOnboardingProgressFrame(child: child!),
          ),
        );
      },
    ),
  );
}

Widget _routerApp({
  String initialLocation = '/onboarding/keystone/scan',
  MobileScannerController? controller,
}) {
  final router = GoRouter(
    initialLocation: initialLocation,
    routes: [
      GoRoute(
        path: KeystoneOnboardingStep.scanQrCode.routePath,
        builder: (_, _) =>
            MobileKeystoneScanScreen(scannerController: controller),
      ),
      GoRoute(
        path: KeystoneOnboardingStep.selectAccount.routePath,
        builder: (_, _) => const MobileKeystoneSelectAccountScreen(),
      ),
      GoRoute(
        path: KeystoneOnboardingStep.walletBirthdayHeight.routePath,
        builder: (_, _) => const SizedBox(key: ValueKey('birthday-screen')),
      ),
    ],
  );

  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
    ],
    child: MaterialApp.router(
      localizationsDelegates: appLocalizationsDelegates,
      routerConfig: router,
      builder: (context, child) {
        final mediaQuery = MediaQuery.of(
          context,
        ).copyWith(padding: _phoneViewPadding, viewPadding: _phoneViewPadding);
        return AppTheme(
          data: AppThemeData.dark,
          child: MediaQuery(
            data: mediaQuery,
            child: MobileOnboardingProgressFrame(
              child: child ?? const SizedBox.shrink(),
            ),
          ),
        );
      },
    ),
  );
}

Widget _stackedRouteApp({MobileScannerController? controller}) {
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
    ],
    child: MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      initialRoute: '/scan',
      routes: {
        '/': (_) => const SizedBox(key: ValueKey('previous-screen')),
        '/scan': (_) => MobileKeystoneScanScreen(scannerController: controller),
      },
      builder: (context, child) {
        final mediaQuery = MediaQuery.of(
          context,
        ).copyWith(padding: _phoneViewPadding, viewPadding: _phoneViewPadding);
        return AppTheme(
          data: AppThemeData.dark,
          child: MediaQuery(
            data: mediaQuery,
            child: MobileOnboardingProgressFrame(
              child: child ?? const SizedBox.shrink(),
            ),
          ),
        );
      },
    ),
  );
}

KeystoneAccountInfo _account(int index, {String? name, String? ufvk}) {
  return KeystoneAccountInfo(
    name: name ?? 'Account $index',
    ufvk: ufvk ?? 'u1testaccount$index ... 3123llasdasd',
    index: index,
    seedFingerprint: Uint8List.fromList([index, 0, 0, 0]),
  );
}

void _setViewSize(WidgetTester tester, Size size) {
  tester.view
    ..physicalSize = size
    ..devicePixelRatio = 1.0;
}

void main() {
  setUpAll(() {
    RustLib.initMock(api: _rustApi);
  });

  setUp(() {
    _rustApi
      ..decodedAccounts = const <KeystoneAccountInfo>[]
      ..decodeError = null;
  });

  tearDownAll(RustLib.dispose);

  tearDown(() {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    binding.platformDispatcher.views.first
      ..resetPhysicalSize()
      ..resetDevicePixelRatio();
  });

  testWidgets('keeps the camera top aligned on tall phones', (tester) async {
    _setViewSize(tester, const Size(393, 852));
    final controller = MobileScannerController(autoStart: false);
    addTearDown(controller.dispose);

    controller.value = controller.value.copyWith(isInitialized: true);

    await tester.pumpWidget(_app(controller: controller));
    await tester.pump();

    expect(find.byType(SingleChildScrollView), findsNothing);
    expect(
      find.byKey(const ValueKey('mobile_keystone_scan_explainer')),
      findsNothing,
    );
    expect(_cameraViewportSize(tester), const Size(361, 710));
    expect(_cameraViewportTopLeft(tester), const Offset(16, 126));
  });

  testWidgets('uses the Keystone permission card while access is pending', (
    tester,
  ) async {
    _setViewSize(tester, const Size(393, 852));
    final controller = MobileScannerController(autoStart: false);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_app(controller: controller));
    await tester.pump();

    expect(
      find.byKey(const ValueKey('mobile_keystone_scan_permission_card')),
      findsOneWidget,
    );
    expect(_cameraViewportSize(tester), const Size(361, 710));
    expect(_cameraViewportTopLeft(tester), const Offset(16, 126));
    expect(
      find.byKey(const ValueKey('mobile_keystone_scan_camera')),
      findsNothing,
    );
    expect(
      find.byKey(
        const ValueKey('mobile_keystone_scan_camera'),
        skipOffstage: false,
      ),
      findsOneWidget,
    );
    expect(find.text('Enable camera access'), findsOneWidget);
    expect(
      find.text('A camera is required to connect Keystone.'),
      findsOneWidget,
    );
    expect(find.text('Grant access to your camera'), findsNothing);
    expect(find.text('Scan the address QR code'), findsNothing);
    expect(find.text('Scan a Zcash QR code to continue'), findsNothing);

    controller.value = controller.value.copyWith(isInitialized: true);
    await tester.pump();

    expect(find.text('Loading...'), findsOneWidget);
    expect(find.text('Enable camera access'), findsNothing);
    expect(
      find.byKey(const ValueKey('mobile_keystone_scan_permission_card')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('mobile_keystone_scan_camera')), findsOne);
  });

  testWidgets('keeps the onboarding back button tappable behind the scrim', (
    tester,
  ) async {
    _setViewSize(tester, const Size(393, 852));
    final controller = MobileScannerController(autoStart: false);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_stackedRouteApp(controller: controller));
    await tester.pump();

    expect(
      find.byKey(const ValueKey('mobile_keystone_scan_permission_card')),
      findsOneWidget,
    );

    await tester.tapAt(Offset(AppSpacing.s + 22, _phoneViewPadding.top + 36));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('previous-screen')), findsOneWidget);
  });

  testWidgets('denied access uses the Keystone retry card', (tester) async {
    _setViewSize(tester, const Size(393, 852));
    final controller = MobileScannerController(autoStart: false);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_app(controller: controller));
    await tester.pump();

    controller.value = controller.value.copyWith(
      isInitialized: true,
      error: const MobileScannerException(
        errorCode: MobileScannerErrorCode.permissionDenied,
      ),
    );
    await tester.pump();

    expect(
      find.byKey(const ValueKey('mobile_keystone_scan_permission_card')),
      findsOneWidget,
    );
    expect(find.text("You've denied camera access"), findsOneWidget);
    expect(find.text('Request again'), findsOneWidget);
    expect(find.text('Cancel'), findsNothing);
    expect(find.text('Scan a Zcash QR code to continue'), findsNothing);
    expect(
      find.byKey(const ValueKey('mobile_keystone_scan_camera')),
      findsNothing,
    );
    expect(
      find.byKey(
        const ValueKey('mobile_keystone_scan_camera'),
        skipOffstage: false,
      ),
      findsOneWidget,
    );
  });

  testWidgets('shows scan card once camera permission is granted and running', (
    tester,
  ) async {
    _setViewSize(tester, const Size(393, 852));
    final controller = MobileScannerController(autoStart: false);
    addTearDown(controller.dispose);

    controller.value = controller.value.copyWith(
      isInitialized: true,
      isRunning: true,
    );
    await tester.pumpWidget(_app(controller: controller));
    await tester.pump();

    expect(find.byKey(const ValueKey('mobile_keystone_scan_camera')), findsOne);
    expect(find.text('Scan the Keystone account QR'), findsOneWidget);
    expect(find.text('Scan a Zcash QR code to continue'), findsNothing);
    expect(find.text('Loading...'), findsNothing);
    expect(find.text('Enable camera access'), findsNothing);
    expect(
      find.byKey(const ValueKey('mobile_keystone_scan_permission_card')),
      findsNothing,
    );
  });

  testWidgets('shrinks only the camera viewport on shorter phones', (
    tester,
  ) async {
    _setViewSize(tester, const Size(393, 667));
    final controller = MobileScannerController(autoStart: false);
    addTearDown(controller.dispose);

    controller.value = controller.value.copyWith(isInitialized: true);

    await tester.pumpWidget(_app(controller: controller));
    await tester.pump();

    final cameraSize = _cameraViewportSize(tester);
    expect(find.byType(SingleChildScrollView), findsNothing);
    expect(
      find.byKey(const ValueKey('mobile_keystone_scan_explainer')),
      findsNothing,
    );
    expect(cameraSize, const Size(361, 525));
    expect(_cameraViewportTopLeft(tester), const Offset(16, 126));
  });

  testWidgets('moves to select account after a Keystone account QR scan', (
    tester,
  ) async {
    _setViewSize(tester, const Size(393, 852));
    _rustApi.decodedAccounts = [_account(1), _account(2)];
    final controller = MobileScannerController(autoStart: false);
    addTearDown(controller.dispose);
    controller.value = controller.value.copyWith(
      isInitialized: true,
      isRunning: true,
    );

    await tester.pumpWidget(_routerApp(controller: controller));
    await tester.pump();

    tester
        .widget<AnimatedUrScannerView>(
          find.byKey(const ValueKey('mobile_keystone_scan_camera')),
        )
        .onComplete(
          const ScanResult(urType: 'zcash-accounts', data: [1, 2, 3]),
        );

    await tester.pump();
    await tester.pump();

    expect(find.byType(MobileKeystoneSelectAccountScreen), findsOneWidget);
    expect(find.text('2 accounts found'), findsOneWidget);
    expect(find.text('Account 1'), findsOneWidget);
  });

  testWidgets('resets the scan session when returning from select account', (
    tester,
  ) async {
    _setViewSize(tester, const Size(393, 852));
    _rustApi.decodedAccounts = [_account(1), _account(2)];
    final controller = MobileScannerController(autoStart: false);
    addTearDown(controller.dispose);
    controller.value = controller.value.copyWith(
      isInitialized: true,
      isRunning: true,
    );

    await tester.pumpWidget(_routerApp(controller: controller));
    await tester.pump();

    int token() =>
        tester
                .widget<AnimatedUrScannerView>(
                  find.byKey(const ValueKey('mobile_keystone_scan_camera')),
                )
                .scanSessionResetToken!
            as int;

    final initial = token();

    tester
        .widget<AnimatedUrScannerView>(
          find.byKey(const ValueKey('mobile_keystone_scan_camera')),
        )
        .onComplete(
          const ScanResult(urType: 'zcash-accounts', data: [1, 2, 3]),
        );
    await tester.pump();
    await tester.pump();
    expect(find.byType(MobileKeystoneSelectAccountScreen), findsOneWidget);

    // Backing out to scan a different Keystone QR must reset the scanner so
    // it can complete again instead of staying in its finished state.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.byType(MobileKeystoneScanScreen), findsOneWidget);
    expect(token(), greaterThan(initial));
  });

  testWidgets('stays on scan with an inline error when no accounts decode', (
    tester,
  ) async {
    _setViewSize(tester, const Size(393, 852));
    final controller = MobileScannerController(autoStart: false);
    addTearDown(controller.dispose);

    controller.value = controller.value.copyWith(
      isInitialized: true,
      isRunning: true,
    );

    await tester.pumpWidget(_app(controller: controller));
    await tester.pump();

    tester
        .widget<AnimatedUrScannerView>(
          find.byKey(const ValueKey('mobile_keystone_scan_camera')),
        )
        .onComplete(
          const ScanResult(urType: 'zcash-accounts', data: [1, 2, 3]),
        );

    await tester.pump();
    await tester.pump();

    expect(find.byType(MobileKeystoneScanScreen), findsOneWidget);
    expect(
      find.text('No Zcash accounts were found on this Keystone QR.'),
      findsOneWidget,
    );
  });

  testWidgets('stays on scan when the QR is for another network', (
    tester,
  ) async {
    _setViewSize(tester, const Size(393, 852));
    _rustApi.decodedAccounts = [_account(1, ufvk: 'uviewtest1abc')];
    final controller = MobileScannerController(autoStart: false);
    addTearDown(controller.dispose);
    controller.value = controller.value.copyWith(
      isInitialized: true,
      isRunning: true,
    );

    await tester.pumpWidget(_routerApp(controller: controller));
    await tester.pump();

    tester
        .widget<AnimatedUrScannerView>(
          find.byKey(const ValueKey('mobile_keystone_scan_camera')),
        )
        .onComplete(
          const ScanResult(urType: 'zcash-accounts', data: [1, 2, 3]),
        );
    await tester.pump();
    await tester.pump();

    expect(find.byType(MobileKeystoneSelectAccountScreen), findsNothing);
    expect(
      find.textContaining('Switch your Keystone to Mainnet'),
      findsOneWidget,
    );
  });

  testWidgets(
    'select account redirects back to scan without scanned accounts',
    (tester) async {
      _setViewSize(tester, const Size(393, 852));

      await tester.pumpWidget(
        _routerApp(
          initialLocation: KeystoneOnboardingStep.selectAccount.routePath,
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(find.byType(MobileKeystoneScanScreen), findsOneWidget);
    },
  );

  test('stores the fallback name on selected Keystone accounts', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    container.read(keystoneOnboardingProvider.notifier).setAccounts([
      _account(0, name: '   '),
    ]);

    final state = container.read(keystoneOnboardingProvider);
    expect(state.accounts.single.name, 'Account 1');
    expect(state.selectedAccount?.name, 'Account 1');
  });
}

Size _cameraViewportSize(WidgetTester tester) {
  return tester.getSize(
    find.byKey(const ValueKey('mobile_keystone_scan_card')),
  );
}

Offset _cameraViewportTopLeft(WidgetTester tester) {
  return tester.getTopLeft(
    find.byKey(const ValueKey('mobile_keystone_scan_card')),
  );
}
