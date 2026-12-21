import 'package:flutter/material.dart'
    show Color, FontWeight, MaterialApp, Scaffold, Scrollbar, TextField;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart'
    show
        BackdropFilter,
        BoxDecoration,
        ColoredBox,
        Column,
        DecoratedBox,
        Expanded,
        Focus,
        FocusNode,
        Positioned,
        RichText,
        Scrollable,
        ScrollableState,
        SingleChildScrollView,
        Size,
        SizedBox,
        Text,
        ValueKey,
        Widget;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/privacy/sensitive_privacy_overlay.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_back_link.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/features/onboarding/import/import_secret_passphrase_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/import/import_split_view.dart';
import 'package:zcash_wallet/src/features/onboarding/shared/onboarding_flow_args.dart';
import 'package:zcash_wallet/src/rust/frb_generated.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';

import '../../support/sensitive_semantics_support.dart';

void main() {
  setUpAll(() {
    RustLib.initMock(api: _RustApiFake());
  });

  tearDownAll(RustLib.dispose);

  testWidgets('shows BIP39 prefix suggestions for the focused word', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(_importPassphraseScreen());
    await tester.enterText(_wordField(0), 'ca');
    await tester.pump();

    expect(find.text('cabbage'), findsOneWidget);
    expect(find.text('cabin'), findsOneWidget);
    expect(find.text('cable'), findsOneWidget);
    expect(find.text('cactus'), findsOneWidget);
  });

  testWidgets('macOS keeps typed words and suggestions from accessibility '
      'apps', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final semantics = tester.ensureSemantics();
    await _setDesktopViewport(tester);
    await tester.pumpWidget(_importPassphraseScreen());
    await tester.enterText(_wordField(0), 'cab');
    await tester.pump();

    expect(find.text('cabbage'), findsOneWidget);
    expect(semanticsExposes('cab'), isFalse);
    debugDefaultTargetPlatformOverride = null;
    semantics.dispose();
  });

  testWidgets('lays out mnemonic fields from left to right by word number', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(_importPassphraseScreen());

    final first = tester.getTopLeft(_wordField(0));
    final second = tester.getTopLeft(_wordField(1));
    final third = tester.getTopLeft(_wordField(2));
    final fourth = tester.getTopLeft(_wordField(3));

    expect(second.dy, first.dy);
    expect(third.dy, first.dy);
    expect(second.dx, greaterThan(first.dx));
    expect(third.dx, greaterThan(second.dx));
    expect(fourth.dx, first.dx);
    expect(fourth.dy, greaterThan(first.dy));
  });

  testWidgets('shows the key icon before the mnemonic card title', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(_importPassphraseScreen());

    final card = find.byKey(const ValueKey('import_mnemonic_card'));
    final iconFinder = find.descendant(
      of: card,
      matching: find.byType(AppIcon),
    );
    final titleFinder = find.descendant(
      of: card,
      matching: find.text('Secret Passphrase'),
    );
    final icon = tester.widget<AppIcon>(iconFinder);

    expect(icon.name, AppIcons.key);
    expect(icon.size, AppIconSize.medium);
    expect(icon.color, AppThemeData.light.colors.text.homeCard);
    expect(
      tester.getTopLeft(titleFinder).dx - tester.getTopRight(iconFinder).dx,
      AppSpacing.xxs,
    );
  });

  testWidgets('centers the BIP39 action in the visible footer area', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(_importPassphraseScreen());

    final visibleTop = tester
        .getBottomLeft(find.byKey(const ValueKey('import_mnemonic_card')))
        .dy;
    final visibleBottom = tester
        .getBottomLeft(find.byKey(const ValueKey('bip39_passphrase_action')))
        .dy;
    final textCenter = tester
        .getCenter(find.text('Add BIP39 Passphrase (Optional)'))
        .dy;

    expect(textCenter, closeTo((visibleTop + visibleBottom) / 2, 0.1));
  });

  testWidgets('moves to the next field for a uniquely completed BIP39 word', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(_importPassphraseScreen());

    await tester.enterText(_wordField(0), 'Abandon');
    await tester.pump();

    expect(_textField(tester, 0).controller!.text, 'abandon');
    expect(_textField(tester, 1).focusNode!.hasFocus, isTrue);
  });

  testWidgets('keeps focus when a valid word has longer prefix candidates', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _importPassphraseScreen(wordListOverride: const ['act', 'action']),
    );

    await tester.enterText(_wordField(0), 'act');
    await tester.pump();

    expect(_textField(tester, 0).focusNode!.hasFocus, isTrue);
    expect(find.text('action'), findsOneWidget);
  });

  testWidgets('keeps focus for an invalid mnemonic word', (tester) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(_importPassphraseScreen());

    await tester.enterText(_wordField(0), 'zzz');
    await tester.pump();

    expect(_textField(tester, 0).focusNode!.hasFocus, isTrue);
  });

  testWidgets('keeps focus on the last uniquely completed BIP39 word', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(_importPassphraseScreen());

    await tester.enterText(_wordField(23), 'abandon');
    await tester.pump();

    expect(_textField(tester, 23).focusNode!.hasFocus, isTrue);
  });

  testWidgets('moves next after an IME commits a uniquely completed word', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(_importPassphraseScreen());
    await tester.tap(_wordField(0));
    await tester.pump();

    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'abandon',
        selection: TextSelection.collapsed(offset: 7),
        composing: TextRange(start: 0, end: 7),
      ),
    );
    await tester.pump();

    expect(_textField(tester, 0).focusNode!.hasFocus, isTrue);

    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'abandon',
        selection: TextSelection.collapsed(offset: 7),
      ),
    );
    await tester.pump();

    expect(_textField(tester, 1).focusNode!.hasFocus, isTrue);
  });

  testWidgets(
    'shows the body scrollbar only below the reference layout height',
    (tester) async {
      await _setDesktopViewport(tester, const Size(1080, 720));
      await tester.pumpWidget(_importPassphraseScreen());

      expect(find.byType(SingleChildScrollView), findsOneWidget);
      expect(find.byType(Scrollbar), findsOneWidget);
      expect(
        tester.widget<Scrollbar>(find.byType(Scrollbar)).thumbVisibility,
        isFalse,
      );
      final referenceFirstFieldTop = tester.getTopLeft(_wordField(0)).dy;
      final referenceButtonTop = tester
          .getTopLeft(find.byKey(_submitButtonKey))
          .dy;
      final referencePassphraseBottom = tester
          .getBottomLeft(find.byKey(const ValueKey('bip39_passphrase_action')))
          .dy;
      expect(referenceButtonTop - referencePassphraseBottom, closeTo(24, 0.1));

      await tester.binding.setSurfaceSize(const Size(1080, 560));
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.byType(SingleChildScrollView), findsOneWidget);
      expect(find.byType(Scrollbar), findsOneWidget);
      expect(
        tester.widget<Scrollbar>(find.byType(Scrollbar)).thumbVisibility,
        isTrue,
      );
      expect(
        tester.getSize(find.byType(SingleChildScrollView)).width,
        greaterThan(396),
      );
      final bodyScrollable = tester.state<ScrollableState>(
        find.byType(Scrollable).first,
      );
      expect(bodyScrollable.position.maxScrollExtent, greaterThan(32));
      bodyScrollable.position.jumpTo(bodyScrollable.position.maxScrollExtent);
      await tester.pump();

      final viewportBottom = tester
          .getBottomLeft(find.byType(SingleChildScrollView))
          .dy;
      final buttonBottom = tester
          .getBottomLeft(find.byKey(_submitButtonKey))
          .dy;
      expect(viewportBottom - buttonBottom, closeTo(32, 0.1));
      bodyScrollable.position.jumpTo(0);
      await tester.pump();

      expect(tester.getTopLeft(_wordField(0)).dy, referenceFirstFieldTop);
      expect(
        tester.getTopLeft(find.byKey(_submitButtonKey)).dy,
        referenceButtonTop,
      );

      await tester.binding.setSurfaceSize(const Size(1080, 900));
      await tester.pump();

      expect(
        tester.widget<Scrollbar>(find.byType(Scrollbar)).thumbVisibility,
        isFalse,
      );
      expect(
        tester.getTopLeft(_wordField(0)).dy,
        greaterThan(referenceFirstFieldTop),
      );
      expect(
        tester.getTopLeft(find.byKey(_submitButtonKey)).dy,
        greaterThan(referenceButtonTop),
      );
      expect(
        tester.getBottomLeft(find.byType(SingleChildScrollView)).dy -
            tester.getBottomLeft(find.byKey(_submitButtonKey)).dy,
        closeTo(0, 0.1),
      );
    },
  );

  testWidgets('fits the production onboarding shell without scrolling', (
    tester,
  ) async {
    await _setDesktopViewport(tester, const Size(1080, 720));
    await tester.pumpWidget(_importPassphraseShell());
    await tester.pump();

    expect(
      tester.widget<Scrollbar>(find.byType(Scrollbar)).thumbVisibility,
      isFalse,
    );
    final bodyScrollable = tester.state<ScrollableState>(
      find.byType(Scrollable).first,
    );
    expect(bodyScrollable.position.maxScrollExtent, 0);

    final passphraseBottom = tester
        .getBottomLeft(find.byKey(const ValueKey('bip39_passphrase_action')))
        .dy;
    final buttonTop = tester.getTopLeft(find.byKey(_submitButtonKey)).dy;
    expect(buttonTop - passphraseBottom, closeTo(24, 0.1));
  });

  testWidgets('uses home-card colors for mnemonic word field states', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(_importPassphraseScreen());

    final colors = AppThemeData.light.colors;

    expect(
      _fieldNumberColor(tester, '02'),
      colors.text.homeCard.withValues(alpha: 0.4),
    );
    expect(
      _textField(tester, 1).decoration?.hintStyle?.fontWeight,
      FontWeight.w500,
    );
    expect(
      _textField(tester, 1).decoration?.hintStyle?.color,
      colors.text.homeCard.withValues(alpha: 0.2),
    );
    final defaultUnderline = tester.widget<Positioned>(
      find.byKey(const ValueKey('import_mnemonic_straight_underline_1')),
    );
    expect(defaultUnderline.left, 22.5);
    expect(defaultUnderline.bottom, 1.5);
    expect(defaultUnderline.width, 87);
    expect(defaultUnderline.height, 1);
    expect(
      tester
          .widget<ColoredBox>(
            find.descendant(
              of: find.byKey(
                const ValueKey('import_mnemonic_straight_underline_1'),
              ),
              matching: find.byType(ColoredBox),
            ),
          )
          .color,
      colors.text.homeCard.withValues(alpha: 0.2),
    );

    await tester.enterText(_wordField(0), 'zzz');
    await tester.pump();

    expect(
      _fieldNumberColor(tester, '01'),
      colors.text.homeCard.withValues(alpha: 0.72),
    );
    expect(
      find.byKey(const ValueKey('import_mnemonic_invalid_underline_0')),
      findsNothing,
    );
    final focusedUnderline = tester.widget<Positioned>(
      find.byKey(const ValueKey('import_mnemonic_straight_underline_0')),
    );
    expect(focusedUnderline.left, 22.5);
    expect(focusedUnderline.width, 87);
    expect(focusedUnderline.height, 1);
    expect(
      tester
          .widget<ColoredBox>(
            find.descendant(
              of: find.byKey(
                const ValueKey('import_mnemonic_straight_underline_0'),
              ),
              matching: find.byType(ColoredBox),
            ),
          )
          .color,
      colors.text.homeCard,
    );

    _textField(tester, 1).focusNode!.requestFocus();
    await tester.pump();

    expect(_fieldNumberColor(tester, '01'), colors.text.destructive);
    expect(_textField(tester, 0).style?.color, colors.text.destructive);
    expect(
      find.byKey(const ValueKey('import_mnemonic_invalid_underline_0')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('import_mnemonic_straight_underline_0')),
      findsNothing,
    );

    await tester.enterText(_wordField(2), 'abandon');
    _textField(tester, 3).focusNode!.requestFocus();
    await tester.pump();

    expect(
      _fieldNumberColor(tester, '03'),
      colors.text.homeCard.withValues(alpha: 0.72),
    );
    expect(_textField(tester, 2).style?.color, colors.text.homeCard);
    expect(_textField(tester, 2).style?.fontWeight, FontWeight.w500);
    expect(
      find.byKey(const ValueKey('import_mnemonic_invalid_underline_2')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('import_mnemonic_straight_underline_2')),
      findsOneWidget,
    );
  });

  testWidgets('adds a BIP39 passphrase and submits it unchanged', (
    tester,
  ) async {
    ImportBirthdayArgs? submittedArgs;
    final router = _importPassphraseRouter((args) => submittedArgs = args);
    addTearDown(router.dispose);

    await _setDesktopViewport(tester);
    await tester.pumpWidget(_routerHarness(router));
    await tester.tap(find.byKey(const ValueKey('bip39_passphrase_action')));
    await tester.pumpAndSettle();

    expect(find.text('BIP39 Passphrase (Optional)'), findsOneWidget);
    expect(find.textContaining('“25th word”'), findsOneWidget);
    expect(find.text('Add'), findsOneWidget);
    await tester.enterText(_bip39PassphraseField, '  My TREZOR phrase  ');
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey('bip39_passphrase_save_button')),
    );
    await tester.pumpAndSettle();

    expect(find.text('Edit'), findsOneWidget);
    expect(find.textContaining('BIP39 Passphrase:'), findsOneWidget);
    await _enterWords(tester, 12);
    await tester.tap(find.byKey(_submitButtonKey));
    await tester.pumpAndSettle();

    expect(submittedArgs?.bip39Passphrase, '  My TREZOR phrase  ');
  });

  testWidgets('removes an existing BIP39 passphrase by saving it empty', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(_importPassphraseScreen());
    await tester.tap(find.byKey(const ValueKey('bip39_passphrase_action')));
    await tester.pumpAndSettle();

    expect(
      tester
          .widget<AppButton>(
            find.byKey(const ValueKey('bip39_passphrase_save_button')),
          )
          .onPressed,
      isNull,
    );

    await tester.enterText(_bip39PassphraseField, 'secret');
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey('bip39_passphrase_save_button')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('bip39_passphrase_action')));
    await tester.pumpAndSettle();
    await tester.enterText(_bip39PassphraseField, '');
    await tester.pump();

    expect(
      tester
          .widget<AppButton>(
            find.byKey(const ValueKey('bip39_passphrase_save_button')),
          )
          .onPressed,
      isNotNull,
    );

    await tester.tap(
      find.byKey(const ValueKey('bip39_passphrase_save_button')),
    );
    await tester.pumpAndSettle();

    expect(find.text('Add BIP39 Passphrase (Optional)'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('bip39_passphrase_preview')),
      findsNothing,
    );
  });

  testWidgets(
    'keeps the existing BIP39 passphrase when clearing then canceling',
    (tester) async {
      await _setDesktopViewport(tester);
      await tester.pumpWidget(_importPassphraseScreen());
      await tester.tap(find.byKey(const ValueKey('bip39_passphrase_action')));
      await tester.pumpAndSettle();
      await tester.enterText(_bip39PassphraseField, 'secret');
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('bip39_passphrase_save_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('bip39_passphrase_action')));
      await tester.pumpAndSettle();
      await tester.enterText(_bip39PassphraseField, '');
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('bip39_passphrase_cancel_button')),
      );
      await tester.pumpAndSettle();

      expect(find.text('BIP39 Passphrase: secret'), findsOneWidget);
      expect(find.text('Edit'), findsOneWidget);
    },
  );

  for (final theme in [AppThemeData.light, AppThemeData.dark]) {
    testWidgets(
      'saved BIP39 passphrase footer matches ${theme == AppThemeData.light ? 'light' : 'dark'} styling',
      (tester) async {
        await _setDesktopViewport(tester);
        await tester.pumpWidget(_importPassphraseScreen(theme: theme));
        await tester.tap(find.byKey(const ValueKey('bip39_passphrase_action')));
        await tester.pumpAndSettle();
        await tester.enterText(_bip39PassphraseField, 'secret');
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey('bip39_passphrase_save_button')),
        );
        await tester.pumpAndSettle();

        final action = find.byKey(const ValueKey('bip39_passphrase_action'));
        expect(
          find.descendant(
            of: action,
            matching: find.byWidgetPredicate(
              (widget) => widget is AppIcon && widget.name == AppIcons.edit,
            ),
          ),
          findsNothing,
        );

        final decoratedBox = tester.widget<DecoratedBox>(
          find.descendant(of: action, matching: find.byType(DecoratedBox)),
        );
        final decoration = decoratedBox.decoration as BoxDecoration;
        expect(decoration.boxShadow, appSurfaceShadow(theme.colors));
      },
    );
  }

  testWidgets('limits BIP39 passphrases to 100 user-perceived characters', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(_importPassphraseScreen());
    await tester.tap(find.byKey(const ValueKey('bip39_passphrase_action')));
    await tester.pumpAndSettle();

    expect(find.text('1–100 characters'), findsOneWidget);

    const grapheme = '👍🏽';
    final hundredGraphemes = List.filled(100, grapheme).join();
    await tester.enterText(_bip39PassphraseField, hundredGraphemes);
    await tester.pump();

    final saveButton = tester.widget<AppButton>(
      find.byKey(const ValueKey('bip39_passphrase_save_button')),
    );
    expect(saveButton.onPressed, isNotNull);
    expect(
      tester.widget<TextField>(_bip39PassphraseField).controller?.text,
      hundredGraphemes,
    );

    await tester.enterText(_bip39PassphraseField, '$hundredGraphemes$grapheme');
    await tester.pump();

    expect(
      tester.widget<TextField>(_bip39PassphraseField).controller?.text,
      hundredGraphemes,
    );
  });

  testWidgets('Clear resets mnemonic words and the BIP39 passphrase', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(_importPassphraseScreen());
    await tester.enterText(_wordField(0), 'abandon');
    await tester.tap(find.byKey(const ValueKey('bip39_passphrase_action')));
    await tester.pumpAndSettle();
    await tester.enterText(_bip39PassphraseField, 'secret');
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey('bip39_passphrase_save_button')),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('import_mnemonic_clear_button')),
    );
    await tester.pump();

    expect(_textField(tester, 0).controller!.text, isEmpty);
    expect(find.text('Add BIP39 Passphrase (Optional)'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('import_mnemonic_clear_button')),
      findsNothing,
    );
  });

  testWidgets('Clear button responds to a pointer tap', (tester) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(_importPassphraseScreen());
    await tester.enterText(_wordField(0), 'abandon');
    await tester.pump();

    final buttonFinder = find.byKey(
      const ValueKey('import_mnemonic_clear_button'),
    );
    final button = tester.widget<AppButton>(buttonFinder);

    expect(button.variant, AppButtonVariant.secondary);
    expect(button.size, AppButtonSize.mediumLarge);
    expect(button.height, 24);
    expect(button.leading, isNull);
    expect(
      find.descendant(of: buttonFinder, matching: find.byType(AppIcon)),
      findsNothing,
    );
    // At least 52 wide, and wider when the label needs it: the test font
    // and Korean are wider than "Clear", and the label must stay one line.
    final pillSize = tester.getSize(buttonFinder);
    final label = tester.renderObject<RenderParagraph>(
      find.descendant(of: buttonFinder, matching: find.byType(RichText)),
    );
    expect(pillSize.width, greaterThanOrEqualTo(52));
    expect(pillSize.height, 24);
    expect(
      label.getMaxIntrinsicWidth(double.infinity),
      lessThanOrEqualTo(label.size.width),
    );

    await tester.tapAt(tester.getCenter(buttonFinder));
    await tester.pump();

    expect(_textField(tester, 0).controller!.text, isEmpty);
  });

  testWidgets('keeps autocomplete overlay stable while resizing the body', (
    tester,
  ) async {
    await _setDesktopViewport(tester, const Size(1080, 720));
    await tester.pumpWidget(_importPassphraseScreen());
    await tester.enterText(_wordField(0), 'cab');
    await tester.pump();

    expect(find.text('cabbage'), findsOneWidget);

    await tester.binding.setSurfaceSize(const Size(1080, 560));
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.text('cabbage'), findsOneWidget);

    await tester.binding.setSurfaceSize(const Size(1080, 720));
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.text('cabbage'), findsOneWidget);
  });

  testWidgets(
    'tapping a suggestion fills the word and focuses the next field',
    (tester) async {
      await _setDesktopViewport(tester);
      await tester.pumpWidget(_importPassphraseScreen());
      await tester.enterText(_wordField(0), 'cab');
      await tester.pump();

      await tester.tap(find.text('cabbage'));
      await tester.pump();

      expect(_textField(tester, 0).controller!.text, 'cabbage');
      expect(_textField(tester, 1).focusNode!.hasFocus, isTrue);
    },
  );

  testWidgets('Enter accepts the highlighted suggestion and moves next', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(_importPassphraseScreen());
    await tester.enterText(_wordField(0), 'cab');
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();

    expect(_textField(tester, 0).controller!.text, 'cabbage');
    expect(_textField(tester, 1).focusNode!.hasFocus, isTrue);
  });

  testWidgets('Tab moves the highlighted suggestion down without selecting', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(_importPassphraseScreen());
    await tester.enterText(_wordField(0), 'cab');
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();

    expect(_textField(tester, 0).controller!.text, 'cab');
    expect(_textField(tester, 0).focusNode!.hasFocus, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();

    expect(_textField(tester, 0).controller!.text, 'cabin');
    expect(_textField(tester, 1).focusNode!.hasFocus, isTrue);
  });

  testWidgets('Shift+Tab moves the highlighted suggestion up', (tester) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(_importPassphraseScreen());
    await tester.enterText(_wordField(0), 'cab');
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();

    expect(_textField(tester, 0).controller!.text, 'cabin');
    expect(_textField(tester, 1).focusNode!.hasFocus, isTrue);
  });

  testWidgets('Tab moves focus when autocomplete is hidden', (tester) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(_importPassphraseScreen());
    await tester.enterText(_wordField(0), 'zzz');
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();

    expect(_textField(tester, 0).controller!.text, 'zzz');
    expect(_textField(tester, 1).focusNode!.hasFocus, isTrue);
  });

  testWidgets('Tab leaves the last word when autocomplete is hidden', (
    tester,
  ) async {
    final afterNode = FocusNode();
    addTearDown(afterNode.dispose);

    await _setDesktopViewport(tester);
    await tester.pumpWidget(_importPassphraseScreen(afterNode: afterNode));
    await tester.enterText(_wordField(23), 'zzz');
    _textField(tester, 23).focusNode!.requestFocus();
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();

    expect(afterNode.hasFocus, isTrue);
  });

  testWidgets('Tab from the focus cycle end enters the first word', (
    tester,
  ) async {
    final afterNode = FocusNode();
    addTearDown(afterNode.dispose);

    await _setDesktopViewport(tester);
    await tester.pumpWidget(_importPassphraseScreen(afterNode: afterNode));
    afterNode.requestFocus();
    await tester.pump();

    // The pane toolbar's back link is keyboard-focusable, so wrapping past the
    // end of the cycle stops there before reaching the mnemonic grid.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();

    expect(
      tester.binding.focusManager.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<AppBackLink>(),
      isNotNull,
    );
    expect(_textField(tester, 0).focusNode!.hasFocus, isFalse);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();

    expect(_textField(tester, 0).focusNode!.hasFocus, isTrue);
  });

  testWidgets('Shift+Tab leaves the first word when autocomplete is hidden', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(_importPassphraseScreen());
    await tester.enterText(_wordField(0), 'zzz');
    await tester.pump();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();

    expect(_textField(tester, 0).focusNode!.hasFocus, isFalse);
  });

  testWidgets(
    'Tab scrolls clipped suggestions when highlight moves below view',
    (tester) async {
      await _setDesktopViewport(tester, const Size(1280, 720));
      await tester.pumpWidget(_importPassphraseScreen());
      await tester.enterText(_wordField(23), 'ca');
      await tester.pump();

      final scrollable = tester.state<ScrollableState>(
        find.byType(Scrollable).last,
      );
      expect(scrollable.position.viewportDimension, lessThan(152));
      expect(find.text('cage'), findsNothing);

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();

      expect(scrollable.position.pixels, greaterThan(0));

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();

      expect(_textField(tester, 23).controller!.text, 'cage');
    },
  );

  testWidgets('keeps existing paste-to-fill behavior', (tester) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(_importPassphraseScreen());
    await tester.enterText(_wordField(0), 'abandon ability able');
    await tester.pump();

    expect(_textField(tester, 0).controller!.text, 'abandon');
    expect(_textField(tester, 1).controller!.text, 'ability');
    expect(_textField(tester, 2).controller!.text, 'able');
    expect(_textField(tester, 3).focusNode!.hasFocus, isTrue);
  });

  testWidgets(
    'submits a valid 12-word mnemonic without requiring empty fields',
    (tester) async {
      ImportBirthdayArgs? submittedArgs;
      final router = _importPassphraseRouter((args) => submittedArgs = args);
      addTearDown(router.dispose);

      await _setDesktopViewport(tester);
      await tester.pumpWidget(_routerHarness(router));
      await _enterWords(tester, 12);

      expect(_submitButton(tester).onPressed, isNotNull);

      await tester.tap(find.byKey(_submitButtonKey));
      await tester.pumpAndSettle();

      expect(submittedArgs?.mnemonic, _words(12).join(' '));
    },
  );

  testWidgets('accepts supported mnemonic lengths and rejects partial steps', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(_importPassphraseScreen());

    await _enterWords(tester, 12);
    expect(_submitButton(tester).onPressed, isNotNull);

    await tester.enterText(_wordField(12), _wordAt(12));
    await tester.pump();
    expect(_submitButton(tester).onPressed, isNull);

    await tester.enterText(_wordField(13), _wordAt(13));
    await tester.enterText(_wordField(14), _wordAt(14));
    await tester.pump();
    expect(_submitButton(tester).onPressed, isNotNull);
  });

  testWidgets(
    'rejects mnemonic words with a gap before the last entered word',
    (tester) async {
      await _setDesktopViewport(tester);
      await tester.pumpWidget(_importPassphraseScreen());

      await _enterWords(tester, 12);
      expect(_submitButton(tester).onPressed, isNotNull);

      await tester.enterText(_wordField(5), '');
      await tester.pump();

      expect(_submitButton(tester).onPressed, isNull);
    },
  );

  testWidgets(
    'privacy shield ignores empty focused words when focus is unsafe',
    (tester) async {
      final controller = SensitivePrivacyOverlayController(
        initiallySafe: false,
      );
      addTearDown(controller.dispose);

      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _importPassphraseScreen(privacyOverlayController: controller),
      );

      _textField(tester, 0).focusNode!.requestFocus();
      await tester.pump();

      expect(_textField(tester, 0).focusNode!.hasFocus, isTrue);
      expect(_textField(tester, 0).controller!.text, isEmpty);
      expect(find.byKey(SensitivePrivacyOverlay.shieldKey), findsNothing);
    },
  );

  testWidgets('privacy shield covers entered words when focus is unsafe', (
    tester,
  ) async {
    final controller = SensitivePrivacyOverlayController(initiallySafe: false);
    addTearDown(controller.dispose);

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _importPassphraseScreen(privacyOverlayController: controller),
    );

    expect(find.byKey(SensitivePrivacyOverlay.shieldKey), findsNothing);

    await tester.enterText(_wordField(0), 'abandon');
    await tester.pump();

    expect(find.byKey(SensitivePrivacyOverlay.shieldKey), findsOneWidget);
    expect(find.byType(BackdropFilter), findsOneWidget);

    controller.markSafe();
    await tester.pump();

    expect(find.byKey(SensitivePrivacyOverlay.shieldKey), findsNothing);
  });

  testWidgets('privacy shield covers the open BIP39 passphrase modal', (
    tester,
  ) async {
    final controller = SensitivePrivacyOverlayController();
    addTearDown(controller.dispose);

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _importPassphraseScreen(privacyOverlayController: controller),
    );
    await tester.tap(find.byKey(const ValueKey('bip39_passphrase_action')));
    await tester.pumpAndSettle();
    await tester.enterText(_bip39PassphraseField, 'secret');
    await tester.pump();

    expect(
      find.ancestor(
        of: _bip39PassphraseField,
        matching: find.byType(SensitivePrivacyOverlay),
      ),
      findsOneWidget,
    );

    controller.markUnsafe();
    await tester.pump();

    expect(find.byKey(SensitivePrivacyOverlay.shieldKey), findsOneWidget);
  });

  testWidgets('privacy shield hides active autocomplete suggestions', (
    tester,
  ) async {
    final controller = SensitivePrivacyOverlayController();
    addTearDown(controller.dispose);

    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _importPassphraseScreen(privacyOverlayController: controller),
    );
    await tester.enterText(_wordField(0), 'cab');
    await tester.pump();

    expect(find.text('cabbage'), findsOneWidget);

    controller.markUnsafe();
    await tester.pump();

    expect(find.byKey(SensitivePrivacyOverlay.shieldKey), findsOneWidget);
    expect(find.text('cabbage'), findsNothing);

    controller.markSafe();
    await tester.pump();

    expect(find.byKey(SensitivePrivacyOverlay.shieldKey), findsNothing);
    expect(find.text('cabbage'), findsNothing);

    await tester.tap(_wordField(0));
    await tester.pump();
    await tester.pump();

    expect(find.text('cabbage'), findsOneWidget);

    controller.markUnsafe();
    await tester.pump();
    controller.markSafe();
    await tester.pump();

    expect(find.text('cabbage'), findsNothing);

    await tester.tap(_wordField(0));
    await tester.pump();
    await tester.pump();

    expect(find.text('cabbage'), findsOneWidget);
  });
}

Future<void> _setDesktopViewport(
  WidgetTester tester, [
  Size size = const Size(1280, 900),
]) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() async {
    await tester.binding.setSurfaceSize(null);
  });
}

Widget _importPassphraseScreen({
  FocusNode? afterNode,
  SensitivePrivacyOverlayController? privacyOverlayController,
  List<String>? wordListOverride,
  AppThemeData theme = AppThemeData.light,
}) {
  Widget body = ImportSecretPassphraseScreen(
    privacyOverlayController: privacyOverlayController,
    wordListOverride: wordListOverride,
  );
  if (afterNode != null) {
    body = Column(
      children: [
        Expanded(child: body),
        Focus(focusNode: afterNode, child: const SizedBox(width: 1, height: 1)),
      ],
    );
  }

  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
    ],
    child: MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      home: AppTheme(
        data: theme,
        child: Scaffold(body: body),
      ),
    ),
  );
}

Widget _importPassphraseShell() {
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
    ],
    child: MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      home: AppTheme(
        data: AppThemeData.light,
        child: Scaffold(
          body: ImportOnboardingShell(
            activeStep: ImportOnboardingStep.secretPassphrase,
            showPasswordStep: false,
            child: const ImportSecretPassphraseScreen(),
          ),
        ),
      ),
    ),
  );
}

GoRouter _importPassphraseRouter(
  void Function(ImportBirthdayArgs args) onSubmit,
) {
  return GoRouter(
    initialLocation: '/import',
    routes: [
      GoRoute(
        path: '/import',
        builder: (_, _) => const Scaffold(body: ImportSecretPassphraseScreen()),
      ),
      GoRoute(
        path: '/import/birthday',
        builder: (_, state) {
          onSubmit(state.extra as ImportBirthdayArgs);
          return const SizedBox.shrink();
        },
      ),
      GoRoute(path: '/welcome', builder: (_, _) => const SizedBox.shrink()),
    ],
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
        data: AppThemeData.light,
        child: child ?? const SizedBox.shrink(),
      ),
    ),
  );
}

Finder _wordField(int index) => find.byType(TextField).at(index);

Finder get _bip39PassphraseField => find.descendant(
  of: find.byKey(const ValueKey('bip39_passphrase_field')),
  matching: find.byType(TextField),
);

TextField _textField(WidgetTester tester, int index) {
  return tester.widget<TextField>(_wordField(index));
}

const _submitButtonKey = ValueKey('import_secret_submit_button');

AppButton _submitButton(WidgetTester tester) {
  return tester.widget<AppButton>(find.byKey(_submitButtonKey));
}

Color? _fieldNumberColor(WidgetTester tester, String label) {
  expect(find.text(label), findsOneWidget);
  return tester.widget<Text>(find.text(label)).style?.color;
}

Future<void> _enterWords(WidgetTester tester, int count) async {
  for (var index = 0; index < count; index++) {
    await tester.enterText(_wordField(index), _wordAt(index));
  }
  await tester.pump();
}

List<String> _words(int count) {
  return List.generate(count, _wordAt);
}

String _wordAt(int index) => _wordList[index % _wordList.length];

class _RustApiFake implements RustLibApi {
  @override
  List<String> crateApiWalletMnemonicWordList() => _wordList;

  @override
  bool crateApiWalletValidateMnemonic({required String mnemonic}) {
    final count = mnemonic.trim().split(RegExp(r'\s+')).length;
    return count >= 12 && count <= 24 && count % 3 == 0;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

const _wordList = <String>[
  'abandon',
  'ability',
  'able',
  'about',
  'above',
  'cabbage',
  'cabin',
  'cable',
  'cactus',
  'cage',
  'cake',
  'call',
  'calm',
  'camera',
  'camp',
];
