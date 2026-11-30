@Tags(['mobile'])
library;

import 'dart:async';
import 'dart:ui' show SemanticsAction;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/l10n/l10n.dart';
import 'package:zcash_wallet/src/core/navigation/app_route_predicates.dart';
import 'package:zcash_wallet/src/core/navigation/mobile_onboarding_routes.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_biometrics_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_import_birthday_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_keychain_recovery_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_network_settings_sheet.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_previous_wallet_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_welcome_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/shared/welcome_accent_button.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/app_language_provider.dart';
import 'package:zcash_wallet/src/providers/app_security_provider.dart';
import 'package:zcash_wallet/src/providers/biometric_unlock_provider.dart';
import 'package:zcash_wallet/src/providers/device_owner_auth_provider.dart';
import 'package:zcash_wallet/src/providers/network_privacy_provider.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/services/device_owner_auth.dart';
import 'package:zcash_wallet/src/services/biometric_unlock.dart';

import '../../fakes/fake_app_language_notifier.dart';
import '../../support/app_test_fonts.dart';

final _recover = find.byKey(const ValueKey('mobile_previous_wallet_recover'));
final _startFresh = find.byKey(
  const ValueKey('mobile_previous_wallet_start_fresh'),
);
final _language = find.byKey(const ValueKey('mobile_welcome_language'));
final _settings = find.byKey(const ValueKey('mobile_welcome_network_settings'));

void main() {
  setUpAll(loadAppTestFonts);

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
    _Network? network,
    _Endpoint? endpoint,
    AppBootstrapRetry? reload,
    List<AppLanguage>? savedLanguages,
    Size size = const Size(393, 852),
    FakeViewPadding padding = const FakeViewPadding(),
    double textScale = 1,
  }) async {
    final router = GoRouter(
      initialLocation: kIosPreviousWalletPath,
      routes: mobileOnboardingRoutes(),
    );
    addTearDown(router.dispose);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    tester.view.padding = padding;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPadding);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
          appSecurityProvider.overrideWith(
            () => security ?? _RecoverySecurity(),
          ),
          networkPrivacyProvider.overrideWith(() => network ?? _Network()),
          if (endpoint != null)
            rpcEndpointProvider.overrideWith(() => endpoint),
          if (reload != null)
            appBootstrapRetryProvider.overrideWithValue(reload),
          if (savedLanguages != null)
            ...languagePreviewOverrides(savedLanguages),
          if (auth != null) deviceOwnerAuthProvider.overrideWithValue(auth),
          if (account != null) accountProvider.overrideWith(() => account),
          syncProvider.overrideWith(_Sync.new),
          biometricUnlockProvider.overrideWith(_Biometric.new),
        ],
        child: Consumer(
          builder: (context, ref, _) => MaterialApp.router(
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: appSupportedLocales(),
            locale: ref.watch(appLanguageProvider).locale,
            routerConfig: router,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                disableAnimations: true,
                textScaler: TextScaler.linear(textScale),
              ),
              child: AppTheme(data: AppThemeData.light, child: child!),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'language applies immediately and follows Start fresh to Welcome',
    (tester) async {
      final saved = <AppLanguage>[];
      await open(
        tester,
        account: _Account(),
        auth: _DeviceAuth(allow: true),
        savedLanguages: saved,
      );
      final semantics = tester.ensureSemantics();
      try {
        await tester.pump();
        final language = tester.getSemantics(_language);
        expect(
          language.getSemanticsData().hasAction(SemanticsAction.tap),
          isTrue,
        );
        language.owner!.performAction(language.id, SemanticsAction.tap);
      } finally {
        semantics.dispose();
      }
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('mobile_language_option_ko')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('mobile_language_update')));
      await tester.pumpAndSettle();

      final previous = tester.element(find.byType(MobilePreviousWalletScreen));
      expect(Localizations.localeOf(previous), AppLanguage.ko.locale);
      expect(
        find.text(previous.l10n.onboardingKeychainPreviousWalletTitle),
        findsOne,
      );
      expect(saved, [AppLanguage.ko]);

      await tester.tap(_startFresh);
      await tester.pumpAndSettle();
      await tester.tap(find.text(previous.l10n.onboardingKeychainDiscard));
      await tester.pumpAndSettle();
      final welcome = tester.element(find.byType(MobileWelcomeScreen));
      expect(Localizations.localeOf(welcome), AppLanguage.ko.locale);
      expect(_settings, findsOne);
    },
  );

  testWidgets('network settings open before recovery and hold both actions', (
    tester,
  ) async {
    final account = _Account();
    final network = _Network();
    final endpoint = _Endpoint();
    await open(tester, account: account, network: network, endpoint: endpoint);
    await tester.tap(_settings);
    await tester.pumpAndSettle();
    expect(find.byType(MobileNetworkSettingsSheet), findsOne);
    final field = find.byKey(const ValueKey('welcome_endpoint_input'));
    await tester.enterText(field, 'recovery.example:443');
    await tester.pumpAndSettle();
    final screen = tester.element(find.byType(MobilePreviousWalletScreen));
    final update = find.byKey(const ValueKey('welcome_endpoint_update'));
    await tester.ensureVisible(update);
    await tester.tap(update);
    await tester.pumpAndSettle();

    expect(endpoint.pending, isNotNull);
    tester.widget<AppButton>(_startFresh).onPressed!();
    tester
        .widget<WelcomeAccentButton>(
          find.ancestor(
            of: _recover,
            matching: find.byType(WelcomeAccentButton),
          ),
        )
        .onPressed!();
    await tester.pumpAndSettle();
    expect(find.text(screen.l10n.onboardingKeychainDiscardTitle), findsNothing);
    expect(find.byType(MobileKeychainRecoveryScreen), findsNothing);

    endpoint.finishUpdate();
    await tester.pumpAndSettle();
    expect(find.byType(MobileNetworkSettingsSheet), findsNothing);
    expect(endpoint.current.hostPort, 'recovery.example:443');
    await tester.tap(_recover);
    await tester.pumpAndSettle();
    expect(find.byType(MobileKeychainRecoveryScreen), findsOne);
    expect(_settings, findsNothing);
    await tester.pump(const Duration(seconds: 3));
  });

  for (final (size, padding) in [
    (const Size(320, 568), const FakeViewPadding(top: 44, bottom: 20)),
    (
      const Size(568, 320),
      const FakeViewPadding(left: 44, right: 44, bottom: 21),
    ),
  ]) {
    testWidgets(
      'controls and actions are reachable at ${size.width}x${size.height}',
      (tester) async {
        await open(tester, size: size, padding: padding, textScale: 2);
        expect(tester.takeException(), isNull);
        expect(
          tester.getRect(_settings).right,
          lessThanOrEqualTo(size.width - padding.right),
        );
        final settingsBottom = tester.getRect(_settings).bottom;
        expect(
          tester.getRect(_language).top,
          greaterThanOrEqualTo(padding.top),
        );
        await tester.ensureVisible(_recover);
        expect(
          tester.getRect(_recover).top,
          greaterThanOrEqualTo(settingsBottom),
        );
        await tester.ensureVisible(_startFresh);
        expect(_startFresh.hitTestable(), findsOne);
        expect(_settings.hitTestable(), findsOne);
      },
    );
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

    await enter(tester, '123456');
    await enter(tester, '123456');
    expect(account.recoveryInput, ('123456', '123456', 2500000));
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
    'interrupted discard reloads bootstrap before unlocking actions',
    (tester) async {
      final account = _Account()..interrupted = true;
      final pending = Completer<void>();
      var reloads = 0;
      await open(
        tester,
        account: account,
        auth: _DeviceAuth(allow: true),
        reload: () async {
          reloads++;
          await pending.future;
        },
      );
      await tester.tap(_startFresh);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete and continue'));
      await tester.pumpAndSettle();

      expect(reloads, 1);
      expect(tester.widget<GestureDetector>(_settings).onTap, isNull);
      expect(tester.widget<AppButton>(_startFresh).onPressed, isNull);
      pending.complete();
      await tester.pumpAndSettle();
    },
  );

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
  bool interrupted = false;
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
    if (interrupted) {
      throw const WalletResetException(
        cause: 'fixture interrupted discard',
        dbDeleted: true,
      );
    }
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

class _Endpoint extends RpcEndpointNotifier {
  Completer<void>? pending;
  RpcEndpointConfig get current => state;

  @override
  Future<void> setCustom(String input) async {
    pending = Completer<void>();
    await pending!.future;
    state = state.copyWith(
      lightwalletdUrl: normalizeRpcEndpointUrl(input, allowDefaultPort: true),
      presetId: kCustomRpcEndpointPresetId,
    );
  }

  void finishUpdate() => pending!.complete();
}
