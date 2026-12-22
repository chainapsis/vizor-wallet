@Tags(['mobile'])
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart' show SystemChannels;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/app.dart' show buildIncomingLinkHostForTest;
import 'package:zcash_wallet/src/core/navigation/external_action_guard_provider.dart';
import 'package:zcash_wallet/src/services/incoming_uri_service.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';

import '../../fakes/fake_sync_notifier.dart';
import '../../fakes/recording_sensitive_privacy_controller.dart';
import '../../support/app_test_fonts.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/clipboard/sensitive_clipboard.dart';
import 'package:zcash_wallet/src/core/layout/mobile/app_mobile_sheet.dart';
import 'package:zcash_wallet/src/core/layout/mobile/mobile_top_nav.dart';
import 'package:zcash_wallet/src/core/privacy/sensitive_privacy_overlay.dart';
import 'package:zcash_wallet/src/core/security/software_wallet_secret.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/passcode_widgets.dart';
import 'package:zcash_wallet/src/features/settings/screens/mobile/mobile_seed_phrase_screen.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/app_security_provider.dart';
import 'package:zcash_wallet/src/providers/biometric_unlock_provider.dart';
import 'package:zcash_wallet/src/services/biometric_unlock.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';

const _mnemonic =
    'abandon ability able about above absent absorb abstract absurd abuse access accident';
const _bip39Passphrase = 'mobile recovery passphrase';

const _accountState = AccountState(
  accounts: [AccountInfo(uuid: 'account-1', name: 'Knight', order: 0)],
  activeAccountUuid: 'account-1',
);

AppBootstrapState _bootstrap() => AppBootstrapState(
  initialLocation: '/settings/seed-phrase',
  initialAccountState: _accountState,
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: 'main',
  rpcEndpointConfig: defaultRpcEndpointConfig('main'),
  themeMode: ThemeMode.light,
  privacyModeEnabled: false,
  isPasswordConfigured: true,
  isUnlocked: true,
  passwordRotationRecoveryFailed: false,
);

class _FakeSecurityNotifier extends AppSecurityNotifier {
  @override
  Future<bool> confirmPassword(String password) async => true;
}

class _ControlledSecurityNotifier extends AppSecurityNotifier {
  _ControlledSecurityNotifier(this.result);

  final Future<bool> result;

  @override
  Future<bool> confirmPassword(String password) => result;
}

class _FakeAccountNotifier extends AccountNotifier {
  _FakeAccountNotifier([
    this.initialState = _accountState,
    this.bip39Passphrase = _bip39Passphrase,
    this.mnemonic = _mnemonic,
  ]);

  final AccountState initialState;
  final String bip39Passphrase;
  final String mnemonic;
  final requestedMnemonicUuids = <String>[];
  final backedUpUuids = <String>[];
  final snoozedUuids = <String>[];
  bool failSave = false;
  Completer<void>? pendingSave;

  @override
  Future<void> markBackedUp(String uuid) async {
    if (failSave) throw StateError("save failed");
    await pendingSave?.future;
    backedUpUuids.add(uuid);
    _update(
      uuid,
      (account) => account.copyWith(
        setupPending: false,
        clearBackupReminderSnooze: true,
      ),
    );
  }

  @override
  Future<void> snoozeBackupReminder(String uuid, {DateTime? now}) async {
    if (failSave) throw StateError("save failed");
    await pendingSave?.future;
    snoozedUuids.add(uuid);
    _update(
      uuid,
      (account) => account.copyWith(
        backupReminderSnoozedUntilUtc: DateTime.now().toUtc().add(
          const Duration(days: 2),
        ),
        backupReminderSnoozeCount: 1,
      ),
    );
  }

  void _update(String uuid, AccountInfo Function(AccountInfo) update) {
    final current = state.requireValue;
    state = AsyncData(
      current.copyWith(
        accounts: [
          for (final account in current.accounts)
            if (account.uuid == uuid) update(account) else account,
        ],
      ),
    );
  }

  @override
  FutureOr<AccountState> build() => initialState;

  @override
  Future<SoftwareWalletSecret?> getSoftwareWalletSecretForAccount(
    String uuid,
  ) async {
    requestedMnemonicUuids.add(uuid);
    return SoftwareWalletSecret(
      mnemonic: mnemonic,
      bip39Passphrase: bip39Passphrase,
    );
  }

  void setActiveAccount(String uuid) {
    state = AsyncData(state.requireValue.copyWith(activeAccountUuid: uuid));
  }
}

class _FakeBiometricUnlock extends BiometricUnlock {
  @override
  Future<BiometricAvailability> availability() async =>
      BiometricAvailability.unavailable;
}

class _FakeBiometricController {
  _FakeBiometricController({required this.initialState});

  BiometricUnlockState initialState;
  String? passcode;
  Future<String?>? readResult;
  Future<BiometricUnlockState>? availabilityResult;
  var reads = 0;
  String? lastReason;
}

class _FakeBiometricNotifier extends BiometricUnlockNotifier {
  _FakeBiometricNotifier(this.controller);

  final _FakeBiometricController controller;

  @override
  Future<BiometricUnlockState> build() async =>
      await controller.availabilityResult ?? controller.initialState;

  @override
  Future<String?> readPasscode({required String reason}) async {
    controller.reads += 1;
    controller.lastReason = reason;
    final result = controller.readResult;
    if (result != null) return result;
    return controller.passcode;
  }
}

const _faceBiometricState = BiometricUnlockState(
  availability: BiometricAvailability(
    supported: true,
    enrolled: true,
    kind: BiometricKind.face,
  ),
  enabled: true,
);

const _fingerprintBiometricState = BiometricUnlockState(
  availability: BiometricAvailability(
    supported: true,
    enrolled: true,
    kind: BiometricKind.fingerprint,
  ),
  enabled: true,
);

Widget _app({
  Stream<void>? screenshotStream,
  SensitivePrivacyOverlayController? privacyOverlayController,
  _FakeBiometricController? biometric,
  String? accountUuid,
  AccountNotifier Function()? accountNotifier,
  AppSecurityNotifier Function()? securityNotifier,
  Future<int> Function(String accountUuid)? birthdayHeightLoader,
  Future<int> Function(int height)? birthdayBlockTimeLoader,
  TextScaler textScaler = TextScaler.noScaling,
  EdgeInsets safeAreaPadding = EdgeInsets.zero,
  bool showBackupIntro = false,
}) {
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(_bootstrap()),
      accountProvider.overrideWith(accountNotifier ?? _FakeAccountNotifier.new),
      // The account header reads the balance from sync.
      syncProvider.overrideWith(FakeSyncNotifier.new),
      appSecurityProvider.overrideWith(
        securityNotifier ?? _FakeSecurityNotifier.new,
      ),
      if (biometric == null)
        biometricUnlockServiceProvider.overrideWithValue(_FakeBiometricUnlock())
      else
        biometricUnlockProvider.overrideWith(
          () => _FakeBiometricNotifier(biometric),
        ),
    ],
    child: MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: textScaler,
          padding: safeAreaPadding,
          viewPadding: safeAreaPadding,
        ),
        child: AppTheme(data: AppThemeData.light, child: child!),
      ),
      home: MobileSeedPhraseScreen(
        showBackupIntro: showBackupIntro,
        accountUuid: accountUuid,
        screenshotStream: screenshotStream,
        privacyOverlayController: privacyOverlayController,
        loadBirthday: birthdayHeightLoader != null,
        birthdayHeightLoader: birthdayHeightLoader,
        birthdayBlockTimeLoader: birthdayBlockTimeLoader,
      ),
    ),
  );
}

Widget _routerApp(
  GoRouter router, {
  _FakeAccountNotifier? accountNotifier,
  IncomingUriService? incomingUris,
}) {
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(_bootstrap()),
      accountProvider.overrideWith(
        () => accountNotifier ?? _FakeAccountNotifier(),
      ),
      appSecurityProvider.overrideWith(_FakeSecurityNotifier.new),
      biometricUnlockServiceProvider.overrideWithValue(_FakeBiometricUnlock()),
      // The account header reads the balance from sync.
      syncProvider.overrideWith(FakeSyncNotifier.new),
      if (incomingUris != null)
        incomingUriServiceProvider.overrideWithValue(incomingUris),
    ],
    child: MaterialApp.router(
      localizationsDelegates: appLocalizationsDelegates,
      routerConfig: router,
      builder: (_, child) => AppTheme(
        data: AppThemeData.light,
        child: incomingUris == null
            ? child!
            : buildIncomingLinkHostForTest(router: router, child: child!),
      ),
    ),
  );
}

Future<void> _revealSecret(WidgetTester tester) async {
  for (final digit in '111111'.split('')) {
    await tester.ensureVisible(find.bySemanticsLabel('Digit $digit'));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Digit $digit'));
    await tester.pump();
  }
  await tester.pump();
}

void main() {
  setUp(() {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    binding.platformDispatcher.views.first
      ..physicalSize = const Size(520, 1100)
      ..devicePixelRatio = 1.0;
  });

  for (final snooze in [false, true]) {
    for (final failSave in [false, true]) {
      testWidgets(
        'mobile backup ${snooze ? 'deferral' : 'completion'} blocks external navigation through ${failSave ? 'failure and retry' : 'success'}',
        (tester) async {
          final account = _FakeAccountNotifier(
            _accountState.copyWith(
              accounts: [
                _accountState.accounts.first.copyWith(setupPending: true),
              ],
            ),
          )..pendingSave = Completer<void>();
          final incomingUris = _FakeIncomingUriService();
          addTearDown(incomingUris.dispose);
          final privacy = SensitivePrivacyOverlayController(
            initiallySafe: true,
          );
          addTearDown(privacy.dispose);
          final router = GoRouter(
            initialLocation: '/setup/backup',
            routes: [
              GoRoute(
                path: '/home',
                builder: (_, _) => const Text('Home destination'),
              ),
              GoRoute(
                path: '/setup/backup',
                builder: (_, _) => MobileSeedPhraseScreen(
                  accountUuid: 'account-1',
                  showBackupIntro: true,
                  privacyOverlayController: privacy,
                  screenshotStream: const Stream.empty(),
                  loadBirthday: false,
                ),
              ),
            ],
          );
          addTearDown(router.dispose);
          await tester.pumpWidget(
            _routerApp(
              router,
              accountNotifier: account,
              incomingUris: incomingUris,
            ),
          );
          await tester.pumpAndSettle();
          if (!snooze) {
            await tester.tap(
              find.byKey(const ValueKey('mobile_seed_backup_intro_continue')),
            );
            await tester.pumpAndSettle();
            await _revealSecret(tester);
          }
          final screen = tester.element(find.byType(MobileSeedPhraseScreen));
          final container = ProviderScope.containerOf(screen, listen: false);
          final back = tester
              .widget<MobileTopNav>(find.byType(MobileTopNav))
              .onBack!;
          final action = find.byKey(
            ValueKey(
              snooze
                  ? 'mobile_seed_backup_remind_later'
                  : 'mobile_seed_backed_up',
            ),
          );
          await tester.tap(action);
          await tester.pump();
          back();
          incomingUris.emit('https://link.vizor.cash');
          await tester.pumpAndSettle();
          expect(find.byType(MobileSeedPhraseScreen), findsOneWidget);
          expect(
            container
                .read(externalActionGuardProvider)
                .blocks(ExternalAction.navigation),
            isTrue,
          );
          if (failSave) {
            account.pendingSave!.completeError(StateError('late failure'));
            await tester.pumpAndSettle();
            expect(find.byType(MobileSeedPhraseScreen), findsOneWidget);
            expect(find.text('Couldn’t save that. Try again.'), findsOneWidget);
            expect(
              container.read(externalActionGuardProvider).activeHoldCount,
              0,
            );
            account.pendingSave = Completer<void>();
            await tester.tap(action);
            await tester.pump();
          }
          account.pendingSave!.complete();
          await tester.pumpAndSettle();
          expect(find.text('Home destination'), findsOneWidget);
          expect(
            container.read(externalActionGuardProvider).activeHoldCount,
            0,
          );
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  for (final snooze in [false, true]) {
    testWidgets(
      snooze
          ? 'Home backup snoozes before revealing and returns directly Home'
          : 'Home backup completion returns directly Home with no education redirect',
      (tester) async {
        final account = _FakeAccountNotifier(
          _accountState.copyWith(
            accounts: [
              _accountState.accounts.first.copyWith(setupPending: true),
            ],
          ),
        );
        final privacy = SensitivePrivacyOverlayController();
        addTearDown(privacy.dispose);
        final router = GoRouter(
          initialLocation: '/setup/backup',
          routes: [
            GoRoute(
              path: '/home',
              builder: (_, _) => const Text('Home destination'),
            ),
            GoRoute(
              path: '/setup/backup',
              builder: (_, _) => MobileSeedPhraseScreen(
                accountUuid: 'account-1',
                showBackupIntro: true,
                privacyOverlayController: privacy,
                screenshotStream: const Stream.empty(),
                loadBirthday: false,
              ),
            ),
          ],
        );
        addTearDown(router.dispose);
        await tester.pumpWidget(_routerApp(router, accountNotifier: account));
        await tester.pumpAndSettle();
        expect(find.text('Remind me later'), findsOneWidget);
        expect(find.text('abandon'), findsNothing);
        if (snooze) {
          await tester.tap(
            find.byKey(const ValueKey('mobile_seed_backup_remind_later')),
          );
        } else {
          await tester.tap(
            find.byKey(const ValueKey('mobile_seed_backup_intro_continue')),
          );
          await tester.pumpAndSettle();
          await _revealSecret(tester);
          expect(find.text('Remind me later'), findsNothing);
          await tester.tap(find.byKey(const ValueKey('mobile_seed_backed_up')));
        }
        await tester.pumpAndSettle();
        expect(find.text('Home destination'), findsOneWidget);
        expect(account.snoozedUuids, snooze ? ['account-1'] : isEmpty);
        expect(account.backedUpUuids, snooze ? isEmpty : ['account-1']);
        expect(account.state.requireValue.accounts.first.setupPending, snooze);
      },
    );
  }

  testWidgets(
    'failed completion keeps the phrase and completion button available',
    (tester) async {
      final account = _FakeAccountNotifier(
        _accountState.copyWith(
          accounts: [_accountState.accounts.first.copyWith(setupPending: true)],
        ),
      )..failSave = true;
      await tester.pumpWidget(_app(accountNotifier: () => account));
      await tester.pumpAndSettle();
      await _revealSecret(tester);
      await tester.tap(find.byKey(const ValueKey('mobile_seed_backed_up')));
      await tester.pump();
      expect(find.text('abandon'), findsOneWidget);
      expect(account.state.requireValue.accounts.first.setupPending, isTrue);
      await tester.pump(const Duration(seconds: 5));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'compact backup reveal at 200 percent keeps the completion action visible',
    (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      addTearDown(tester.view.resetPhysicalSize);
      final account = _FakeAccountNotifier(
        _accountState.copyWith(
          accounts: [_accountState.accounts.first.copyWith(setupPending: true)],
        ),
      );
      await tester.pumpWidget(
        _app(accountNotifier: () => account, textScaler: TextScaler.linear(2)),
      );
      await tester.pumpAndSettle();
      await _revealSecret(tester);
      await tester.pumpAndSettle();
      final action = find.byKey(const ValueKey('mobile_seed_backed_up'));
      final bounds = tester.getRect(action);
      expect(bounds.bottom, lessThanOrEqualTo(568));
      expect(bounds.top, greaterThan(0));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('confirm gate uses the shared passcode layout', (tester) async {
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();

    expect(find.text('Confirm Access'), findsNothing);
    expect(find.text('Enter Passcode'), findsOneWidget);
    expect(find.text('Confirm your access'), findsOneWidget);
    final title = tester.widget<Text>(find.text('Enter Passcode'));
    expect(title.style?.fontSize, AppTypography.displayLarge.fontSize);
    expect(find.byType(PasscodeNumpad), findsOneWidget);
    expect(find.bySemanticsLabel('Passcode help'), findsNothing);
  });

  testWidgets('reveals the requested account without making it active', (
    tester,
  ) async {
    const accountState = AccountState(
      accounts: [
        AccountInfo(uuid: 'account-1', name: 'Current', order: 0),
        AccountInfo(uuid: 'account-2', name: 'Other', order: 1),
      ],
      activeAccountUuid: 'account-1',
    );
    final accountNotifier = _FakeAccountNotifier(accountState);

    await tester.pumpWidget(
      _app(accountUuid: 'account-2', accountNotifier: () => accountNotifier),
    );
    await _revealSecret(tester);

    expect(accountNotifier.requestedMnemonicUuids, ['account-2']);
    expect(accountNotifier.state.requireValue.activeAccountUuid, 'account-1');
    expect(find.text('abandon'), findsOneWidget);
    expect(find.text('BIP39 Passphrase'), findsOneWidget);
    expect(find.text(_bip39Passphrase), findsOneWidget);
  });

  testWidgets('small screen with large text keeps passcode entry usable', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    await tester.pumpWidget(
      _app(
        textScaler: TextScaler.linear(2),
        safeAreaPadding: const EdgeInsets.only(top: 55, bottom: 24),
        biometric: _FakeBiometricController(initialState: _faceBiometricState),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.bySemanticsLabel('Sign in with Face ID'));
    await tester.pumpAndSettle();
    expect(
      find.bySemanticsLabel('Sign in with Face ID').hitTestable(),
      findsOneWidget,
    );
    await tester.ensureVisible(find.bySemanticsLabel('Digit 1'));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Digit 1').hitTestable(), findsOneWidget);
    await _revealSecret(tester);
    expect(find.text('abandon'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final layout in [
    (width: 393.0, scale: 1.0, columns: 3),
    (width: 393.0, scale: 1.3, columns: 3),
    (width: 393.0, scale: 2.0, columns: 2),
    (width: 320.0, scale: 2.0, columns: 1),
  ]) {
    testWidgets(
      'recovery shows all 24 words at ${layout.width} and ${layout.scale}x',
      (tester) async {
        await loadAppTestFonts();
        const phrase =
            '$_mnemonic account accuse achieve acid acoustic acquire across act action actor actress actual';
        tester.view.physicalSize = Size(layout.width, 852);
        await tester.pumpWidget(
          _app(
            textScaler: TextScaler.linear(layout.scale),
            accountNotifier: () =>
                _FakeAccountNotifier(_accountState, '', phrase),
          ),
        );
        await _revealSecret(tester);
        await tester.pumpAndSettle();

        final words = phrase.split(' ');
        final first = tester.getRect(find.text('01'));
        final copy = tester.getRect(
          find.byKey(const ValueKey('mobile_seed_copy')),
        );
        expect(copy.bottom, lessThan(first.top));
        final header = find.descendant(
          of: find.byType(Wrap),
          matching: find.text('Secret Passphrase'),
        );
        expect(tester.getRect(header).overlaps(copy), isFalse);
        for (final (index, word) in words.indexed) {
          final finder = find.text(word);
          final paragraph = tester.renderObject<RenderParagraph>(finder);
          expect(paragraph.didExceedMaxLines, isFalse);
          expect(
            paragraph.size.width,
            greaterThanOrEqualTo(
              paragraph.getMaxIntrinsicWidth(double.infinity),
            ),
          );
          final number = tester.getRect(
            find.text((index + 1).toString().padLeft(2, '0')),
          );
          final value = tester.getRect(finder);
          expect(number.right, lessThan(value.left));
          expect(number.center.dy, closeTo(value.center.dy, 0.01));
          final startOfRow = index - index % layout.columns;
          expect(
            value.center.dy,
            tester.getCenter(find.text(words[startOfRow])).dy,
          );
          if (index > 0 && startOfRow == index) {
            expect(
              value.top,
              greaterThan(tester.getBottomLeft(find.text(words[index - 1])).dy),
            );
          }
        }
        if (layout.scale == 1) {
          expect(tester.getTopLeft(find.text('02')).dx - first.left, 94);
          expect(tester.getTopLeft(find.text('04')).dy - first.top, 36);
        }
        await tester.ensureVisible(find.text(words.last));
        await tester.pumpAndSettle();
        expect(find.text(words.last).hitTestable(), findsOneWidget);
      },
    );
  }

  testWidgets('a long unbroken BIP39 passphrase wraps at default size', (
    tester,
  ) async {
    await loadAppTestFonts();
    const passphrase =
        '0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ';
    tester.view.physicalSize = const Size(320, 568);
    await tester.pumpWidget(
      _app(
        accountNotifier: () => _FakeAccountNotifier(_accountState, passphrase),
      ),
    );
    await _revealSecret(tester);
    final value = tester.renderObject<RenderParagraph>(find.text(passphrase));
    expect(value.didExceedMaxLines, isFalse);
    expect(
      value.getMaxIntrinsicWidth(double.infinity),
      greaterThan(value.size.width),
    );
    expect(
      value.size.height,
      greaterThan(value.getMinIntrinsicHeight(double.infinity)),
    );
  });

  testWidgets('large text keeps a long BIP39 value and copy control usable', (
    tester,
  ) async {
    const longPassphrase =
        'a long recovery passphrase with symbols #123 and additional words';
    String? copiedText;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copiedText = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(() {
      SensitiveClipboard.debugCancelPendingExpiration();
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });
    tester.view.physicalSize = const Size(320, 568);
    await tester.pumpWidget(
      _app(
        textScaler: TextScaler.linear(2),
        accountNotifier: () =>
            _FakeAccountNotifier(_accountState, longPassphrase),
        birthdayHeightLoader: (_) async => 3000000,
        birthdayBlockTimeLoader: (_) async =>
            DateTime(2026, 9, 1).millisecondsSinceEpoch ~/ 1000,
      ),
    );
    await _revealSecret(tester);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    final value = find.byKey(const ValueKey('mobile_bip39_passphrase_value'));
    await tester.ensureVisible(value);
    await tester.pumpAndSettle();
    final paragraph = tester.renderObject<RenderParagraph>(value);
    expect(paragraph.didExceedMaxLines, isFalse);
    expect(
      paragraph.size.height,
      greaterThan(paragraph.getMinIntrinsicHeight(double.infinity)),
    );
    expect(
      find.bySemanticsLabel('Copy BIP39 passphrase').hitTestable(),
      findsOneWidget,
    );
    await tester.tap(find.bySemanticsLabel('Copy BIP39 passphrase'));
    await tester.pump();
    expect(copiedText, longPassphrase);
    SensitiveClipboard.debugCancelPendingExpiration();
    await tester.ensureVisible(find.text('3000000'));
    await tester.pumpAndSettle();
    expect(find.text('September 1, 2026'), findsOneWidget);
    expect(
      find.bySemanticsLabel('Copy Birthday block height').hitTestable(),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('hides the BIP39 section when no passphrase was stored', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(accountNotifier: () => _FakeAccountNotifier(_accountState, '')),
    );
    await _revealSecret(tester);

    expect(find.text('abandon'), findsOneWidget);
    expect(find.text('BIP39 Passphrase'), findsNothing);
    expect(find.bySemanticsLabel('Copy BIP39 passphrase'), findsNothing);
  });

  testWidgets('ignores a stale birthday load after the account changes', (
    tester,
  ) async {
    const accountState = AccountState(
      accounts: [
        AccountInfo(uuid: 'account-1', name: 'Current', order: 0),
        AccountInfo(uuid: 'account-2', name: 'Other', order: 1),
      ],
      activeAccountUuid: 'account-1',
    );
    final accountNotifier = _FakeAccountNotifier(accountState);
    final birthdayLoads = <String, Completer<int>>{
      'account-1': Completer<int>(),
      'account-2': Completer<int>(),
    };
    final requestedBlockTimes = <int>[];

    await tester.pumpWidget(
      _app(
        accountNotifier: () => accountNotifier,
        birthdayHeightLoader: (uuid) => birthdayLoads[uuid]!.future,
        birthdayBlockTimeLoader: (height) async {
          requestedBlockTimes.add(height);
          return 0;
        },
      ),
    );
    await _revealSecret(tester);

    accountNotifier.setActiveAccount('account-2');
    await tester.pump();
    expect(
      find.text('Selected account changed. Enter your passcode again.'),
      findsOneWidget,
    );

    await _revealSecret(tester);
    birthdayLoads['account-1']!.complete(111);
    await tester.pump();

    expect(find.text('111'), findsNothing);
    expect(requestedBlockTimes, isEmpty);

    birthdayLoads['account-2']!.complete(222);
    await tester.pumpAndSettle();

    expect(find.text('222'), findsOneWidget);
    expect(requestedBlockTimes, [222]);
  });

  testWidgets('requires another confirmation when the account changes', (
    tester,
  ) async {
    const accountState = AccountState(
      accounts: [
        AccountInfo(uuid: 'account-1', name: 'Current', order: 0),
        AccountInfo(uuid: 'account-2', name: 'Other', order: 1),
      ],
      activeAccountUuid: 'account-1',
    );
    final accountNotifier = _FakeAccountNotifier(accountState);
    final confirmation = Completer<bool>();

    await tester.pumpWidget(
      _app(
        accountNotifier: () => accountNotifier,
        securityNotifier: () =>
            _ControlledSecurityNotifier(confirmation.future),
      ),
    );
    await _revealSecret(tester);

    accountNotifier.setActiveAccount('account-2');
    await tester.pump();
    confirmation.complete(true);
    await tester.pumpAndSettle();

    expect(accountNotifier.requestedMnemonicUuids, isEmpty);
    expect(find.text('abandon'), findsNothing);
    expect(
      find.text('Selected account changed. Enter your passcode again.'),
      findsOneWidget,
    );
  });

  for (final backupIntro in [false, true]) {
    testWidgets(
      'iOS Face ID seed gate waits for its button (backup: $backupIntro)',
      (tester) async {
        final biometric = _FakeBiometricController(
          initialState: _faceBiometricState,
        )..passcode = '111111';
        final account = _FakeAccountNotifier();
        final privacy = RecordingSensitivePrivacyController();
        addTearDown(privacy.dispose);
        await tester.pumpWidget(
          _app(
            biometric: biometric,
            accountNotifier: () => account,
            privacyOverlayController: privacy,
            showBackupIntro: backupIntro,
          ),
        );
        await tester.pumpAndSettle();
        if (backupIntro) {
          await tester.tap(
            find.byKey(const ValueKey('mobile_seed_backup_intro_continue')),
          );
          await tester.pumpAndSettle();
        }
        expect(biometric.reads, 0);
        expect(privacy.begins, 0);
        expect(privacy.ends, 0);
        expect(account.requestedMnemonicUuids, isEmpty);
        expect(find.text('abandon'), findsNothing);
        expect(find.byType(PasscodeNumpad), findsOneWidget);
        await tester.tap(find.byType(PasscodeBiometricButton));
        await tester.pumpAndSettle();
        expect(biometric.reads, 1);
        expect(privacy.begins, 1);
        expect(privacy.ends, 1);
        expect(account.requestedMnemonicUuids, ['account-1']);
        expect(find.text('abandon'), findsOneWidget);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  testWidgets('iOS Touch ID seed access still prompts automatically', (
    tester,
  ) async {
    final biometric = _FakeBiometricController(
      initialState: const BiometricUnlockState(
        availability: BiometricAvailability(
          supported: true,
          enrolled: true,
          kind: BiometricKind.touchId,
        ),
        enabled: true,
      ),
    )..passcode = '111111';
    final account = _FakeAccountNotifier();
    await tester.pumpWidget(
      _app(biometric: biometric, accountNotifier: () => account),
    );
    await tester.pumpAndSettle();
    expect(biometric.reads, 1);
    expect(account.requestedMnemonicUuids, ['account-1']);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('late iOS Face ID availability preserves manual seed access', (
    tester,
  ) async {
    final availability = Completer<BiometricUnlockState>();
    final access = Completer<bool>();
    final biometric = _FakeBiometricController(
      initialState: _faceBiometricState,
    )..availabilityResult = availability.future;
    final account = _FakeAccountNotifier();
    await tester.pumpWidget(
      _app(
        biometric: biometric,
        accountNotifier: () => account,
        securityNotifier: () => _ControlledSecurityNotifier(access.future),
      ),
    );
    await _revealSecret(tester);
    availability.complete(_faceBiometricState);
    await tester.pump();
    access.complete(true);
    await tester.pumpAndSettle();
    expect(biometric.reads, 0);
    expect(account.requestedMnemonicUuids, ['account-1']);
    expect(find.text('abandon'), findsOneWidget);
    expect(
      find.text('Selected account changed. Enter your passcode again.'),
      findsNothing,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets(
    'iOS Face ID seed cancellation keeps the keypad and retry available',
    (tester) async {
      final biometric = _FakeBiometricController(
        initialState: _faceBiometricState,
      );
      final account = _FakeAccountNotifier();
      await tester.pumpWidget(
        _app(biometric: biometric, accountNotifier: () => account),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byType(PasscodeBiometricButton));
      await tester.pumpAndSettle();
      expect(biometric.reads, 1);
      expect(account.requestedMnemonicUuids, isEmpty);
      expect(find.byType(PasscodeBiometricButton), findsOneWidget);
      await _revealSecret(tester);
      await tester.pumpAndSettle();
      expect(account.requestedMnemonicUuids, ['account-1']);
      expect(biometric.reads, 1);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets('confirm gate keeps biometric retry after prompt cancel', (
    tester,
  ) async {
    final biometric = _FakeBiometricController(
      initialState: _faceBiometricState,
    );
    await tester.pumpWidget(_app(biometric: biometric));
    await tester.pumpAndSettle();

    expect(biometric.reads, 1);
    expect(find.text('Enter Passcode'), findsOneWidget);
    expect(find.bySemanticsLabel('Sign in with Face ID'), findsOneWidget);

    biometric.passcode = '111111';
    await tester.tap(find.bySemanticsLabel('Sign in with Face ID'));
    await tester.pumpAndSettle();

    expect(biometric.reads, 2);
    expect(biometric.lastReason, 'Confirm access to your secret passphrase');
    expect(find.text('abandon'), findsOneWidget);
  });

  testWidgets('confirm gate labels fingerprint retry by modality', (
    tester,
  ) async {
    final biometric = _FakeBiometricController(
      initialState: _fingerprintBiometricState,
    );
    await tester.pumpWidget(_app(biometric: biometric));
    await tester.pumpAndSettle();

    expect(biometric.reads, 1);
    expect(find.bySemanticsLabel('Sign in with fingerprint'), findsOneWidget);
    expect(find.bySemanticsLabel('Sign in with Face ID'), findsNothing);
    expect(find.byIcon(Icons.fingerprint), findsOneWidget);
  });

  testWidgets(
    'biometric confirmation rejects an account change',
    (tester) async {
      const accountState = AccountState(
        accounts: [
          AccountInfo(uuid: 'account-1', name: 'Current', order: 0),
          AccountInfo(uuid: 'account-2', name: 'Other', order: 1),
        ],
        activeAccountUuid: 'account-1',
      );
      final accountNotifier = _FakeAccountNotifier(accountState);
      final biometricResult = Completer<String?>();
      final biometric = _FakeBiometricController(
        initialState: _faceBiometricState,
      )..readResult = biometricResult.future;

      await tester.pumpWidget(
        _app(biometric: biometric, accountNotifier: () => accountNotifier),
      );
      await tester.pumpAndSettle();
      if (defaultTargetPlatform == TargetPlatform.iOS) {
        await tester.tap(find.byType(PasscodeBiometricButton));
        await tester.pump();
      }
      expect(biometric.reads, 1);

      accountNotifier.setActiveAccount('account-2');
      await tester.pump();
      biometricResult.complete('111111');
      await tester.pumpAndSettle();

      expect(accountNotifier.requestedMnemonicUuids, isEmpty);
      expect(find.text('abandon'), findsNothing);
      expect(
        find.text('Selected account changed. Enter your passcode again.'),
        findsOneWidget,
      );
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets('shows the screenshot warning after the phrase is revealed', (
    tester,
  ) async {
    final screenshots = StreamController<void>();
    addTearDown(screenshots.close);

    await tester.pumpWidget(_app(screenshotStream: screenshots.stream));
    await _revealSecret(tester);

    expect(find.text('abandon'), findsOneWidget);

    screenshots.add(null);
    await tester.pumpAndSettle();

    expect(find.textContaining('Don’t take screenshots'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_seed_screenshot_ack')),
      findsOneWidget,
    );
    final sheetFinder = find.byKey(
      const ValueKey('mobile_seed_screenshot_sheet'),
    );
    final buttonFinder = find.byKey(
      const ValueKey('mobile_seed_screenshot_ack'),
    );
    expect(tester.widget(sheetFinder), isA<MobileModalScaffold>());
    final eye = tester.widget<AppIcon>(
      find.byKey(const ValueKey('mobile_seed_screenshot_icon')),
    );
    final title = tester.widget<Text>(
      find.byKey(const ValueKey('mobile_seed_screenshot_title')),
    );
    final titleSize = tester.getSize(
      find.byKey(const ValueKey('mobile_seed_screenshot_title')),
    );
    final body = tester.widget<Text>(
      find.byKey(const ValueKey('mobile_seed_screenshot_body')),
    );
    final buttonLabel = tester.widget<Text>(find.text('I understand'));

    expect(eye.size, 30);
    expect(title.data, 'Don’t take screenshots of your Secret Passphrase');
    expect(title.maxLines, isNull);
    expect(title.overflow, isNull);
    expect(title.style?.fontFamily, 'Young Serif');
    expect(title.style?.fontSize, 24);
    expect(title.style?.height, 28 / 24);
    expect(title.style?.fontWeight, FontWeight.w500);
    expect(title.style?.letterSpacing, -0.4);
    expect(titleSize.width, 253);
    expect(body.textAlign, TextAlign.center);
    expect(body.maxLines, isNull);
    expect(body.overflow, isNull);
    final bodySpan = body.textSpan! as TextSpan;
    expect(
      bodySpan.toPlainText(),
      'Screenshots are not reliable. Anyone who has access to your phone '
      'or your photo library will be able to see your Secret Passphrase. '
      'Write down your Phrase on a piece of paper instead.',
    );
    expect(
      bodySpan.style,
      AppTypography.bodyMedium.copyWith(
        color: AppThemeData.light.colors.text.accent,
      ),
    );
    expect(
      (bodySpan.children!.first as TextSpan).style,
      AppTypography.bodyMediumStrong,
    );
    expect(buttonLabel.style, AppTypography.labelLarge);
    expect(tester.getSize(buttonFinder).height, 50);
  });

  testWidgets('inline screenshot preview never pops its page on background', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    addTearDown(
      () => tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => AppTheme(
                  data: AppThemeData.light,
                  child: const Scaffold(
                    body: MobileSeedScreenshotWarningSheet(),
                  ),
                ),
              ),
            ),
            child: const Text('Open preview'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open preview'));
    await tester.pumpAndSettle();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pumpAndSettle();
    expect(find.byType(MobileSeedScreenshotWarningSheet), findsOneWidget);
    expect(find.text('Open preview'), findsNothing);
  });

  testWidgets('ignores immediate inactive then dismisses on a later inactive', (
    tester,
  ) async {
    final screenshots = StreamController<void>();
    addTearDown(screenshots.close);
    addTearDown(() {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });

    await tester.pumpWidget(_app(screenshotStream: screenshots.stream));
    await _revealSecret(tester);
    screenshots.add(null);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byType(MobileSeedScreenshotWarningSheet), findsOneWidget);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pumpAndSettle();

    expect(find.byType(MobileSeedScreenshotWarningSheet), findsOneWidget);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(seconds: 1));

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    expect(find.byType(MobileSeedScreenshotWarningSheet), findsNothing);
  });

  testWidgets(
    'dismisses when hidden during the screenshot inactive grace period',
    (tester) async {
      final screenshots = StreamController<void>();
      addTearDown(screenshots.close);
      addTearDown(() {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
      });

      await tester.pumpWidget(_app(screenshotStream: screenshots.stream));
      await _revealSecret(tester);
      screenshots.add(null);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byType(MobileSeedScreenshotWarningSheet), findsOneWidget);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(find.byType(MobileSeedScreenshotWarningSheet), findsNothing);
    },
  );

  testWidgets(
    'does not show screenshot warning when covered by another route',
    (tester) async {
      final screenshots = StreamController<void>();
      addTearDown(screenshots.close);
      final router = GoRouter(
        initialLocation: '/seed',
        routes: [
          GoRoute(
            path: '/seed',
            builder: (_, _) => MobileSeedPhraseScreen(
              screenshotStream: screenshots.stream,
              loadBirthday: false,
            ),
          ),
          GoRoute(path: '/other', builder: (_, _) => const Text('other route')),
        ],
      );

      await tester.pumpWidget(_routerApp(router));
      await _revealSecret(tester);
      unawaited(router.push('/other'));
      await tester.pumpAndSettle();

      expect(find.text('other route'), findsOneWidget);

      screenshots.add(null);
      await tester.pumpAndSettle();

      expect(find.textContaining('Don’t take screenshots'), findsNothing);
    },
  );

  testWidgets(
    'covers the revealed phrase when the privacy controller is unsafe',
    (tester) async {
      final privacyController = SensitivePrivacyOverlayController(
        initiallySafe: false,
      );
      addTearDown(privacyController.dispose);

      await tester.pumpWidget(
        _app(privacyOverlayController: privacyController),
      );
      await _revealSecret(tester);

      final shield = find.byKey(SensitivePrivacyOverlay.shieldKey);
      expect(shield, findsOneWidget);
      expect(
        tester.getTopLeft(shield).dy,
        lessThanOrEqualTo(tester.getTopLeft(find.byType(MobileTopNav)).dy),
      );

      privacyController.markSafe();
      await tester.pump();

      expect(find.byKey(SensitivePrivacyOverlay.shieldKey), findsNothing);
    },
  );
}

class _FakeIncomingUriService extends IncomingUriService {
  final _controller = StreamController<String>.broadcast();
  @override
  Stream<String> get uriStream => _controller.stream;
  @override
  Future<void> initialize() async {}
  void emit(String uri) => _controller.add(uri);
  @override
  Future<void> dispose() async {
    await _controller.close();
    await super.dispose();
  }
}
