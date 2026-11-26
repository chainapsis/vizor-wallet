@Tags(['mobile'])
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/core/navigation/mobile_onboarding_routes.dart';
import 'package:zcash_wallet/src/core/storage/app_secure_store.dart';
import 'package:zcash_wallet/src/core/storage/ios_keychain_wallet_recovery.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_toast.dart';
import 'package:zcash_wallet/src/providers/biometric_unlock_provider.dart';
import 'package:zcash_wallet/src/providers/app_security_provider.dart';
import 'package:zcash_wallet/src/services/biometric_unlock.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';

class _FakeBiometricUnlock extends BiometricUnlock {
  _FakeBiometricUnlock({required this.avail});

  BiometricAvailability avail;
  String? escrow;
  Completer<BiometricAvailability>? probe;

  @override
  Future<BiometricAvailability> availability() async =>
      probe == null ? avail : await probe!.future;

  @override
  Future<void> enable(String passcode) async => escrow = passcode;

  @override
  Future<void> disable() async => escrow = null;
}

Widget _app(_FakeBiometricUnlock biometric, {bool finishingRecovery = false}) {
  final router = GoRouter(
    initialLocation: '/onboarding/biometrics',
    routes: [
      ...mobileOnboardingRoutes(),
      GoRoute(path: '/home', builder: (_, _) => const Text('home stub')),
    ],
  );
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
      biometricUnlockServiceProvider.overrideWithValue(biometric),
      if (finishingRecovery)
        appSecurityProvider.overrideWith(_RecoveredWalletSecurity.new),
    ],
    child: MaterialApp.router(
      localizationsDelegates: appLocalizationsDelegates,
      routerConfig: router,
      builder: (_, child) => AppTheme(
        data: AppThemeData.light,
        child: AppToastHost(child: child!),
      ),
    ),
  );
}

class _RecoveredWalletSecurity extends AppSecurityNotifier {
  @override
  AppSecurityState build() => const AppSecurityState(
    isPasswordConfigured: true,
    isUnlocked: true,
    iosRecoveryBiometricsPending: true,
  );
}

void main() {
  setUp(() {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    binding.platformDispatcher.views.first
      ..physicalSize = const Size(520, 1100)
      ..devicePixelRatio = 1.0;
    FlutterSecureStorage.setMockInitialValues({});
    AppSecureStore.instance.setSessionPassword('123456');
  });

  tearDown(AppSecureStore.instance.clearSessionPassword);

  testWidgets('enable writes the escrow and lands on home', (tester) async {
    final biometric = _FakeBiometricUnlock(
      avail: const BiometricAvailability(
        supported: true,
        enrolled: true,
        kind: BiometricKind.face,
      ),
    );
    await tester.pumpWidget(_app(biometric));
    await tester.pumpAndSettle();

    expect(find.text('Unlock your wallet\nwith Face ID'), findsOneWidget);
    final title = tester.widget<Text>(
      find.text('Unlock your wallet\nwith Face ID'),
    );
    expect(title.style?.fontSize, AppTypography.displayLarge.fontSize);
    expect(find.bySemanticsLabel('Back'), findsNothing);
    expect(find.text('Enable Face ID'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('mobile_biometrics_enable')),
        matching: find.byWidgetPredicate(
          (widget) => widget is AppIcon && widget.name == AppIcons.faceId,
        ),
      ),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('mobile_biometrics_enable')));
    await tester.pumpAndSettle();

    expect(biometric.escrow, '123456');
    expect(find.text('home stub'), findsOneWidget);
    expect(
      await AppSecureStore.instance.readPlain(kBiometricUnlockEnabledKey),
      'true',
    );
  });

  testWidgets('enable without enrollment explains and stays', (tester) async {
    final biometric = _FakeBiometricUnlock(
      avail: const BiometricAvailability(
        supported: true,
        enrolled: false,
        kind: BiometricKind.face,
      ),
    );
    await tester.pumpWidget(_app(biometric));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('mobile_biometrics_enable')));
    await tester.pumpAndSettle();

    expect(biometric.escrow, isNull);
    expect(find.text('home stub'), findsNothing);
    expect(
      find.textContaining('in your device settings first'),
      findsOneWidget,
    );
  });

  testWidgets('not now skips straight to home', (tester) async {
    final biometric = _FakeBiometricUnlock(
      avail: const BiometricAvailability(
        supported: true,
        enrolled: false,
        kind: BiometricKind.fingerprint,
      ),
    );
    await tester.pumpWidget(_app(biometric));
    await tester.pumpAndSettle();

    expect(
      find.text('Unlock your wallet\nwith your fingerprint'),
      findsOneWidget,
    );
    expect(find.text('Enable fingerprint'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('mobile_biometrics_enable')),
        matching: find.byIcon(Icons.fingerprint),
      ),
      findsOneWidget,
    );
    expect(
      tester
          .getSize(find.byKey(const ValueKey('mobile_biometrics_not_now')))
          .height,
      50,
    );

    await tester.tap(find.byKey(const ValueKey('mobile_biometrics_not_now')));
    await tester.pumpAndSettle();
    expect(find.text('home stub'), findsOneWidget);
  });

  testWidgets('skipping after reopening recovery clears its pending choice', (
    tester,
  ) async {
    final biometric = _FakeBiometricUnlock(
      avail: const BiometricAvailability(
        supported: true,
        enrolled: true,
        kind: BiometricKind.face,
      ),
    )..escrow = '123456';
    final store = AppSecureStore.instance;
    await store.writePlain(kIosRecoveryBiometricsDbNameKey, 'recovered.db');
    await store.writePlain(kBiometricUnlockEnabledKey, 'true');
    await tester.pumpWidget(_app(biometric, finishingRecovery: true));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('mobile_biometrics_not_now')));
    await tester.pumpAndSettle();

    expect(find.text('home stub'), findsOneWidget);
    expect(biometric.escrow, isNull);
    expect(await store.readPlain(kIosRecoveryBiometricsDbNameKey), isNull);
  });

  testWidgets('Touch ID uses Apple copy and artwork after the probe', (
    tester,
  ) async {
    final biometric = _FakeBiometricUnlock(
      avail: const BiometricAvailability(
        supported: true,
        enrolled: true,
        kind: BiometricKind.touchId,
      ),
    )..probe = Completer<BiometricAvailability>();
    await tester.pumpWidget(_app(biometric));
    await tester.pump();

    expect(find.textContaining('Face ID'), findsNothing);
    expect(find.text('Enable biometrics'), findsOneWidget);
    expect(
      tester
          .widget<AppButton>(
            find.byKey(const ValueKey('mobile_biometrics_enable')),
          )
          .onPressed,
      isNull,
    );

    biometric.probe!.complete(biometric.avail);
    await tester.pumpAndSettle();
    expect(find.text('Unlock your wallet\nwith Touch ID'), findsOneWidget);
    expect(find.text('Enable Touch ID'), findsOneWidget);
    expect(
      find.byWidgetPredicate((w) => w is AppIcon && w.name == AppIcons.touchId),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.fingerprint), findsNothing);
    await tester.tap(find.text('Enable Touch ID'));
    await tester.pumpAndSettle();
    expect(biometric.escrow, '123456');
    expect(find.text('home stub'), findsOneWidget);
  });

  testWidgets('a device without biometric hardware skips the screen', (
    tester,
  ) async {
    final biometric = _FakeBiometricUnlock(
      avail: BiometricAvailability.unavailable,
    );
    await tester.pumpWidget(_app(biometric));
    await tester.pumpAndSettle();

    expect(find.text('home stub'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_biometrics_enable')),
      findsNothing,
    );
  });
}
