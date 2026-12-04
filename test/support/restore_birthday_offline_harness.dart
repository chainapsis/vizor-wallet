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
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_onboarding_scaffold.dart';
import 'package:zcash_wallet/src/features/onboarding/import/import_birthday_estimator.dart';
import 'package:zcash_wallet/src/features/onboarding/import/import_birthday_calendar_overlay.dart';
import 'package:zcash_wallet/src/features/onboarding/import/import_wallet_birthday_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/import/restore_discovery_attempt.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_import_birthday_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_onboarding_progress_scope.dart';
import 'package:zcash_wallet/src/features/onboarding/shared/onboarding_flow_args.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/rust/api/restore.dart';
import 'package:zcash_wallet/src/rust/api/wallet.dart' hide AccountInfo;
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

  for (final mode in ['height', 'date', 'unknown']) {
    testWidgets(
      '$mode: a long check offers Skip, which imports only the first account',
      (tester) async {
        await tester.binding.setSurfaceSize(
          mobile ? const Size(393, 852) : const Size(1512, 982),
        );
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final account = OfflineAccounts(
          pending: Completer<SoftwareWalletImportDiscoveryResult>(),
        );
        final results = <CustomiseAccountArgs>[];
        var releases = 0;
        await tester.pumpWidget(
          _harness(mobile, account, results.add, onRelease: () => releases++),
        );
        await tester.pumpAndSettle();
        await _enter(tester, mobile, mode, settle: false);
        final waitingSkip = find.byKey(
          const ValueKey('restore_discovery_skip_waiting'),
        );
        const hint =
            'This is taking a while. If you skip, only the first account will be imported.';
        // The connection budget has not passed: this may still be a dead link.
        await tester.pump(const Duration(seconds: 29));
        expect(waitingSkip, findsNothing);
        expect(find.text(hint), findsNothing);
        await tester.pump(const Duration(seconds: 2));
        expect(waitingSkip, findsOneWidget);
        expect(find.text(hint), findsOneWidget);
        expect(
          find.byKey(const ValueKey('restore_discovery_retry')),
          findsNothing,
        );

        await tester.tap(waitingSkip);
        await tester.pumpAndSettle();
        expect(find.text('customise route'), findsOneWidget);
        expect(releases, 1);
        final height = mode == 'height'
            ? 2500000
            : mode == 'date'
            ? 1000000
            : 419200;
        expect(account.heights, [height]);
        expect(results.single.setupArgs.importBirthdayHeight, height);
        expect(
          results.single.setupArgs.selectedAdditionalAccountIndices,
          isEmpty,
        );
        // The abandoned check answers late and changes nothing.
        account.pending!.complete(
          const SoftwareWalletImportDiscoveryResult(
            primaryAccountAlreadyExists: false,
            accounts: [
              SoftwareWalletDiscoveredAccount(
                zip32AccountIndex: 1,
                firstTransparentAddress: 't1late',
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();
        expect(results, hasLength(1));
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final primary in [null, true, false]) {
    testWidgets(
      'a long check in a wallet with accounts offers Skip only when the first account is known to be missing ($primary)',
      (tester) async {
        await tester.binding.setSurfaceSize(
          mobile ? const Size(393, 852) : const Size(1512, 982),
        );
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final account = ExistingAccounts(
          pending: Completer<SoftwareWalletImportDiscoveryResult>(),
        );
        await tester.pumpWidget(
          _harness(
            mobile,
            account,
            (_) {},
            status: (_) => RestoreDiscoveryStatus(
              remainingMs: BigInt.from(300000),
              primaryAccountAlreadyExists: primary,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await _enter(tester, mobile, 'height', settle: false);
        await tester.pump(const Duration(seconds: 31));
        expect(
          find.byKey(const ValueKey('restore_discovery_skip_waiting')),
          primary == false ? findsOneWidget : findsNothing,
        );
        account.pending!.complete(
          const SoftwareWalletImportDiscoveryResult(
            primaryAccountAlreadyExists: false,
            accounts: [],
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  }

  if (mobile) {
    for (final waiting in [false, true]) {
      testWidgets(
        'coming back after Skip ${waiting ? "during a long check" : "after a failure"} leaves the screen usable',
        (tester) async {
          await tester.binding.setSurfaceSize(const Size(393, 852));
          addTearDown(() => tester.binding.setSurfaceSize(null));
          final account = OfflineAccounts(
            pending: waiting
                ? Completer<SoftwareWalletImportDiscoveryResult>()
                : null,
          );
          await tester.pumpWidget(_harness(mobile, account, (_) {}));
          await tester.pumpAndSettle();
          await _enter(tester, mobile, 'height', settle: !waiting);
          if (waiting) await tester.pump(const Duration(seconds: 31));
          await tester.tap(
            find.byKey(
              ValueKey(
                waiting
                    ? 'restore_discovery_skip_waiting'
                    : 'restore_discovery_skip',
              ),
            ),
          );
          await tester.pumpAndSettle();
          GoRouter.of(tester.element(find.text('customise route'))).pop();
          await tester.pumpAndSettle();
          expect(find.text('Importing...'), findsNothing);
          expect(
            tester
                .widget<AppButton>(
                  find.byKey(const ValueKey('mobile_import_birthday_continue')),
                )
                .onPressed,
            isNotNull,
          );
          expect(
            tester
                .widget<MobileOnboardingStepScaffold>(
                  find.byType(MobileOnboardingStepScaffold),
                )
                .onBack,
            isNotNull,
          );
          expect(tester.takeException(), isNull);
        },
      );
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

  for (final failure in [
    RestoreDiscoveryFailure.privateFailed,
    RestoreDiscoveryFailure.privateUnavailable,
    RestoreDiscoveryFailure.local,
    RestoreDiscoveryFailure.panic,
    RestoreDiscoveryFailure.birthdayAfterTip,
  ]) {
    testWidgets(
      '$failure gets its own screen treatment without a VPN diagnosis',
      (tester) async {
        await tester.binding.setSurfaceSize(
          mobile ? const Size(393, 852) : const Size(1512, 982),
        );
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          _harness(mobile, ReviewAccounts(failure: failure), (_) {}),
        );
        await tester.pumpAndSettle();
        await _enter(tester, mobile, 'height');
        expect(find.textContaining('VPN'), findsNothing);
        if (failure == RestoreDiscoveryFailure.birthdayAfterTip) {
          expect(
            find.text(
              'This height is later than the current chain. Check the number.',
            ),
            findsWidgets,
          );
          expect(
            find.byKey(const ValueKey('restore_discovery_skip')),
            findsNothing,
          );
          expect(
            tester
                .widget<AppButton>(
                  find.byKey(
                    ValueKey(
                      mobile
                          ? 'mobile_import_birthday_continue'
                          : 'import_birthday_submit_button',
                    ),
                  ),
                )
                .onPressed,
            isNull,
          );
        } else {
          expect(
            find.text(
              "Couldn't check for other accounts. Try again or skip this check.",
            ),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('restore_discovery_retry')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('restore_discovery_skip')),
            findsOneWidget,
          );
        }
      },
    );
  }
  for (final emptySuccess in [false, true]) {
    testWidgets(
      'account zero exists: ${emptySuccess ? "no new accounts" : "check failed"} offers Retry and Back without Skip',
      (tester) async {
        await tester.binding.setSurfaceSize(
          mobile ? const Size(393, 852) : const Size(1512, 982),
        );
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          _harness(
            mobile,
            ReviewAccounts(
              primaryExists: true,
              emptySuccess: emptySuccess,
              failure: RestoreDiscoveryFailure.privateFailed,
            ),
            (_) {},
          ),
        );
        await tester.pumpAndSettle();
        await _enter(tester, mobile, 'height');
        expect(
          find.byKey(const ValueKey('restore_discovery_skip')),
          findsNothing,
        );
        expect(
          find.text('If you skip, only the first account will be imported.'),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('restore_discovery_retry')),
          findsOneWidget,
        );
        expect(
          find.text(
            emptySuccess
                ? 'No other accounts were found. Try again or go back.'
                : "Couldn't check for other accounts. Try again or go back.",
          ),
          findsOneWidget,
        );
      },
    );
  }
  for (final skip in [false, true]) {
    testWidgets(
      'editing a failed height clears actions and even a queued ${skip ? "Skip" : "Retry"} validates the current input',
      (tester) async {
        await tester.binding.setSurfaceSize(
          mobile ? const Size(393, 852) : const Size(1512, 982),
        );
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final account = OfflineAccounts();
        CustomiseAccountArgs? result;
        await tester.pumpWidget(
          _harness(mobile, account, (args) => result = args),
        );
        await tester.pumpAndSettle();
        await _enter(tester, mobile, 'height');
        final action = tester
            .widget<AppButton>(
              find.byKey(
                ValueKey(
                  skip ? 'restore_discovery_skip' : 'restore_discovery_retry',
                ),
              ),
            )
            .onPressed!;
        await tester.enterText(find.byType(TextField), '1');
        await tester.pump();
        expect(
          find.byKey(const ValueKey('restore_discovery_retry')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('restore_discovery_skip')),
          findsNothing,
        );
        action();
        await tester.pumpAndSettle();
        expect(result, isNull);
        expect(account.heights, [2500000]);
        await tester.enterText(find.byType(TextField), '2600000');
        await tester.pump();
        action();
        await tester.pumpAndSettle();
        expect(result!.setupArgs.importBirthdayHeight, 2600000);
        expect(account.heights, skip ? [2500000] : [2500000, 2600000]);
      },
    );
  }
  testWidgets(
    'table-end notice appears on date selection and clears on mode or date change before Next',
    (tester) async {
      await tester.binding.setSurfaceSize(
        mobile ? const Size(393, 852) : const Size(1512, 982),
      );
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final account = OfflineAccounts();
      await tester.pumpWidget(_harness(mobile, account, (_) {}));
      await tester.pumpAndSettle();
      Future<void> pick(DateTime date) async {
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
            .onDateSelected(date);
        await tester.pumpAndSettle();
      }

      const notice =
          'Vizor will start from an earlier block included in this version. Syncing may take longer.';
      await pick(DateTime(2026, 12, 1));
      expect(find.text(notice), findsOneWidget);
      expect(account.heights, isEmpty);
      await tester.tap(
        mobile
            ? find.byKey(const ValueKey('mobile_import_birthday_mode_height'))
            : find.text('Enter the block height'),
      );
      await tester.pumpAndSettle();
      expect(find.text(notice), findsNothing);
      await tester.tap(
        mobile
            ? find.byKey(const ValueKey('mobile_import_birthday_mode_date'))
            : find.text('Enter the date'),
      );
      await tester.pumpAndSettle();
      expect(find.text(notice), findsNothing);
      // The field now contains the prior date; its tappable widget stays the same.
      if (mobile) {
        await tester.tap(
          find.byKey(const ValueKey('mobile_import_birthday_date')),
        );
      } else {
        await tester.tap(find.text('12/01/2026'));
      }
      await tester.pumpAndSettle();
      tester
          .widget<ImportBirthdayCalendarPanel>(
            find.byType(ImportBirthdayCalendarPanel),
          )
          .onDateSelected(DateTime(2026, 11, 1));
      await tester.pumpAndSettle();
      expect(find.text(notice), findsNothing);
    },
  );
  testWidgets(
    'a live screen ignores attempt one after attempt two has started',
    (tester) async {
      await tester.binding.setSurfaceSize(
        mobile ? const Size(393, 852) : const Size(1512, 982),
      );
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final first = Completer<SoftwareWalletImportDiscoveryResult>();
      final second = Completer<SoftwareWalletImportDiscoveryResult>();
      final account = ReviewAccounts(sequence: [first, second]);
      var blockExit = true;
      final router = GoRouter(
        initialLocation: '/import/birthday',
        routes: [
          GoRoute(path: '/import', builder: (_, _) => const Text('seed route')),
          GoRoute(
            path: '/import/birthday',
            onExit: (_, _) {
              if (blockExit) {
                blockExit = false;
                return false;
              }
              return true;
            },
            builder: (_, _) => _screen(mobile),
          ),
          for (final path in [
            '/import/customise-account',
            '/onboarding/customise-account',
          ])
            GoRoute(
              path: path,
              builder: (_, _) => const Text('new attempt completed'),
            ),
        ],
      );
      await tester.pumpWidget(_scope(mobile, account, router));
      await tester.pumpAndSettle();
      await _enter(tester, mobile, 'height', settle: false);
      final state = tester.state(
        find.byType(
          mobile ? MobileImportBirthdayScreen : ImportWalletBirthdayScreen,
        ),
      );
      await tester.tap(
        mobile
            ? find.bySemanticsLabel('Back').first
            : find.text('Secret Passphrase').first,
      );
      await tester.pumpAndSettle();
      expect(
        tester.state(
          find.byType(
            mobile ? MobileImportBirthdayScreen : ImportWalletBirthdayScreen,
          ),
        ),
        same(state),
      );
      await tester.tap(
        find.byKey(
          ValueKey(
            mobile
                ? 'mobile_import_birthday_continue'
                : 'import_birthday_submit_button',
          ),
        ),
      );
      await tester.pump();
      expect(account.heights, hasLength(2));
      first.complete(
        const SoftwareWalletImportDiscoveryResult(
          primaryAccountAlreadyExists: false,
          accounts: [],
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('new attempt completed'), findsNothing);
      expect(
        find.byKey(const ValueKey('restore_discovery_skip')),
        findsNothing,
      );
      second.complete(
        const SoftwareWalletImportDiscoveryResult(
          primaryAccountAlreadyExists: false,
          accounts: [],
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('new attempt completed'), findsOneWidget);
    },
  );
  if (mobile) {
    testWidgets('importing keeps Back disabled while discovery permits it', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(393, 852));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final pending = Completer<void>();
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => MobileImportBirthdayScreen(
              args: const ImportBirthdayArgs(mnemonic: 'fixture'),
              loadChainMetadata: false,
              onHeightConfirmed: (_) => pending.future,
            ),
          ),
        ],
      );
      await tester.pumpWidget(_scope(mobile, OfflineAccounts(), router));
      await tester.pumpAndSettle();
      await _enter(tester, mobile, 'height', settle: false);
      expect(
        tester
            .widget<MobileOnboardingStepScaffold>(
              find.byType(MobileOnboardingStepScaffold),
            )
            .onBack,
        isNull,
      );
      pending.complete();
      await tester.pumpAndSettle();
    });
  }
  for (final scenario in [
    'connection',
    'private-failed',
    'no-additional',
    'table-limit',
  ]) {
    for (final locale in ['en', 'ko', 'zh']) {
      testWidgets('captures $scenario with shipped fonts ($locale)', (
        tester,
      ) async {
        await tester.runAsync(loadAppTestFonts);
        await tester.binding.setSurfaceSize(
          mobile ? const Size(393, 852) : const Size(1512, 982),
        );
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          _harness(
            mobile,
            scenario == 'private-failed'
                ? ReviewAccounts(failure: RestoreDiscoveryFailure.privateFailed)
                : scenario == 'no-additional'
                ? ReviewAccounts(primaryExists: true, emptySuccess: true)
                : OfflineAccounts(),
            (_) {},
            locale: locale,
          ),
        );
        await tester.pumpAndSettle();
        if (scenario == 'table-limit') {
          await tester.tap(
            mobile
                ? find.byKey(const ValueKey('mobile_import_birthday_date'))
                : find.text(
                    lookupAppLocalizations(
                      Locale(locale),
                    ).onboardingBirthdayDateHint,
                  ),
          );
          await tester.pumpAndSettle();
          tester
              .widget<ImportBirthdayCalendarPanel>(
                find.byType(ImportBirthdayCalendarPanel),
              )
              .onDateSelected(DateTime(2026, 12, 1));
          await tester.pumpAndSettle();
        } else {
          await _enter(tester, mobile, 'height', locale: locale);
        }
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
              '$captureDirectory/${mobile ? "mobile" : "desktop"}-${scenario == "connection" ? "discovery-failed" : scenario}${locale == "en" ? "" : "-$locale"}.png',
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
  VoidCallback? onRelease,
  RestoreDiscoveryStatus? Function(BigInt)? status,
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
  return _scope(
    mobile,
    account,
    router,
    locale: locale,
    onRelease: onRelease,
    status: status,
  );
}

Widget _scope(
  bool mobile,
  OfflineAccounts account,
  GoRouter router, {
  VoidCallback? onRelease,
  String locale = 'en',
  RestoreDiscoveryStatus? Function(BigInt)? status,
}) => ProviderScope(
  overrides: [
    appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
    accountProvider.overrideWith(() => account),
    restoreBirthdayBoundsProvider.overrideWithValue(restoreBirthdayTestBounds),
    restoreBirthdayDateEstimatorProvider.overrideWithValue(
      (endpoint, date) async =>
          RestoreBirthday(height: 1000000, tableLimited: date.month == 12),
    ),
    restoreDiscoveryAttemptFactoryProvider.overrideWithValue(
      (tor) => RestoreDiscoveryAttempt.withToken(
        BigInt.one,
        const Duration(seconds: 30),
        (_) => onRelease?.call(),
        status: status,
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

class ExistingAccounts extends OfflineAccounts {
  ExistingAccounts({super.pending});
  @override
  FutureOr<AccountState> build() => const AccountState(
    accounts: [AccountInfo(uuid: 'account-1', name: 'Account 1', order: 0)],
    activeAccountUuid: 'account-1',
  );
}

class ReviewAccounts extends OfflineAccounts {
  ReviewAccounts({
    this.failure = RestoreDiscoveryFailure.connection,
    this.primaryExists = false,
    this.emptySuccess = false,
    this.sequence,
  });
  final RestoreDiscoveryFailure failure;
  final bool primaryExists;
  final bool emptySuccess;
  final List<Completer<SoftwareWalletImportDiscoveryResult>>? sequence;
  @override
  Future<SoftwareWalletImportDiscoveryResult>
  discoverAdditionalSoftwareAccountsForRestore({
    required RestoreDiscoveryAttempt attempt,
    required String mnemonic,
    String bip39Passphrase = '',
    int? birthdayHeight,
  }) async {
    heights.add(birthdayHeight);
    if (sequence != null) return sequence![heights.length - 1].future;
    if (emptySuccess) {
      return SoftwareWalletImportDiscoveryResult(
        primaryAccountAlreadyExists: primaryExists,
        accounts: const [],
      );
    }
    throw RestoreDiscoveryException(
      failure,
      primaryAccountAlreadyExists: primaryExists,
    );
  }
}
