import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/l10n/app_localizations.dart';
import 'package:zcash_wallet/src/core/l10n/locale_typography.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/onboarding/import/import_birthday_estimator.dart';
import 'package:zcash_wallet/src/features/onboarding/import/import_birthday_calendar_overlay.dart';
import 'package:zcash_wallet/src/features/onboarding/import/import_wallet_birthday_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/import/restore_discovery_attempt.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_import_birthday_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_onboarding_progress_scope.dart';
import 'package:zcash_wallet/src/features/onboarding/shared/onboarding_flow_args.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/rust/api/restore.dart';
import 'package:zcash_wallet/src/rust/api/wallet.dart';
import 'restore_birthday_fixture.dart';
import 'app_test_fonts.dart';

void restoreBirthdayOfflineTests({required bool mobile}) {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadAppTestFonts);
  for (final mode in ['height', 'date', 'unknown']) {
    for (final retry in [false, true]) {
      for (final timeout in [false, true]) {
        testWidgets(
          '$mode ${timeout ? "timeout" : "connection failure"} preserves input then ${retry ? "retries" : "skips"}',
          (tester) async {
            await tester.binding.setSurfaceSize(
              mobile ? const Size(393, 852) : const Size(1512, 982),
            );
            addTearDown(() => tester.binding.setSurfaceSize(null));
            final account = OfflineAccounts(timeout: timeout);
            CustomiseAccountArgs? result;
            await tester.pumpWidget(
              _harness(mobile, account, (args) => result = args),
            );
            await tester.pumpAndSettle();
            await _enter(tester, mobile, mode);
            expect(
              find.byKey(const ValueKey('restore_discovery_retry')),
              findsOneWidget,
            );
            expect(
              find.byKey(const ValueKey('restore_discovery_skip')),
              findsOneWidget,
            );
            expect(
              find.text(
                'If you skip, only the first account will be imported.',
              ),
              findsOneWidget,
            );
            expect(
              find.text(
                timeout
                    ? 'Checking for other accounts timed out. Try again or skip this check.'
                    : "Couldn't check for other accounts. Check your internet or VPN connection. Try again or skip this check.",
              ),
              findsOneWidget,
            );
            final height = mode == 'height'
                ? 2500000
                : mode == 'date'
                ? 1000000
                : 419200;
            expect(account.heights, [height]);
            if (mode == 'height') {
              expect(
                tester
                    .widget<TextField>(find.byType(TextField))
                    .controller!
                    .text,
                '2500000',
              );
            }
            if (mode == 'date') {
              expect(
                find.text(
                  'Vizor will start from an earlier block included in this version. Syncing may take longer.',
                ),
                findsOneWidget,
              );
            }
            await tester.tap(
              find.byKey(
                ValueKey(
                  retry ? 'restore_discovery_retry' : 'restore_discovery_skip',
                ),
              ),
            );
            await tester.pumpAndSettle();
            expect(find.text('customise route'), findsOneWidget);
            expect(account.heights, retry ? [height, height] : [height]);
            expect(result!.setupArgs.importBirthdayHeight, height);
            expect(result!.setupArgs.selectedAdditionalAccountIndices, isEmpty);
            expect(result!.setupArgs.bip39Passphrase, 'test passphrase');
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  }

  testWidgets('back cancels native attempt and ignores its late response', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(
      mobile ? const Size(393, 852) : const Size(1512, 982),
    );
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final account = OfflineAccounts(
      pending: Completer<SoftwareWalletImportDiscoveryResult>(),
    );
    var releases = 0;
    final router = GoRouter(
      initialLocation: '/import',
      routes: [
        GoRoute(path: '/import', builder: (_, _) => const Text('seed route')),
        GoRoute(path: '/import/birthday', builder: (_, _) => _screen(mobile)),
        GoRoute(
          path: '/import/customise-account',
          builder: (_, _) => const Text('unexpected customise'),
        ),
        GoRoute(
          path: '/onboarding/customise-account',
          builder: (_, _) => const Text('unexpected customise'),
        ),
      ],
    );
    await tester.pumpWidget(
      _scope(mobile, account, router, onRelease: () => releases++),
    );
    router.push('/import/birthday');
    await tester.pumpAndSettle();
    await _enter(tester, mobile, 'height', settle: false);
    expect(find.byKey(const ValueKey('restore_discovery_skip')), findsNothing);
    if (mobile) {
      final screen = tester.widget<MobileImportBirthdayScreen>(
        find.byType(MobileImportBirthdayScreen),
      );
      expect(screen, isNotNull);
      await tester.tap(find.bySemanticsLabel('Back').first);
    } else {
      await tester.tap(find.text('Secret Passphrase').first);
    }
    await tester.pumpAndSettle();
    expect(find.text('seed route'), findsOneWidget);
    expect(releases, 1);
    account.pending!.complete(
      const SoftwareWalletImportDiscoveryResult(
        primaryAccountAlreadyExists: false,
        accounts: [],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('unexpected customise'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final locale in ['en', 'ko', 'zh']) {
    testWidgets('captures failed discovery with shipped fonts ($locale)', (
      tester,
    ) async {
      await tester.runAsync(loadAppTestFonts);
      await tester.binding.setSurfaceSize(
        mobile ? const Size(393, 852) : const Size(1512, 982),
      );
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        _harness(mobile, OfflineAccounts(), (_) {}, locale: locale),
      );
      await tester.pumpAndSettle();
      await _enter(tester, mobile, 'height', locale: locale);
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('restore_capture')),
      );
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 1);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        expect(data, isNotNull);
        final captureDirectory =
            Platform.environment['VIZOR_RESTORE_CAPTURE_DIR'];
        if (captureDirectory != null) {
          final file = File(
            '$captureDirectory/${mobile ? "mobile" : "desktop"}-discovery-failed${locale == "en" ? "" : "-$locale"}.png',
          );
          await file.parent.create(recursive: true);
          await file.writeAsBytes(data!.buffer.asUint8List());
        }
        image.dispose();
      });
      expect(tester.takeException(), isNull);
    });
  }
}

Widget _screen(bool mobile) => mobile
    ? const MobileImportBirthdayScreen(
        args: ImportBirthdayArgs(
          mnemonic: 'test mnemonic',
          bip39Passphrase: 'test passphrase',
        ),
        loadChainMetadata: false,
      )
    : const ImportWalletBirthdayScreen(
        args: ImportBirthdayArgs(
          mnemonic: 'test mnemonic',
          bip39Passphrase: 'test passphrase',
        ),
      );

Widget _harness(
  bool mobile,
  OfflineAccounts account,
  ValueChanged<CustomiseAccountArgs> onResult, {
  String locale = 'en',
}) {
  final router = GoRouter(
    initialLocation: '/import/birthday',
    routes: [
      GoRoute(path: '/import', builder: (_, _) => const Text('seed route')),
      GoRoute(path: '/import/birthday', builder: (_, _) => _screen(mobile)),
      for (final path in [
        '/import/customise-account',
        '/onboarding/customise-account',
      ])
        GoRoute(
          path: path,
          builder: (_, state) {
            onResult(
              mobile
                  ? mobileOnboardingPayload(state.extra) as CustomiseAccountArgs
                  : state.extra as CustomiseAccountArgs,
            );
            return const Text('customise route');
          },
        ),
    ],
  );
  return _scope(mobile, account, router, locale: locale);
}

Widget _scope(
  bool mobile,
  OfflineAccounts account,
  GoRouter router, {
  VoidCallback? onRelease,
  String locale = 'en',
}) => ProviderScope(
  overrides: [
    appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
    accountProvider.overrideWith(() => account),
    restoreBirthdayBoundsProvider.overrideWithValue(restoreBirthdayTestBounds),
    restoreBirthdayDateEstimatorProvider.overrideWithValue(
      (endpoint, date) async =>
          const RestoreBirthday(height: 1000000, tableLimited: true),
    ),
    restoreDiscoveryAttemptFactoryProvider.overrideWithValue(
      (tor) => RestoreDiscoveryAttempt.withToken(
        BigInt.one,
        const Duration(seconds: 30),
        (_) => onRelease?.call(),
      ),
    ),
  ],
  child: MaterialApp.router(
    localizationsDelegates: appLocalizationsDelegates,
    supportedLocales: appSupportedLocales(),
    locale: Locale(locale),
    routerConfig: router,
    builder: (_, child) => LocaleTypography(
      child: AppTheme(
        data: AppThemeData.light,
        child: RepaintBoundary(
          key: const ValueKey('restore_capture'),
          child: mobile
              ? MobileOnboardingProgressFrame(child: child!)
              : Material(child: child!),
        ),
      ),
    ),
  ),
);

Future<void> _enter(
  WidgetTester tester,
  bool mobile,
  String mode, {
  bool settle = true,
  String locale = 'en',
}) async {
  if (mode == 'height') {
    await tester.tap(
      mobile
          ? find.byKey(const ValueKey('mobile_import_birthday_mode_height'))
          : find.text(
              lookupAppLocalizations(
                Locale(locale),
              ).onboardingBirthdayEnterBlockHeight,
            ),
    );
    await tester.pump();
    await tester.enterText(find.byType(TextField), '2500000');
    await tester.pump();
  } else if (mode == 'date') {
    await tester.tap(
      mobile
          ? find.byKey(const ValueKey('mobile_import_birthday_date'))
          : find.text('mm/dd/yyyy'),
    );
    await tester.pumpAndSettle();
    tester
        .widget<ImportBirthdayCalendarPanel>(
          find.byType(ImportBirthdayCalendarPanel),
        )
        .onDateSelected(DateTime(2026, 12, 1));
    await tester.pumpAndSettle();
  } else {
    await tester.tap(
      find.byKey(
        ValueKey(
          mobile
              ? 'mobile_import_birthday_skip'
              : 'import_birthday_skip_button',
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(
        ValueKey(
          mobile
              ? 'mobile_import_birthday_unknown_height_confirm'
              : 'unknown_birthday_confirm_button',
        ),
      ),
    );
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
    }
    return;
  }
  await tester.tap(
    find.byKey(
      ValueKey(
        mobile
            ? 'mobile_import_birthday_continue'
            : 'import_birthday_submit_button',
      ),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
}

class OfflineAccounts extends AccountNotifier {
  OfflineAccounts({this.timeout = false, this.pending});
  final bool timeout;
  final Completer<SoftwareWalletImportDiscoveryResult>? pending;
  final heights = <int?>[];
  @override
  FutureOr<AccountState> build() => const AccountState();
  @override
  Future<SoftwareWalletImportDiscoveryResult>
  discoverAdditionalSoftwareAccountsForRestore({
    required RestoreDiscoveryAttempt attempt,
    required String mnemonic,
    String bip39Passphrase = '',
    int? birthdayHeight,
  }) async {
    heights.add(birthdayHeight);
    if (pending != null) return pending!.future;
    if (heights.length == 1) {
      throw RestoreDiscoveryException(
        timeout
            ? RestoreDiscoveryFailure.timedOut
            : RestoreDiscoveryFailure.connection,
      );
    }
    return const SoftwareWalletImportDiscoveryResult(
      primaryAccountAlreadyExists: false,
      accounts: [],
    );
  }
}
