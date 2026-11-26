@Tags(['mobile'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/l10n/l10n.dart';
import 'package:zcash_wallet/src/core/navigation/app_route_predicates.dart';
import 'package:zcash_wallet/src/core/navigation/mobile_onboarding_routes.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_biometrics_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_import_birthday_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_previous_wallet_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_welcome_screen.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/app_security_provider.dart';
import 'package:zcash_wallet/src/providers/biometric_unlock_provider.dart';
import 'package:zcash_wallet/src/providers/device_owner_auth_provider.dart';
import 'package:zcash_wallet/src/providers/network_privacy_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/services/device_owner_auth.dart';
import 'package:zcash_wallet/src/services/biometric_unlock.dart';

final _recover = find.byKey(const ValueKey('mobile_previous_wallet_recover'));
final _startFresh = find.byKey(
  const ValueKey('mobile_previous_wallet_start_fresh'),
);

void main() {
  Future<void> enter(WidgetTester tester, String passcode) async {
    for (final digit in passcode.split('')) {
      await tester.tap(find.bySemanticsLabel('Digit $digit'));
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  Future<void> open(
    WidgetTester tester, {
    _RecoverySecurity? security,
    _DeviceAuth? auth,
    _Account? account,
  }) async {
    final router = GoRouter(
      initialLocation: kIosPreviousWalletPath,
      routes: mobileOnboardingRoutes(),
    );
    addTearDown(router.dispose);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(393, 852);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
          appSecurityProvider.overrideWith(
            () => security ?? _RecoverySecurity(),
          ),
          networkPrivacyProvider.overrideWith(_Network.new),
          if (auth != null) deviceOwnerAuthProvider.overrideWithValue(auth),
          if (account != null) accountProvider.overrideWith(() => account),
          syncProvider.overrideWith(_Sync.new),
          biometricUnlockProvider.overrideWith(_Biometric.new),
        ],
        child: MaterialApp.router(
          localizationsDelegates: appLocalizationsDelegates,
          routerConfig: router,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: AppTheme(data: AppThemeData.light, child: child!),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('recovery verifies the old passcode before asking for birthday', (
    tester,
  ) async {
    final security = _RecoverySecurity();
    await open(tester, security: security);
    await tester.tap(_recover);
    await tester.pumpAndSettle();

    await enter(tester, '999999');
    expect(find.text('Incorrect Passcode'), findsOneWidget);
    expect(find.byType(MobileImportBirthdayScreen), findsNothing);
    await enter(tester, '123456');
    expect(find.byType(MobileImportBirthdayScreen), findsOneWidget);
    expect(security.unlocked, isFalse);

    // Both Back actions return to the previous-wallet flow.
    await tester.tap(find.bySemanticsLabel('Back'));
    await tester.pumpAndSettle();
    expect(find.byType(MobileImportBirthdayScreen), findsNothing);
    await tester.tap(find.bySemanticsLabel('Back'));
    await tester.pumpAndSettle();
    expect(_recover, findsOneWidget);
  });

  testWidgets('recovery waits for a matching new passcode before biometrics', (
    tester,
  ) async {
    final account = _Account();
    await open(tester, account: account);
    await tester.tap(_recover);
    await tester.pumpAndSettle();
    await enter(tester, '123456');
    Future<void> enterHeight() async {
      await tester.tap(
        find.byKey(const ValueKey('mobile_import_birthday_mode_height')),
      );
      await tester.pump();
      await tester.enterText(
        find.byKey(const ValueKey('mobile_import_birthday_height')),
        '2500000',
      );
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('mobile_import_birthday_continue')),
      );
      await tester.pumpAndSettle();
    }

    await enterHeight();
    expect(account.recoveryInput, isNull);
    await tester.tap(find.bySemanticsLabel('Back'));
    await tester.pumpAndSettle();
    expect(find.byType(MobileImportBirthdayScreen), findsOneWidget);
    await enterHeight();

    await enter(tester, '654321');
    await enter(tester, '654322');
    expect(account.recoveryInput, isNull);
    expect(find.byType(MobileBiometricsScreen), findsNothing);

    await enter(tester, '654321');
    await enter(tester, '654321');
    expect(account.recoveryInput, ('123456', '654321', 2500000));
    expect(find.byType(MobileBiometricsScreen), findsOneWidget);
  });

  testWidgets('cancelling the warning keeps the previous-wallet choices', (
    tester,
  ) async {
    final auth = _DeviceAuth();
    await open(tester, auth: auth);
    await tester.tap(_startFresh);
    await tester.pumpAndSettle();
    expect(find.text('Delete the saved wallet data?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(_recover, findsOneWidget);
    expect(auth.requests, 0);
    expect(find.byType(MobileWelcomeScreen), findsNothing);
  });

  testWidgets('cancelled device authentication never discards the wallet', (
    tester,
  ) async {
    final auth = _DeviceAuth();
    final account = _Account();
    await open(tester, auth: auth, account: account);
    await tester.tap(_startFresh);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete and continue'));
    await tester.pumpAndSettle();
    expect(auth.requests, 1);
    expect(account.discards, 0);
    expect(_recover, findsOneWidget);
  });

  testWidgets(
    'discard failure can retry and successful discard enters Welcome',
    (tester) async {
      final account = _Account()..fail = true;
      await open(tester, auth: _DeviceAuth(allow: true), account: account);
      Future<void> confirm() async {
        await tester.tap(_startFresh);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Delete and continue'));
        await tester.pumpAndSettle();
      }

      await confirm();
      expect(account.discards, 1);
      final screen = tester.element(find.byType(MobilePreviousWalletScreen));
      expect(find.text(screen.l10n.onboardingResetAppFailed), findsOneWidget);
      expect(find.byType(MobileWelcomeScreen), findsNothing);

      account.fail = false;
      await confirm();
      expect(account.discards, 2);
      expect(find.byType(MobileWelcomeScreen), findsOneWidget);
      expect(find.byType(MobilePreviousWalletScreen), findsNothing);
    },
  );
}

class _RecoverySecurity extends AppSecurityNotifier {
  @override
  AppSecurityState build() => const AppSecurityState(
    isPasswordConfigured: true,
    isUnlocked: false,
    iosKeychainRecoveryPending: true,
  );

  @override
  Future<bool> confirmPassword(String password) async => password == '123456';

  bool get unlocked => state.isUnlocked;

  void markRestored() {
    state = const AppSecurityState(
      isPasswordConfigured: true,
      isUnlocked: true,
      iosRecoveryBiometricsPending: true,
    );
  }
}

class _DeviceAuth extends DeviceOwnerAuth {
  _DeviceAuth({this.allow = false});

  final bool allow;
  int requests = 0;

  @override
  Future<bool> verify({required String reason}) async {
    requests++;
    return allow;
  }
}

class _Account extends AccountNotifier {
  bool fail = false;
  int discards = 0;
  (String, String, int)? recoveryInput;

  @override
  Future<bool> recoverIosKeychainWallet({
    required String passcode,
    required String newPasscode,
    required int birthdayHeight,
    required bool Function() isCurrentRequest,
    required void Function() onDatabaseChanged,
  }) async {
    recoveryInput = (passcode, newPasscode, birthdayHeight);
    (ref.read(appSecurityProvider.notifier) as _RecoverySecurity)
        .markRestored();
    return true;
  }

  @override
  Future<void> discardIosKeychainWallet() async {
    discards++;
    if (fail) throw StateError('fixture discard failure');
    ref.read(appSecurityProvider.notifier).reset();
  }
}

class _Sync extends SyncNotifier {
  @override
  Future<SyncState> build() async => SyncState();

  @override
  bool needsPauseForWalletMutation() => false;

  @override
  Future<void> clearSensitiveStateForLock() async {}
}

class _Biometric extends BiometricUnlockNotifier {
  @override
  Future<BiometricUnlockState> build() async => const BiometricUnlockState(
    availability: BiometricAvailability(
      supported: true,
      enrolled: true,
      kind: BiometricKind.face,
    ),
    enabled: false,
  );

  @override
  Future<void> disable() async {}
}

class _Network extends NetworkPrivacyNotifier {
  @override
  NetworkPrivacyState build() => const NetworkPrivacyState.off();
}
