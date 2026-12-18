@Tags(['mobile'])
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/l10n/app_localizations.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_onboarding_progress_scope.dart';

import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/core/privacy/custom_keyboard_policy.dart';
import 'package:zcash_wallet/src/core/privacy/sensitive_privacy_overlay.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_import_manual_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_import_review_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_import_screens.dart';
import 'package:zcash_wallet/src/features/onboarding/shared/onboarding_flow_args.dart';
import 'package:zcash_wallet/src/features/settings/screens/mobile/mobile_seed_phrase_screen.dart';
import 'package:zcash_wallet/src/rust/frb_generated.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';

import '../../support/sensitive_semantics_support.dart';

const _wordList = ['abandon', 'ability', 'able', 'about', 'zebra'];
const _wordCountSubtitle = 'Accept 12, 15, 18, 21 or 24 words';
const _validMnemonic =
    'abandon ability able about above absent absorb abstract absurd abuse access accident';

Widget _app({
  Locale? locale,
  MnemonicIssue? Function(List<String> words)? mnemonicValidator,
}) {
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
    ],
    child: MaterialApp(
      locale: locale,
      supportedLocales: appSupportedLocales(preview: true),
      localizationsDelegates: appLocalizationsDelegates,
      builder: (_, c) => AppTheme(
        data: AppThemeData.light,
        child: MobileOnboardingProgressFrame(child: c!),
      ),
      home: MobileImportManualScreen(
        wordListOverride: _wordList,
        mnemonicValidator: mnemonicValidator,
      ),
    ),
  );
}

Widget _routedApp() {
  final router = GoRouter(
    initialLocation: '/import/manual',
    routes: [
      GoRoute(
        path: '/import/manual',
        builder: (_, _) =>
            const MobileImportManualScreen(wordListOverride: _wordList),
      ),
      GoRoute(
        path: '/import/review',
        builder: (_, state) {
          final args =
              mobileOnboardingPayload(state.extra)
                  as ImportSecretPassphraseArgs;
          return Scaffold(body: Text('Review: ${args.mnemonic}'));
        },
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
      builder: (_, c) => AppTheme(
        data: AppThemeData.light,
        child: MobileOnboardingProgressFrame(child: c!),
      ),
    ),
  );
}

Widget _stackedManualApp() {
  final words = _validMnemonic.split(' ');
  final router = GoRouter(
    initialLocation: '/method',
    routes: [
      GoRoute(
        path: '/method',
        builder: (context, _) => Scaffold(
          body: Center(
            child: TextButton(
              key: const ValueKey('method_import'),
              onPressed: () => context.push('/import'),
              child: const Text('Method selection'),
            ),
          ),
        ),
      ),
      GoRoute(path: '/import', builder: (_, _) => const MobileImportScreen()),
      GoRoute(
        path: '/import/manual',
        builder: (_, _) => MobileImportManualScreen(
          wordListOverride: words,
          initialAcceptedWords: words,
        ),
      ),
      GoRoute(
        path: '/import/review',
        builder: (_, state) => MobileImportReviewScreen(
          args:
              mobileOnboardingPayload(state.extra)
                  as ImportSecretPassphraseArgs,
        ),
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
      builder: (_, child) => AppTheme(
        data: AppThemeData.light,
        child: MobileOnboardingProgressFrame(child: child!),
      ),
    ),
  );
}

Widget _screenshotApp({
  Stream<void>? screenshotStream,
  SensitivePrivacyOverlayController? privacyOverlayController,
}) {
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
    ],
    child: MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      builder: (_, c) => AppTheme(
        data: AppThemeData.light,
        child: MobileOnboardingProgressFrame(child: c!),
      ),
      home: MobileImportManualScreen(
        wordListOverride: _wordList,
        screenshotStream: screenshotStream,
        privacyOverlayController: privacyOverlayController,
      ),
    ),
  );
}

void _muteSystemChannel(WidgetTester tester) {
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async => null,
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    ),
  );
}

void main() {
  setUpAll(() {
    RustLib.initMock(api: _RustApiFake());
  });

  tearDownAll(RustLib.dispose);

  setUp(() {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    binding.platformDispatcher.views.first
      ..physicalSize = const Size(520, 1100)
      ..devicePixelRatio = 1.0;
  });

  testWidgets('seed field asks the keyboard not to learn words', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    await tester.pump();

    final field = tester.widget<TextField>(
      find.byKey(const ValueKey('mobile_import_manual_field')),
    );
    expect(field.enableIMEPersonalizedLearning, isFalse);
  });

  testWidgets('seed screen rejects custom keyboards while it is showing', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    CustomKeyboardPolicy.resetForTesting();
    const channel = MethodChannel('com.zcash.wallet/keyboard_policy');
    final rejected = <Object?>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'setCustomKeyboardsRejected');
      rejected.add((call.arguments as Map)['rejected']);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    try {
      await tester.pumpWidget(_app());
      await tester.pump();

      expect(rejected, [true]);

      // A later import step keeps its own keyboard once it covers the screen.
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(builder: (_) => const SizedBox()),
        ),
      );
      await tester.pump();
      expect(rejected, [true]);
      await tester.pump(const Duration(seconds: 1));
      expect(rejected, [true, false]);

      // Coming back re-engages as the pop starts, before any frame.
      navigator.pop();
      expect(rejected, [true, false, true]);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      await tester.pumpWidget(const SizedBox());
      expect(rejected, [true, false, true, false]);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('typing a prefix offers suggestions and accepts a word', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    await tester.pump();

    expect(find.text(_wordCountSubtitle), findsOneWidget);
    expect(find.text('01'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('mobile_import_manual_field')),
      'ab',
    );
    await tester.pump();

    // Suggestions for the prefix appear above the keyboard area.
    expect(find.text('abandon'), findsOneWidget);
    expect(find.text('ability'), findsOneWidget);
    expect(find.text('zebra'), findsNothing);
    final inputBottom = tester
        .getBottomLeft(find.byKey(const ValueKey('mobile_import_manual_input')))
        .dy;
    final suggestionsTop = tester
        .getTopLeft(
          find.byKey(const ValueKey('mobile_import_manual_suggestions')),
        )
        .dy;
    expect(suggestionsTop - inputBottom, AppSpacing.sm);
    expect(
      tester
          .getSize(
            find.byKey(const ValueKey('mobile_import_manual_suggestions')),
          )
          .height,
      60,
    );
    expect(
      tester
          .getSize(
            find.byKey(
              const ValueKey('mobile_import_manual_suggestion_abandon'),
            ),
          )
          .height,
      36,
    );

    await tester.tap(find.text('abandon'));
    await tester.pump();

    expect(find.text('02'), findsOneWidget);
    expect(find.textContaining('abandon'), findsOneWidget);
  });

  testWidgets('back from review edits the last word instead of adding a 25th', (
    tester,
  ) async {
    await tester.pumpWidget(_routedApp());
    await tester.pumpAndSettle();

    final field = find.byKey(const ValueKey('mobile_import_manual_field'));
    await tester.enterText(
      field,
      List.filled(kMnemonicMaxWords, 'abandon').join(' '),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('Review:'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.text('Enter your Secret Passphrase'), findsOneWidget);
    expect(tester.widget<TextField>(field).controller!.text, 'abandon');
    expect(find.text('24'), findsOneWidget);

    await tester.enterText(field, 'zebra');
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(find.textContaining('Review:'), findsOneWidget);
    expect(find.textContaining('zebra'), findsOneWidget);
    expect(find.textContaining('found 25'), findsNothing);
  });

  testWidgets('clearing a manual review preserves the import stack', (
    tester,
  ) async {
    await tester.pumpWidget(_stackedManualApp());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('method_import')));
    await tester.pumpAndSettle();
    final entryProgress = tester
        .widget<FractionallySizedBox>(find.byType(FractionallySizedBox).first)
        .widthFactor!;
    await tester.tap(
      find.byKey(const ValueKey('mobile_import_enter_manually')),
    );
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<FractionallySizedBox>(find.byType(FractionallySizedBox).first)
          .widthFactor,
      entryProgress,
    );
    await tester.tap(find.byKey(const ValueKey('mobile_import_manual_finish')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<FractionallySizedBox>(find.byType(FractionallySizedBox).first)
          .widthFactor,
      greaterThan(entryProgress),
    );
    await tester.tap(find.byKey(const ValueKey('mobile_import_review_clear')));
    await tester.pumpAndSettle();

    expect(find.text('Import Wallet'), findsOneWidget);
    expect(find.text('Enter your Secret Passphrase'), findsNothing);
    expect(find.text('Review Import'), findsNothing);
    expect(
      tester
          .widget<FractionallySizedBox>(find.byType(FractionallySizedBox).first)
          .widthFactor,
      entryProgress,
    );

    await tester.tap(find.bySemanticsLabel('Back'));
    await tester.pumpAndSettle();

    expect(find.text('Method selection'), findsOneWidget);
  });

  testWidgets('keyboard action advances without dropping focus', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    await tester.pump();

    final field = find.byKey(const ValueKey('mobile_import_manual_field'));
    await tester.showKeyboard(field);
    await tester.enterText(field, 'abandon');
    await tester.pump();

    expect(
      tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus,
      isTrue,
    );

    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();

    expect(find.text('02'), findsOneWidget);
    expect(find.textContaining('abandon'), findsOneWidget);
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus,
      isTrue,
    );
  });

  testWidgets('an invalid word is shown as an input error', (tester) async {
    await tester.pumpWidget(_app());
    await tester.pump();

    await tester.enterText(
      find.byKey(const ValueKey('mobile_import_manual_field')),
      r'Secr$',
    );
    await tester.pump();

    expect(find.text('Invalid secret passphrase word.'), findsOneWidget);
    expect(find.text('01'), findsOneWidget);
  });

  for (final issue in MnemonicIssue.values) {
    testWidgets('a rejected phrase (${issue.name}) is explained in Korean', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(locale: const Locale('ko'), mnemonicValidator: (_) => issue),
      );
      await tester.pump();

      await tester.enterText(
        find.byKey(const ValueKey('mobile_import_manual_field')),
        List.filled(12, 'abandon').join(' '),
      );
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('mobile_import_manual_finish')),
      );
      await tester.pump();

      final ko = lookupAppLocalizations(const Locale('ko'));
      expect(find.text(mnemonicIssueText(ko, issue, 12)), findsOneWidget);
    });
  }

  testWidgets('undo steps back to re-edit the previous word', (tester) async {
    await tester.pumpWidget(_app());
    await tester.pump();

    await tester.enterText(
      find.byKey(const ValueKey('mobile_import_manual_field')),
      'zebra ',
    );
    await tester.pump();
    expect(find.text('02'), findsOneWidget);

    await tester.tap(find.text('Undo last word'));
    await tester.pump();

    expect(find.text('01'), findsOneWidget);
  });

  Future<void> paste(WidgetTester tester, String text) async {
    await tester.enterText(
      find.byKey(const ValueKey('mobile_import_manual_field')),
      text,
    );
    await tester.pump();
  }

  testWidgets('pasting multiple valid words fills consecutive slots', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    await tester.pump();

    await paste(tester, 'abandon ability able');

    expect(find.text('04'), findsOneWidget);
    expect(find.text('abandon · ability · able'), findsOneWidget);
  });

  testWidgets('pasting stops at the first non-word and ignores the rest', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    await tester.pump();

    await paste(tester, 'abandon ability notaword able');

    expect(find.text('03'), findsOneWidget);
    expect(find.text('abandon · ability'), findsOneWidget);
    expect(find.textContaining("Stopped at 'notaword'"), findsOneWidget);
  });

  testWidgets('pasting cleans separators like commas and numbering', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    await tester.pump();

    await paste(tester, '1. "abandon", 2. "ability"; 3. "able"');

    expect(find.text('04'), findsOneWidget);
    expect(find.text('abandon · ability · able'), findsOneWidget);
  });

  testWidgets('pasting appends from the current position', (tester) async {
    await tester.pumpWidget(_app());
    await tester.pump();

    await paste(tester, 'zebra ');
    expect(find.text('02'), findsOneWidget);

    await paste(tester, 'abandon ability');

    expect(find.text('04'), findsOneWidget);
    expect(find.text('zebra · abandon · ability'), findsOneWidget);
  });

  testWidgets('pasting a leading non-word fills nothing', (tester) async {
    await tester.pumpWidget(_app());
    await tester.pump();

    await paste(tester, 'notaword abandon');

    expect(find.text('01'), findsOneWidget);
    expect(find.textContaining("Stopped at 'notaword'"), findsOneWidget);
    expect(find.text('Undo last word'), findsNothing);
  });

  testWidgets('warns on a screenshot once a word is on screen', (tester) async {
    final screenshots = StreamController<void>();
    addTearDown(screenshots.close);
    _muteSystemChannel(tester);

    await tester.pumpWidget(
      _screenshotApp(screenshotStream: screenshots.stream),
    );
    await tester.pump();

    // Empty field — nothing to protect yet.
    screenshots.add(null);
    await tester.pumpAndSettle();
    expect(find.byType(MobileSeedScreenshotWarningSheet), findsNothing);

    await tester.enterText(
      find.byKey(const ValueKey('mobile_import_manual_field')),
      'abandon',
    );
    await tester.pump();

    screenshots.add(null);
    await tester.pumpAndSettle();
    expect(find.byType(MobileSeedScreenshotWarningSheet), findsOneWidget);
    expect(find.textContaining('Don’t take screenshots'), findsOneWidget);
  });

  testWidgets(
    'covers the field once a word is on screen when the controller is unsafe',
    (tester) async {
      final privacyController = SensitivePrivacyOverlayController(
        initiallySafe: false,
      );
      addTearDown(privacyController.dispose);

      await tester.pumpWidget(
        _screenshotApp(privacyOverlayController: privacyController),
      );
      await tester.pump();

      // An empty field has nothing to blank, even when unsafe.
      expect(find.byKey(SensitivePrivacyOverlay.shieldKey), findsNothing);

      await tester.enterText(
        find.byKey(const ValueKey('mobile_import_manual_field')),
        'ab',
      );
      await tester.pump();
      // A typed word turns on protection; the shield covers the field.
      expect(find.byKey(SensitivePrivacyOverlay.shieldKey), findsOneWidget);

      privacyController.markSafe();
      await tester.pump();
      expect(find.byKey(SensitivePrivacyOverlay.shieldKey), findsNothing);
    },
  );

  testWidgets('typed words stay away from accessibility services until the '
      'window is protected', (tester) async {
    final semantics = tester.ensureSemantics();
    final protection = Completer<Object?>();
    mockAccessibilityDataSensitive(tester, () => protection.future);

    await tester.pumpWidget(_app());
    await tester.enterText(
      find.byKey(const ValueKey('mobile_import_manual_field')),
      'aban',
    );
    await tester.pump();

    expect(semanticsExposes('aban'), isFalse);

    protection.complete({'applied': true});
    // One pump delivers the reply, the next rebuilds with it.
    await tester.pump();
    await tester.pump();

    expect(semanticsExposes('aban'), isTrue);
    semantics.dispose();
  });
}

class _RustApiFake implements RustLibApi {
  @override
  bool crateApiWalletValidateMnemonic({required String mnemonic}) {
    final count = mnemonic.trim().split(RegExp(r'\s+')).length;
    return count >= 12 && count <= 24 && count % 3 == 0;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}
