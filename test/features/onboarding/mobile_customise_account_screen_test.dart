@Tags(['mobile'])
library;

import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/cupertino.dart' show CupertinoPage;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_onboarding_progress_scope.dart';

import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/navigation/mobile_onboarding_routes.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_account_service.dart';
import 'package:zcash_wallet/src/features/onboarding/ledger/ledger_setup_args.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_customise_account_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_onboarding_progress.dart';
import 'package:zcash_wallet/src/features/onboarding/shared/onboarding_flow_args.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/app_security_provider.dart';
import 'package:zcash_wallet/src/providers/router_refresh_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import '../../support/test_l10n.dart';

const _mnemonic = 'stub mnemonic words';

const _setupArgsByFlow = <SetPasswordScreenArgs>[
  SetPasswordScreenArgs.importLedger(
    account: LedgerDeviceAccount(
      ufvk: 'ledger-test',
      seedFingerprint: [1],
      accountIndex: 0,
      appVersion: '1',
    ),
    birthdayHeight: 2500000,
  ),
  SetPasswordScreenArgs.importWallet(
    mnemonic: _mnemonic,
    birthdayHeight: 2500000,
  ),
  SetPasswordScreenArgs.importKeystone(
    name: 'Keystone account',
    ufvk: 'uview-test',
    seedFingerprint: [1, 2, 3, 4],
    zip32Index: 0,
    birthdayHeight: 2500000,
  ),
];

void main() {
  testWidgets('Ledger duplicate error preserves branding and permits retry', (
    tester,
  ) async {
    var attempts = 0;
    Future<void> failImport(String name, String profilePictureId) async {
      attempts++;
      throw Exception('This Ledger account is already in your wallet.');
    }

    await tester.pumpWidget(
      _harness(
        MobileCustomiseAccountScreen(
          position: OnboardingProgressPlan.forFlow(
            OnboardingFlow.ledger,
            setupMode: OnboardingSetupMode.createPasscode,
          ).at(OnboardingStage.customiseAccount),
          onFinish: failImport,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final submit = find.byKey(
      const ValueKey('mobile_customise_account_continue'),
    );
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(
      find.text('This Ledger account is already in your wallet.'),
      findsOneWidget,
    );
    expect(
      find.text('This Keystone account is already in your wallet.'),
      findsNothing,
    );
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(attempts, 2);
  });

  setUp(() {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    binding.platformDispatcher.views.first
      ..physicalSize = const Size(393, 852)
      ..devicePixelRatio = 1.0;
  });

  for (final (width, height, textScale) in [
    (320.0, 640.0, 1.0),
    (393.0, 640.0, 1.0),
    (320.0, 568.0, 1.5),
  ]) {
    testWidgets('shows the full block-height error and permits retry on a '
        '${width}x$height Android screen at ${textScale}x text', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, height);
      addTearDown(tester.view.resetPhysicalSize);
      tester.platformDispatcher.textScaleFactorTestValue = textScale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      var attempts = 0;

      await tester.pumpWidget(
        _harness(
          MobileCustomiseAccountScreen(
            args: const CustomiseAccountArgs(
              setupArgs: SetPasswordScreenArgs.importWallet(
                mnemonic: _mnemonic,
                birthdayHeight: 2500000,
              ),
            ),
            onFinish: (_, _) async {
              attempts++;
              if (attempts == 1) {
                throw const WalletCreationCurrentBlockHeightException(
                  'Network unavailable',
                );
              }
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      final submit = find.byKey(
        const ValueKey('mobile_customise_account_continue'),
      );

      await tester.tap(submit);
      await tester.pumpAndSettle();

      final error = find.text(testL10n.onboardingBlockHeightRequired);
      expect(error, findsOneWidget);
      await tester.ensureVisible(error);
      await tester.pumpAndSettle();
      final paragraph = tester.renderObject<RenderParagraph>(error);
      expect(paragraph.didExceedMaxLines, isFalse);
      final errorBounds = tester.getRect(error);
      final scrollBounds = tester.getRect(find.byType(Scrollable).first);
      expect(errorBounds.top, greaterThanOrEqualTo(scrollBounds.top));
      expect(errorBounds.bottom, lessThanOrEqualTo(scrollBounds.bottom));
      expect(tester.takeException(), isNull);

      await tester.tap(submit);
      await tester.pumpAndSettle();

      expect(attempts, 2);
      expect(error, findsNothing);
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  }

  for (final setupArgs in _setupArgsByFlow) {
    testWidgets('autofocuses the account name and opens text input for '
        '${setupArgs.flow.name}', (tester) async {
      await tester.pumpWidget(
        _harness(
          MobileCustomiseAccountScreen(
            args: CustomiseAccountArgs(setupArgs: setupArgs),
            random: _SequenceRandom([0, 1, 2]),
            onFinish: (_, _) async {},
          ),
        ),
      );
      await tester.pump();

      final field = tester.widget<TextField>(
        find.byKey(const ValueKey('mobile_customise_account_name_field')),
      );

      expect(field.focusNode!.hasFocus, isTrue);
      expect(tester.testTextInput.isVisible, isTrue);
      expect(
        field.controller!.selection,
        TextSelection.collapsed(offset: field.controller!.text.length),
      );
    });
  }

  for (final setupArgs in _setupArgsByFlow) {
    testWidgets('callback preview hides and blocks back for '
        '${setupArgs.flow.name}', (tester) async {
      await tester.pumpWidget(
        _harness(
          MobileCustomiseAccountScreen(
            args: CustomiseAccountArgs(setupArgs: setupArgs),
            onFinish: (_, _) async {},
          ),
        ),
      );
      expect(find.bySemanticsLabel('Back'), findsNothing);
      expect(
        tester.widget<PopScope<void>>(find.byType(PopScope<void>)).canPop,
        isFalse,
      );
    });
  }

  testWidgets('keeps account name focused after the route transition', (
    tester,
  ) async {
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          pageBuilder: (_, state) => CupertinoPage<void>(
            key: state.pageKey,
            child: const SizedBox.shrink(),
          ),
        ),
        GoRoute(
          path: '/customise',
          pageBuilder: (_, state) => CupertinoPage<void>(
            key: state.pageKey,
            child: MobileCustomiseAccountScreen(
              args: const CustomiseAccountArgs(
                setupArgs: SetPasswordScreenArgs.importWallet(
                  mnemonic: _mnemonic,
                  birthdayHeight: 2500000,
                ),
              ),
              random: _SequenceRandom([0, 1, 2]),
              onFinish: (_, _) async {},
            ),
          ),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(_routerHarness(router));
    router.push('/customise');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    var field = tester.widget<TextField>(
      find.byKey(const ValueKey('mobile_customise_account_name_field')),
    );
    expect(field.focusNode!.hasFocus, isFalse);

    await tester.pumpAndSettle();

    field = tester.widget<TextField>(
      find.byKey(const ValueKey('mobile_customise_account_name_field')),
    );
    expect(field.focusNode!.hasFocus, isTrue);
    expect(tester.testTextInput.isVisible, isTrue);
  });

  testWidgets('keeps its random persona stable and uses the eighth progress', (
    tester,
  ) async {
    final random = _SequenceRandom([0, 1, 2, 3]);
    String? submittedName;
    String? submittedProfilePictureId;

    await tester.pumpWidget(
      _harness(
        MobileCustomiseAccountScreen(
          args: const CustomiseAccountArgs(
            setupArgs: SetPasswordScreenArgs.importWallet(
              mnemonic: _mnemonic,
              birthdayHeight: 2500000,
            ),
          ),
          random: random,
          onFinish: (name, profilePictureId) async {
            submittedName = name;
            submittedProfilePictureId = profilePictureId;
          },
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Customise Account'), findsOneWidget);
    expect(find.text('Windborne Wardbearer'), findsOneWidget);
    expect(_stepsProgress(tester), closeTo(0.76870748299, 0.0001));
    expect(random.nextIntCallCount, 3);
    expect(
      tester.getSize(
        find.byKey(const ValueKey('mobile_customise_account_card')),
      ),
      const Size(353, 123),
    );
    expect(
      tester.getSize(
        find.byKey(const ValueKey('mobile_customise_account_edit_badge')),
      ),
      const Size(28, 28),
    );
    expect(
      tester.getTopLeft(
            find.byKey(const ValueKey('mobile_customise_account_edit_badge')),
          ) -
          tester.getTopLeft(
            find.byKey(
              const ValueKey('mobile_customise_account_avatar_button'),
            ),
          ),
      const Offset(34, 34),
    );
    expect(
      tester.getSize(
        find.byKey(const ValueKey('mobile_customise_account_edit_glyph_frame')),
      ),
      const Size(20, 20),
    );
    final editGlyph = tester.widget<AppIcon>(
      find.byKey(const ValueKey('mobile_customise_account_edit_glyph')),
    );
    expect(editGlyph.size, 12);
    final randomise = find.byKey(
      const ValueKey('mobile_customise_account_randomise'),
    );
    final randomiseVisual = find.byKey(
      const ValueKey('mobile_customise_account_randomise_visual'),
    );
    expect(tester.getSize(randomise), const Size.square(44));
    expect(tester.getSize(randomiseVisual), const Size.square(28));
    expect(
      tester
          .widget<AppIcon>(
            find.descendant(
              of: randomiseVisual,
              matching: find.byType(AppIcon),
            ),
          )
          .size,
      16,
    );
    expect(
      tester.getTopLeft(randomiseVisual) -
          tester.getTopLeft(
            find.byKey(const ValueKey('mobile_customise_account_card')),
          ),
      const Offset(317, 8),
    );

    await tester.binding.setSurfaceSize(const Size(430, 932));
    await tester.pump();
    expect(find.text('Windborne Wardbearer'), findsOneWidget);
    expect(random.nextIntCallCount, 3);

    await tester.tap(
      find.byKey(const ValueKey('mobile_customise_account_continue')),
    );
    await tester.pump();
    expect(submittedName, 'Windborne Wardbearer');
    expect(submittedProfilePictureId, 'pfp-03');
  });

  testWidgets('repeatedly randomises the name and profile picture together', (
    tester,
  ) async {
    final random = _SequenceRandom([0, 1, 2, 3, 4, 5, 6, 7, 8]);
    String? submittedName;
    String? submittedProfilePictureId;

    await tester.pumpWidget(
      _harness(
        MobileCustomiseAccountScreen(
          args: const CustomiseAccountArgs(
            setupArgs: SetPasswordScreenArgs.importWallet(
              mnemonic: _mnemonic,
              birthdayHeight: 2500000,
            ),
          ),
          random: random,
          onFinish: (name, profilePictureId) async {
            submittedName = name;
            submittedProfilePictureId = profilePictureId;
          },
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Windborne Wardbearer'), findsOneWidget);
    expect(
      find.bySemanticsLabel('Randomise account name and profile picture'),
      findsOneWidget,
    );

    final randomise = find.byKey(
      const ValueKey('mobile_customise_account_randomise'),
    );
    // The padding around the 28px circle remains part of the 44px tap target.
    await tester.tapAt(tester.getTopLeft(randomise) + const Offset(2, 22));
    await tester.pump();

    expect(find.text('Valiant Wayfinder'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('mobile_customise_account_randomise')),
    );
    await tester.pump();

    expect(find.text('Resolute Herald'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('mobile_customise_account_continue')),
    );
    await tester.pump();
    expect(submittedName, 'Resolute Herald');
    expect(submittedProfilePictureId, 'pfp-09');
  });

  testWidgets('keeps the randomise action at the logical end in RTL', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(
        Directionality(
          textDirection: TextDirection.rtl,
          child: MobileCustomiseAccountScreen(
            args: const CustomiseAccountArgs(
              setupArgs: SetPasswordScreenArgs.importWallet(
                mnemonic: _mnemonic,
                birthdayHeight: 2500000,
              ),
            ),
            random: _SequenceRandom([0, 1, 2]),
            onFinish: (_, _) async {},
          ),
        ),
      ),
    );
    await tester.pump();

    expect(
      tester.getTopLeft(
            find.byKey(
              const ValueKey('mobile_customise_account_randomise_visual'),
            ),
          ) -
          tester.getTopLeft(
            find.byKey(const ValueKey('mobile_customise_account_card')),
          ),
      const Offset(8, 8),
    );
  });

  testWidgets('uses the shared account name validation', (tester) async {
    var submitCount = 0;
    await tester.pumpWidget(
      _harness(
        MobileCustomiseAccountScreen(
          args: const CustomiseAccountArgs(
            setupArgs: SetPasswordScreenArgs.importWallet(
              mnemonic: _mnemonic,
              birthdayHeight: 2500000,
            ),
          ),
          onFinish: (_, _) async => submitCount += 1,
        ),
      ),
    );

    final field = find.byKey(
      const ValueKey('mobile_customise_account_name_field'),
    );
    await tester.enterText(field, '   ');
    await tester.pump();
    expect(_continueButton(tester).onPressed, isNull);

    await tester.enterText(field, '123456789012345678901');
    await tester.pump();
    expect(find.text('Name can be up to 20 characters.'), findsOneWidget);
    expect(_continueButton(tester).onPressed, isNull);

    await tester.tap(
      find.byKey(const ValueKey('mobile_customise_account_continue')),
    );
    await tester.pump();
    expect(submitCount, 0);
  });

  testWidgets('uses the existing mobile profile picture picker', (
    tester,
  ) async {
    String? submittedProfilePictureId;
    await tester.pumpWidget(
      _harness(
        MobileCustomiseAccountScreen(
          args: const CustomiseAccountArgs(
            setupArgs: SetPasswordScreenArgs.importWallet(
              mnemonic: _mnemonic,
              birthdayHeight: 2500000,
            ),
          ),
          onFinish: (_, profilePictureId) async {
            submittedProfilePictureId = profilePictureId;
          },
        ),
      ),
    );

    await tester.tap(
      find.byKey(const ValueKey('mobile_customise_account_avatar_button')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Select profile picture'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('mobile_account_pfp_option_pfp-02')),
    );
    await tester.tap(find.byKey(const ValueKey('mobile_account_pfp_update')));
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('mobile_customise_account_continue')),
    );
    await tester.pump();
    expect(submittedProfilePictureId, 'pfp-02');
  });

  testWidgets('blocks route pops throughout account customisation', (
    tester,
  ) async {
    final finish = Completer<void>();
    await tester.pumpWidget(
      _harness(
        MobileCustomiseAccountScreen(
          args: const CustomiseAccountArgs(
            setupArgs: SetPasswordScreenArgs.importWallet(
              mnemonic: _mnemonic,
              birthdayHeight: 2500000,
            ),
          ),
          onFinish: (_, _) => finish.future,
        ),
      ),
    );

    await tester.tap(
      find.byKey(const ValueKey('mobile_customise_account_continue')),
    );
    await tester.pump();

    final popScope = find.byWidgetPredicate(
      (widget) => widget is PopScope<void>,
    );
    expect(tester.widget<PopScope<void>>(popScope).canPop, isFalse);
    expect(
      tester
          .widget<AppButton>(
            find.byKey(const ValueKey('mobile_customise_account_randomise')),
          )
          .onPressed,
      isNull,
    );

    finish.complete();
    await tester.pump();

    expect(tester.widget<PopScope<void>>(popScope).canPop, isFalse);
  });

  for (final systemBack in [false, true]) {
    testWidgets('unsaved persona allows ${systemBack ? 'system' : 'toolbar'} '
        'back to birthday', (tester) async {
      final router = GoRouter(
        routes: [
          GoRoute(path: '/', builder: (_, _) => const Text('birthday route')),
          GoRoute(
            path: '/customise',
            builder: (_, _) => const MobileCustomiseAccountScreen(
              args: CustomiseAccountArgs(
                setupArgs: SetPasswordScreenArgs.importWallet(
                  mnemonic: _mnemonic,
                  birthdayHeight: 2500000,
                ),
              ),
            ),
          ),
        ],
      );
      addTearDown(router.dispose);
      final accounts = _RecordingAccountNotifier();
      final security = _RecordingSecurityNotifier();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
            accountProvider.overrideWith(() => accounts),
            appSecurityProvider.overrideWith(() => security),
          ],
          child: MaterialApp.router(
            localizationsDelegates: appLocalizationsDelegates,
            routerConfig: router,
            builder: (_, c) => AppTheme(
              data: AppThemeData.dark,
              child: MobileOnboardingProgressFrame(child: c!),
            ),
          ),
        ),
      );
      router.push('/customise');
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Back'), findsOneWidget);
      if (systemBack) {
        await tester.binding.handlePopRoute();
      } else {
        await tester.tap(find.bySemanticsLabel('Back'));
      }
      await tester.pumpAndSettle();
      expect(find.text('birthday route'), findsOneWidget);
      expect(find.text('Customise Account'), findsNothing);
      expect(security.preparedPassword, isNull);
      expect(accounts.importedMnemonic, isNull);
    });
  }

  testWidgets('imports Ledger account with name, avatar, and birthday', (
    tester,
  ) async {
    String? importedName;
    String? importedProfilePictureId;
    LedgerDeviceAccount? importedAccount;
    int? importedBirthdayHeight;
    const account = LedgerDeviceAccount(
      ufvk: 'uview-ledger',
      seedFingerprint: [1, 2, 3],
      accountIndex: 7,
      appVersion: '3.9.3',
    );
    final router = GoRouter(
      initialLocation: '/customise',
      routes: [
        GoRoute(path: '/', builder: (_, _) => const Text('birthday route')),
        GoRoute(
          path: '/customise',
          builder: (_, _) => const MobileLedgerCustomiseAccountScreen(
            args: LedgerCustomiseAccountArgs(
              account: account,
              birthdayHeight: 2500000,
            ),
          ),
        ),
        GoRoute(path: '/home', builder: (_, _) => const Text('home route')),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
          appSecurityProvider.overrideWith(
            () => _RecordingSecurityNotifier(configured: true),
          ),
          accountProvider.overrideWith(_RecordingAccountNotifier.new),
          syncProvider.overrideWith(_NoopSyncNotifier.new),
          ledgerAccountImporterProvider.overrideWithValue(({
            required name,
            required account,
            required birthdayHeight,
            required profilePictureId,
          }) async {
            importedName = name;
            importedAccount = account;
            importedBirthdayHeight = birthdayHeight;
            importedProfilePictureId = profilePictureId;
          }),
        ],
        child: MaterialApp.router(
          localizationsDelegates: appLocalizationsDelegates,
          routerConfig: router,
          builder: (_, child) => AppTheme(
            data: AppThemeData.dark,
            child: MobileOnboardingProgressFrame(child: child!),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.bySemanticsLabel('Back'), findsOneWidget);
    expect(
      tester.widget<PopScope<void>>(find.byType(PopScope<void>)).canPop,
      isTrue,
    );

    await tester.enterText(
      find.byKey(const ValueKey('mobile_customise_account_name_field')),
      'Ledger savings',
    );
    await tester.tap(
      find.byKey(const ValueKey('mobile_customise_account_continue')),
    );
    await tester.pumpAndSettle();

    expect(importedName, 'Ledger savings');
    expect(importedAccount, same(account));
    expect(importedBirthdayHeight, 2500000);
    expect(importedProfilePictureId, isNotEmpty);
    expect(find.text('home route'), findsOneWidget);
  });

  testWidgets('imports the initial account with the selected persona', (
    tester,
  ) async {
    final accountNotifier = _RecordingAccountNotifier();
    final securityNotifier = _RecordingSecurityNotifier();
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => MobileCustomiseAccountScreen(
            args: const CustomiseAccountArgs(
              setupArgs: SetPasswordScreenArgs.importWallet(
                mnemonic: _mnemonic,
                birthdayHeight: 2500000,
              ),
            ),
            random: _SequenceRandom([0, 1, 2]),
          ),
        ),
        ...mobileOnboardingRoutes().whereType<GoRoute>().where(
          (route) => route.path == '/onboarding/set-passcode',
        ),
        GoRoute(
          path: '/onboarding/biometrics',
          builder: (_, _) => const Text('biometrics route'),
        ),
      ],
    );

    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
          accountProvider.overrideWith(() => accountNotifier),
          appSecurityProvider.overrideWith(() => securityNotifier),
          syncProvider.overrideWith(_NoopSyncNotifier.new),
        ],
        child: MaterialApp.router(
          localizationsDelegates: appLocalizationsDelegates,
          routerConfig: router,
          builder: (_, c) => AppTheme(
            data: AppThemeData.dark,
            child: MobileOnboardingProgressFrame(child: c!),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey('mobile_customise_account_name_field')),
      '  Gentle Warden  ',
    );
    await tester.tap(
      find.byKey(const ValueKey('mobile_customise_account_continue')),
    );
    await tester.pumpAndSettle();

    expect(find.text('Create Passcode'), findsOneWidget);
    expect(securityNotifier.preparedPassword, isNull);
    expect(accountNotifier.importedMnemonic, isNull);
    for (final digit in '123456'.split('')) {
      await tester.tap(find.bySemanticsLabel('Digit $digit'));
      await tester.pump();
    }
    expect(find.text('Confirm Passcode'), findsOneWidget);
    expect(securityNotifier.preparedPassword, isNull);
    expect(accountNotifier.importedMnemonic, isNull);
    for (final digit in '123456'.split('')) {
      await tester.tap(find.bySemanticsLabel('Digit $digit'));
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(securityNotifier.preparedPassword, '123456');
    expect(securityNotifier.committed, isTrue);
    expect(accountNotifier.importedMnemonic, _mnemonic);
    expect(accountNotifier.importedName, 'Gentle Warden');
    expect(accountNotifier.importedProfilePictureId, 'pfp-03');
    expect(find.text('biometrics route'), findsOneWidget);
  });

  testWidgets('imports an additional account without reconfiguring security', (
    tester,
  ) async {
    final accountNotifier = _RecordingAccountNotifier();
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => MobileCustomiseAccountScreen(
            args: const CustomiseAccountArgs(
              setupArgs: SetPasswordScreenArgs.importWallet(
                mnemonic: _mnemonic,
                birthdayHeight: 2500000,
              ),
            ),
            random: _SequenceRandom([0, 1, 2]),
          ),
        ),
        GoRoute(path: '/home', builder: (_, _) => const Text('home route')),
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
          appSecurityProvider.overrideWith(
            () => _RecordingSecurityNotifier(configured: true),
          ),
          accountProvider.overrideWith(() => accountNotifier),
          syncProvider.overrideWith(_NoopSyncNotifier.new),
        ],
        child: MaterialApp.router(
          localizationsDelegates: appLocalizationsDelegates,
          routerConfig: router,
          builder: (_, c) => AppTheme(
            data: AppThemeData.dark,
            child: MobileOnboardingProgressFrame(child: c!),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey('mobile_customise_account_continue')),
    );
    await tester.pumpAndSettle();

    expect(accountNotifier.importedMnemonic, _mnemonic);
    expect(accountNotifier.importedName, 'Windborne Wardbearer');
    expect(accountNotifier.importedProfilePictureId, 'pfp-03');
    expect(find.text('home route'), findsOneWidget);
  });

  testWidgets('finishes an additional account before the wallet change '
      'refreshes the router', (tester) async {
    final accountNotifier = _PublishingAccountNotifier();
    final container = ProviderContainer(
      overrides: [
        appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
        appSecurityProvider.overrideWith(
          () => _RecordingSecurityNotifier(configured: true),
        ),
        accountProvider.overrideWith(() => accountNotifier),
        syncProvider.overrideWith(_NoopSyncNotifier.new),
      ],
    );
    addTearDown(container.dispose);
    final refresh = container.read(routerRefreshProvider);
    // The application router refreshes whenever the wallet derived from the
    // account list changes.
    container.listen(accountProvider, (_, _) => refresh.requestRefresh());
    final router = GoRouter(
      refreshListenable: refresh,
      routes: [
        GoRoute(path: '/', builder: (_, _) => const Text('birthday route')),
        GoRoute(path: '/home', builder: (_, _) => const Text('home route')),
        mobileOnboardingRoutes().whereType<GoRoute>().singleWhere(
          (route) => route.path == '/onboarding/customise-account',
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(
          localizationsDelegates: appLocalizationsDelegates,
          routerConfig: router,
          builder: (_, c) => AppTheme(
            data: AppThemeData.dark,
            child: MobileOnboardingProgressFrame(child: c!),
          ),
        ),
      ),
    );
    router.push<void>(
      '/onboarding/customise-account',
      extra: const MobileOnboardingRouteArgs(
        setupMode: OnboardingSetupMode.reusePasscode,
        payload: CustomiseAccountArgs(
          setupArgs: SetPasswordScreenArgs.importWallet(
            mnemonic: _mnemonic,
            birthdayHeight: 2500000,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('mobile_customise_account_continue')),
    );
    // The new account is published while the mutation is still running.
    // Give the router every chance to act on that change before it returns.
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    accountNotifier.release.complete();
    await tester.pumpAndSettle();

    expect(accountNotifier.importedMnemonic, _mnemonic);
    // A refresh during setup rebuilds the route without its arguments, which
    // replaces the screen with an error view and never reaches Home.
    expect(find.byType(ErrorWidget), findsNothing);
    expect(find.text('home route'), findsOneWidget);
  });

  testWidgets('imports a software draft with the selected persona', (
    tester,
  ) async {
    final accountNotifier = _RecordingAccountNotifier();
    const setupArgs = SetPasswordScreenArgs.importWallet(
      mnemonic: _mnemonic,
      bip39Passphrase: 'extra words',
      birthdayHeight: 2500000,
      selectedAdditionalAccountIndices: [2],
    );
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => MobileCustomiseAccountScreen(
            args: const CustomiseAccountArgs(setupArgs: setupArgs),
            random: _SequenceRandom([0, 1, 2]),
          ),
        ),
        GoRoute(path: '/home', builder: (_, _) => const Text('home route')),
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
          appSecurityProvider.overrideWith(
            () => _RecordingSecurityNotifier(configured: true),
          ),
          accountProvider.overrideWith(() => accountNotifier),
          syncProvider.overrideWith(_NoopSyncNotifier.new),
        ],
        child: MaterialApp.router(
          localizationsDelegates: appLocalizationsDelegates,
          routerConfig: router,
          builder: (_, c) => AppTheme(
            data: AppThemeData.dark,
            child: MobileOnboardingProgressFrame(child: c!),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey('mobile_customise_account_continue')),
    );
    await tester.pumpAndSettle();

    expect(accountNotifier.importedMnemonic, _mnemonic);
    expect(accountNotifier.importedBip39Passphrase, 'extra words');
    expect(accountNotifier.importedBirthdayHeight, 2500000);
    expect(accountNotifier.importedAdditionalAccountIndices, [2]);
    expect(accountNotifier.importedName, 'Windborne Wardbearer');
    expect(accountNotifier.importedProfilePictureId, 'pfp-03');
    expect(find.text('home route'), findsOneWidget);
  });

  testWidgets('imports a Keystone draft with the selected persona', (
    tester,
  ) async {
    final accountNotifier = _RecordingAccountNotifier();
    final newKeys = Uint8List.fromList([5, 6]);
    final setupArgs = SetPasswordScreenArgs.importKeystone(
      name: 'Keystone account',
      ufvk: 'uview-test',
      seedFingerprint: [1, 2, 3, 4],
      zip32Index: 7,
      birthdayHeight: 2500000,
      newKeys: newKeys,
    );
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => MobileCustomiseAccountScreen(
            args: CustomiseAccountArgs(setupArgs: setupArgs),
            random: _SequenceRandom([0, 1, 2]),
          ),
        ),
        GoRoute(path: '/home', builder: (_, _) => const Text('home route')),
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
          appSecurityProvider.overrideWith(
            () => _RecordingSecurityNotifier(configured: true),
          ),
          accountProvider.overrideWith(() => accountNotifier),
          syncProvider.overrideWith(_NoopSyncNotifier.new),
        ],
        child: MaterialApp.router(
          localizationsDelegates: appLocalizationsDelegates,
          routerConfig: router,
          builder: (_, c) => AppTheme(
            data: AppThemeData.dark,
            child: MobileOnboardingProgressFrame(child: c!),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey('mobile_customise_account_continue')),
    );
    await tester.pumpAndSettle();

    expect(accountNotifier.keystoneName, 'Windborne Wardbearer');
    expect(accountNotifier.keystoneProfilePictureId, 'pfp-03');
    expect(accountNotifier.keystoneUfvk, 'uview-test');
    expect(accountNotifier.keystoneZip32Index, 7);
    expect(accountNotifier.keystoneNewKeys, newKeys);
    expect(find.text('home route'), findsOneWidget);
  });
}

double _stepsProgress(WidgetTester tester) {
  final fill = tester.widget<FractionallySizedBox>(
    find.byType(FractionallySizedBox).first,
  );
  return fill.widthFactor!;
}

AppButton _continueButton(WidgetTester tester) => tester.widget<AppButton>(
  find.byKey(const ValueKey('mobile_customise_account_continue')),
);

Widget _harness(Widget child) {
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
    ],
    child: MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      builder: (_, c) => AppTheme(
        data: AppThemeData.dark,
        child: MobileOnboardingProgressFrame(child: c!),
      ),
      home: child,
    ),
  );
}

Widget _routerHarness(GoRouter router) {
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
    ],
    child: MaterialApp.router(
      localizationsDelegates: appLocalizationsDelegates,
      routerConfig: router,
      builder: (_, child) => AppTheme(
        data: AppThemeData.dark,
        child: MobileOnboardingProgressFrame(child: child!),
      ),
    ),
  );
}

class _SequenceRandom implements Random {
  _SequenceRandom(this._values);

  final List<int> _values;
  var _index = 0;

  int get nextIntCallCount => _index;

  @override
  bool nextBool() => nextInt(2) == 0;

  @override
  double nextDouble() => nextInt(1 << 26) / (1 << 26);

  @override
  int nextInt(int max) {
    final value = _values[_index++ % _values.length];
    return value % max;
  }
}

class _RecordingAccountNotifier extends AccountNotifier {
  String? importedMnemonic;
  String? importedBip39Passphrase;
  int? importedBirthdayHeight;
  List<int>? importedAdditionalAccountIndices;
  String? importedName;
  String? importedProfilePictureId;
  String? keystoneName;
  String? keystoneProfilePictureId;
  String? keystoneUfvk;
  int? keystoneZip32Index;
  List<int>? keystoneNewKeys;

  @override
  FutureOr<AccountState> build() => const AccountState();

  @override
  Future<void> importAccount({
    required String mnemonic,
    String bip39Passphrase = '',
    int? birthdayHeight,
    String? name,
    String profilePictureId = 'pfp-01',
    List<int> additionalAccountIndices = const [],
  }) async {
    importedMnemonic = mnemonic;
    importedBip39Passphrase = bip39Passphrase;
    importedBirthdayHeight = birthdayHeight;
    importedAdditionalAccountIndices = additionalAccountIndices;
    importedName = name;
    importedProfilePictureId = profilePictureId;
  }

  @override
  Future<void> importKeystoneAccount({
    required String name,
    required String ufvk,
    required List<int> seedFingerprint,
    required int zip32Index,
    required int birthdayHeight,
    List<int>? newKeys,
    String profilePictureId = 'pfp-01',
  }) async {
    keystoneName = name;
    keystoneProfilePictureId = profilePictureId;
    keystoneUfvk = ufvk;
    keystoneZip32Index = zip32Index;
    keystoneNewKeys = newKeys;
  }
}

/// Publishes the created account, as the real import does, then holds the
/// mutation open until the test releases it.
class _PublishingAccountNotifier extends _RecordingAccountNotifier {
  final release = Completer<void>();

  @override
  Future<void> importAccount({
    required String mnemonic,
    String bip39Passphrase = '',
    int? birthdayHeight,
    List<int> additionalAccountIndices = const [],
    String? name,
    String profilePictureId = 'pfp-01',
  }) async {
    await super.importAccount(
      mnemonic: mnemonic,
      bip39Passphrase: bip39Passphrase,
      birthdayHeight: birthdayHeight,
      additionalAccountIndices: additionalAccountIndices,
      name: name,
      profilePictureId: profilePictureId,
    );
    state = AsyncData(
      AccountState(
        accounts: [AccountInfo(uuid: 'added', name: name ?? '', order: 0)],
        activeAccountUuid: 'added',
        activeAddress: 'u-added',
      ),
    );
    await release.future;
  }
}

class _RecordingSecurityNotifier extends AppSecurityNotifier {
  _RecordingSecurityNotifier({this.configured = false});
  final bool configured;
  String? preparedPassword;
  var committed = false;

  @override
  AppSecurityState build() =>
      AppSecurityState(isPasswordConfigured: configured, isUnlocked: true);

  @override
  Future<void> preparePasswordSetup(String password) async {
    preparedPassword = password;
  }

  @override
  void commitPasswordSetup() {
    committed = true;
  }

  @override
  Future<void> completePasswordSetup() async => commitPasswordSetup();

  @override
  Future<void> rollbackPasswordSetup() async {}
}

class _NoopSyncNotifier extends SyncNotifier {
  @override
  Future<SyncState> build() async => SyncState();

  @override
  bool needsPauseForWalletMutation() => false;
}
