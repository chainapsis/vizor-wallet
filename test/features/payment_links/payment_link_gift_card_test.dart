import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/features/payment_links/widgets/payment_link_action.dart';
import 'package:zcash_wallet/src/features/payment_links/widgets/payment_link_card_flip.dart';
import 'package:zcash_wallet/src/features/payment_links/widgets/payment_link_card_selector.dart';
import 'package:zcash_wallet/src/features/payment_links/widgets/payment_link_card_selector_rail.dart';
import 'package:zcash_wallet/src/features/payment_links/widgets/payment_link_gift_card.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';

void main() {
  test('every registered design has its own bundled artwork', () async {
    expect(PaymentLinkCardArtwork.values, hasLength(15));
    expect(
      PaymentLinkCardArtwork.values.map((artwork) => artwork.assetPath).toSet(),
      hasLength(15),
    );
    final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
    expect(
      manifest.listAssets(),
      containsAll(PaymentLinkCardArtwork.values.map((a) => a.assetPath)),
    );
  });

  test('Christmas IDs remain readable independently of the picker order', () {
    const christmas = {
      'christmasRide': PaymentLinkCardArtwork.christmasRide,
      'goldenOrnament': PaymentLinkCardArtwork.goldenOrnament,
      'snowAngel': PaymentLinkCardArtwork.snowAngel,
    };
    for (final entry in christmas.entries) {
      expect(PaymentLinkCardArtwork.fromProtocolId(entry.key), entry.value);
    }
    const featured = PaymentLinkCardArtwork.featuredArtworks;
    if (featured.isNotEmpty) expect(featured, christmas.values);
    expect(PaymentLinkCardArtwork.selectableArtworks, [
      ...featured,
      ...PaymentLinkCardArtwork.values.where(
        (a) => !christmas.containsValue(a),
      ),
    ]);
  });

  test(
    'mixed groups shuffle all selectable designs without a featured prefix',
    () {
      const choices = PaymentLinkCardArtwork.selectableArtworks;
      final mixed = paymentLinkMixedArtworks(
        choices.length * 3,
        random: Random(7),
      );
      expect(mixed.take(choices.length), [...choices]..shuffle(Random(7)));
      for (var i = 0; i < mixed.length; i += choices.length) {
        expect(mixed.skip(i).take(choices.length), unorderedEquals(choices));
        if (i > 0) expect(mixed[i], isNot(mixed[i - 1]));
      }
    },
  );

  test('card artwork protocol ids round trip with a safe fallback', () {
    for (final artwork in PaymentLinkCardArtwork.values) {
      expect(
        PaymentLinkCardArtwork.fromProtocolId(artwork.protocolId),
        artwork,
      );
    }
    expect(
      PaymentLinkCardArtwork.fromProtocolId('future-artwork'),
      PaymentLinkCardArtwork.gift,
    );
    expect(
      PaymentLinkCardArtwork.fromProtocolId(null),
      PaymentLinkCardArtwork.gift,
    );
  });

  testWidgets('gift card renders the fixed Figma size and front states', (
    tester,
  ) async {
    await _pump(
      tester,
      const PaymentLinkGiftCard(artwork: PaymentLinkCardArtwork.chestLava),
    );

    expect(
      tester.getSize(find.byType(PaymentLinkGiftCard)),
      const Size(PaymentLinkGiftCard.width, PaymentLinkGiftCard.height),
    );
    expect(
      tester.getSize(find.byType(PaymentLinkGiftCard)),
      const Size(360, 225),
    );
    expect(
      find.descendant(
        of: find.byType(PaymentLinkGiftCard),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is DecoratedBox &&
              widget.decoration is BoxDecoration &&
              (widget.decoration as BoxDecoration).border != null,
        ),
      ),
      findsNothing,
    );
    expect(find.text('Enter amount'), findsOneWidget);
    expect(find.textContaining('Use max:'), findsNothing);

    await _pump(
      tester,
      const PaymentLinkGiftCard(
        artwork: PaymentLinkCardArtwork.chestLava,
        amountText: '4.45',
        maxAmountText: '142.23',
      ),
    );

    expect(find.text('Use max: 142.23'), findsOneWidget);
    expect(
      find.ancestor(
        of: find.text('Use max: 142.23'),
        matching: find.byType(PaymentLinkAction),
      ),
      findsNothing,
    );
    expect(find.text('4.45'), findsOneWidget);
    expect(find.text('ZEC'), findsOneWidget);

    await _pump(
      tester,
      const PaymentLinkGiftCard(
        artwork: PaymentLinkCardArtwork.chestLava,
        amountText: '4.45',
        supportingText: r'$150.25',
      ),
    );
    expect(tester.widget<Text>(find.text(r'$150.25')).style?.shadows, const [
      Shadow(color: Color(0x8C000000), offset: Offset(0, 1), blurRadius: 1),
    ]);

    final fade = tester.widget<DecoratedBox>(
      find.byKey(const ValueKey('payment_link_card_artwork_fade')),
    );
    final gradient = (fade.decoration as BoxDecoration).gradient;
    expect(gradient, isA<LinearGradient>());
    expect((gradient! as LinearGradient).colors, const [
      Color(0x00000000),
      Color(0xB3000000),
    ]);
    expect(gradient.stops, const [0.48024, 0.73518]);
  });

  testWidgets(
    'message editor keeps native text behavior, count, and delete action',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final semantics = tester.ensureSemantics();
      final controller = TextEditingController(text: 'Hi');
      final focusNode = FocusNode();
      final changes = <String>[];
      var cardActivations = 0;
      var deletionCount = 0;
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await _pump(
        tester,
        PaymentLinkGiftCard(
          artwork: PaymentLinkCardArtwork.gift,
          showBack: true,
          messageController: controller,
          messageFocusNode: focusNode,
          messageEditorKey: const ValueKey('test_payment_link_message_editor'),
          messageInputFormatters: [
            FilteringTextInputFormatter.deny(RegExp('!')),
          ],
          onMessageChanged: changes.add,
          onTap: () => cardActivations += 1,
          onDeleteMessage: () => deletionCount += 1,
        ),
      );

      final editor = find.byKey(
        const ValueKey('test_payment_link_message_editor'),
      );
      expect(editor, findsOneWidget);
      final field = tester.widget<TextField>(editor);
      expect(field.maxLines, greaterThan(1));
      expect(field.keyboardType, TextInputType.multiline);
      expect(field.cursorOpacityAnimates, isTrue);
      expect(field.cursorWidth, greaterThan(0));
      expect(field.decoration?.hintText, 'Start typing…');
      expect(
        find.descendant(
          of: find.byType(PaymentLinkGiftCard),
          matching: find.byType(RawScrollbar),
        ),
        findsNothing,
      );
      expect(
        tester
            .widget<MouseRegion>(
              find.byKey(
                const ValueKey('payment_link_message_input_mouse_region'),
              ),
            )
            .cursor,
        SystemMouseCursors.text,
      );
      expect(find.text('126/128'), findsOneWidget);

      final editorSemantics = find.semantics.byLabel(
        RegExp(r'^Gift card message(?:\n|$)'),
      );
      expect(editorSemantics, findsOne);
      expect(
        editorSemantics.evaluate().single.flagsCollection.isTextField,
        isTrue,
      );

      final cardRect = tester.getRect(find.byType(PaymentLinkGiftCard));
      expect(
        (tester.getCenter(editor).dy - cardRect.center.dy).abs(),
        lessThan(1),
      );
      await tester.tapAt(cardRect.topLeft + const Offset(12, 12));
      await tester.pump();
      expect(focusNode.hasFocus, isTrue);
      expect(tester.widget<TextField>(editor).decoration?.hintText, isNull);
      expect(cardActivations, 1);
      expect(
        find.byKey(const ValueKey('payment_link_message_focus_ring')),
        findsNothing,
      );
      expect(
        editorSemantics.evaluate().single.getSemanticsData().hasAction(
          SemanticsAction.setText,
        ),
        isTrue,
      );

      final overLimit = '${List.filled(140, 'x').join()}!';
      await tester.enterText(editor, overLimit);
      await tester.pump();

      expect(controller.text, List.filled(128, 'x').join());
      expect(changes.last, controller.text);
      expect(find.text('0/128'), findsOneWidget);
      expect(editorSemantics.evaluate().single.value, controller.text);

      controller.value = const TextEditingValue(
        text: 'Updated\nnote',
        selection: TextSelection.collapsed(offset: 12),
      );
      await tester.pump();

      expect(find.text('116/128'), findsOneWidget);
      expect(editorSemantics.evaluate().single.value, 'Updated\nnote');

      final editableRoot = tester.renderObject(
        find.descendant(of: editor, matching: find.byType(EditableText)),
      );
      final caretRect = _globalCaretRect(
        _findRenderEditable(editableRoot),
        controller.text.length,
      );
      expect(caretRect.width, greaterThan(0));
      expect(caretRect.height, greaterThan(0));
      expect(tester.getRect(editor).overlaps(caretRect), isTrue);

      controller.clear();
      focusNode.unfocus();
      await tester.pump();
      expect(
        tester.widget<TextField>(editor).decoration?.hintText,
        'Start typing…',
      );

      controller.text = '👨‍👩‍👧‍👦';
      await tester.pump();
      expect(find.text('127/128'), findsOneWidget);

      await tester.tap(find.bySemanticsLabel('Delete gift card message'));
      await tester.pump();
      expect(deletionCount, 1);
      expect(cardActivations, 1);
      debugDefaultTargetPlatformOverride = null;
      semantics.dispose();
    },
  );

  testWidgets('editor card shows its focus ring only for keyboard traversal', (
    tester,
  ) async {
    final controller = TextEditingController(text: '4.45');
    final focusNode = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);

    await _pump(
      tester,
      PaymentLinkGiftCard(
        artwork: PaymentLinkCardArtwork.chestCave,
        amountController: controller,
        amountFocusNode: focusNode,
      ),
    );

    final editor = find.byType(EditableText);
    await tester.tap(editor);
    await tester.pump();
    expect(focusNode.hasFocus, isTrue);
    expect(
      find.byKey(const ValueKey('payment_link_amount_focus_ring')),
      findsNothing,
    );

    focusNode.unfocus();
    await tester.pump();
    await tester.pump();
    expect(focusNode.hasFocus, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(focusNode.hasFocus, isTrue);
    expect(
      find.byKey(const ValueKey('payment_link_amount_focus_ring')),
      findsOneWidget,
    );
  });

  testWidgets('use max is an accessible action with Figma amount geometry', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final controller = TextEditingController(text: '4.45');
    final focusNode = FocusNode();
    var useMaxCount = 0;
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);
    await _pump(
      tester,
      PaymentLinkGiftCard(
        artwork: PaymentLinkCardArtwork.chestLava,
        amountController: controller,
        amountFocusNode: focusNode,
        amountEditorKey: const ValueKey('test_payment_link_amount_editor'),
        maxAmountText: '142.23',
        onUseMax: () => useMaxCount += 1,
      ),
    );

    final actionText = find.text('Use max: 142.23');
    final action = find.ancestor(
      of: actionText,
      matching: find.byType(PaymentLinkAction),
    );
    expect(action, findsOneWidget);
    final actionStyle = tester.widget<Text>(actionText).style!;
    expect(actionStyle.fontSize, AppTypography.labelLarge.fontSize);
    expect(actionStyle.height, AppTypography.labelLarge.height);

    final actionSemantics = find.semantics.byLabel('Use max: 142.23 ZEC');
    expect(actionSemantics, findsOne);
    expect(actionSemantics.evaluate().single.flagsCollection.isButton, isTrue);
    await tester.tap(actionText);
    expect(useMaxCount, 1);
    focusNode.requestFocus();
    await tester.pump();

    final currencyBox = find.byKey(
      const ValueKey('payment_link_amount_currency_box'),
    );
    final amountEditor = find.byKey(
      const ValueKey('test_payment_link_amount_editor'),
    );
    final amountEditorBox = find.byKey(
      const ValueKey('payment_link_amount_editor_box'),
    );
    expect(
      tester.getTopLeft(amountEditorBox).dy -
          tester.getBottomLeft(actionText).dy,
      AppSpacing.xs,
    );
    expect(tester.getSize(currencyBox).height, 40);
    expect(
      tester.getTopLeft(currencyBox).dx -
          tester.getTopRight(amountEditorBox).dx,
      moreOrLessEquals(AppSpacing.xxs, epsilon: 0.01),
    );

    final amountField = tester.widget<EditableText>(amountEditor);
    expect(amountField.cursorWidth, 2);
    expect(amountField.cursorHeight, 34);

    final currencyText = find.descendant(
      of: currencyBox,
      matching: find.text('ZEC'),
    );
    final amountRenderBox = _findRenderEditable(
      tester.renderObject(amountEditor),
    );
    final currencyRenderBox = tester.renderObject<RenderParagraph>(
      currencyText,
    );
    expect(
      tester.getSize(currencyBox).width,
      moreOrLessEquals(currencyRenderBox.size.width, epsilon: 0.01),
    );
    final amountTextBox = amountRenderBox
        .getBoxesForSelection(
          TextSelection(baseOffset: 0, extentOffset: controller.text.length),
        )
        .single;
    final currencyTextBox = currencyRenderBox
        .getBoxesForSelection(
          const TextSelection(baseOffset: 0, extentOffset: 3),
        )
        .single;
    final amountBottom = amountRenderBox.localToGlobal(
      Offset(0, amountTextBox.bottom),
    );
    final currencyBottom = currencyRenderBox.localToGlobal(
      Offset(0, currencyTextBox.bottom),
    );
    // Figma centers the 33 px amount and 30 px suffix line boxes inside the
    // same 40 px row, which places the suffix two physical pixels higher.
    expect(
      currencyBottom.dy,
      moreOrLessEquals(amountBottom.dy - 2, epsilon: 0.6),
    );
    final caretRect = _globalCaretRect(amountRenderBox, controller.text.length);
    final amountTextRight = amountRenderBox.localToGlobal(
      Offset(amountTextBox.right, 0),
    );
    expect(
      caretRect.left - amountTextRight.dx,
      moreOrLessEquals(AppSpacing.xxs, epsilon: 1.1),
    );
    final currencyRect = tester.getRect(currencyText);
    expect(
      currencyRect.left - caretRect.right,
      moreOrLessEquals(AppSpacing.xxs, epsilon: 1.1),
    );
    expect(
      tester.widget<Text>(currencyText).style!.color!.a,
      moreOrLessEquals(0.55, epsilon: 0.01),
    );
    semantics.dispose();
  });

  testWidgets('entered amount moves Max into the top-right compact button', (
    tester,
  ) async {
    final controller = TextEditingController(text: '4.45');
    final focusNode = FocusNode();
    var useMaxCount = 0;
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);

    await _pump(
      tester,
      PaymentLinkGiftCard(
        artwork: PaymentLinkCardArtwork.chestLava,
        amountController: controller,
        amountFocusNode: focusNode,
        maxAmountText: '142.23',
        onUseMax: () => useMaxCount += 1,
        showMaxButton: true,
      ),
    );

    expect(find.text('Use max: 142.23'), findsNothing);
    final maxButton = find.byKey(const ValueKey('payment_link_max_button'));
    expect(maxButton, findsOneWidget);
    final cardRect = tester.getRect(find.byType(PaymentLinkGiftCard));
    final maxRect = tester.getRect(maxButton);
    final maxButtonWidget = tester.widget<AppButton>(maxButton);
    expect(maxRect.top - cardRect.top, AppSpacing.sm);
    expect(cardRect.right - maxRect.right, AppSpacing.sm);
    expect(maxRect.height, 24);
    expect(
      maxButtonWidget.contentPadding,
      const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
    );

    await tester.tap(maxButton);
    expect(useMaxCount, 1);
  });

  test('message editor is back-only and amount editor stays front-only', () {
    final controller = TextEditingController();
    final focusNode = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);

    expect(
      () => PaymentLinkGiftCard(
        artwork: PaymentLinkCardArtwork.gift,
        messageController: controller,
        messageFocusNode: focusNode,
      ),
      throwsAssertionError,
    );
    expect(
      () => PaymentLinkGiftCard(
        artwork: PaymentLinkCardArtwork.gift,
        showBack: true,
        amountController: controller,
        amountFocusNode: focusNode,
      ),
      throwsAssertionError,
    );
  });

  testWidgets('gift card back renders character count and delete callback', (
    tester,
  ) async {
    var deletionCount = 0;
    await _pump(
      tester,
      PaymentLinkGiftCard(
        artwork: PaymentLinkCardArtwork.gift,
        showBack: true,
        message: 'Hi',
        onDeleteMessage: () => deletionCount += 1,
      ),
    );

    expect(find.text('Hi'), findsOneWidget);
    expect(find.text('126/128'), findsOneWidget);

    await tester.tap(find.bySemanticsLabel('Delete gift card message'));
    expect(deletionCount, 1);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(deletionCount, 3);
  });

  testWidgets('card activation keeps its nested delete action reachable', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    var cardActivations = 0;
    var deletionCount = 0;
    await _pump(
      tester,
      PaymentLinkGiftCard(
        artwork: PaymentLinkCardArtwork.gift,
        showBack: true,
        message: 'Hi',
        onTap: () => cardActivations += 1,
        onDeleteMessage: () => deletionCount += 1,
      ),
    );

    expect(find.bySemanticsLabel('Delete gift card message'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Delete gift card message'));
    expect(deletionCount, 1);
    expect(cardActivations, 0);
    semantics.dispose();
  });

  testWidgets('controlled card flip turns to the message and reverses', (
    tester,
  ) async {
    var showBack = false;
    late StateSetter update;
    await _pump(
      tester,
      StatefulBuilder(
        builder: (context, setState) {
          update = setState;
          return PaymentLinkCardFlip(
            showBack: showBack,
            front: const SizedBox(
              key: ValueKey('test_payment_link_front'),
              width: PaymentLinkGiftCard.width,
              height: PaymentLinkGiftCard.height,
            ),
            back: const SizedBox(
              key: ValueKey('test_payment_link_back'),
              width: PaymentLinkGiftCard.width,
              height: PaymentLinkGiftCard.height,
            ),
          );
        },
      ),
    );

    expect(
      find.byKey(const ValueKey('payment_link_flip_front')),
      findsOneWidget,
    );
    update(() => showBack = true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 190));
    final halfway = tester.widget<Transform>(
      find.byKey(const ValueKey('payment_link_flip_transform')),
    );
    expect(halfway.transform.storage.first.abs(), lessThan(0.99));

    update(() => showBack = false);
    await tester.pump();
    await tester.pump(PaymentLinkCardFlip.settleDuration);
    expect(
      find.byKey(const ValueKey('payment_link_flip_front')),
      findsOneWidget,
    );
  });

  testWidgets('reduced motion swaps card faces without scheduling a turn', (
    tester,
  ) async {
    var showBack = false;
    late StateSetter update;
    await _pump(
      tester,
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: StatefulBuilder(
          builder: (context, setState) {
            update = setState;
            return PaymentLinkCardFlip(
              showBack: showBack,
              front: const Text('Front face'),
              back: const Text('Back face'),
            );
          },
        ),
      ),
    );

    update(() => showBack = true);
    await tester.pump();
    expect(find.text('Back face'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('payment_link_flip_transform')),
      findsNothing,
    );
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('selector transitions from default to hover and selected', (
    tester,
  ) async {
    var selected = false;
    await _pump(
      tester,
      PaymentLinkCardSelector(
        artwork: PaymentLinkCardArtwork.knight,
        selected: false,
        onSelected: () => selected = true,
      ),
    );

    AnimatedOpacity artwork() => tester.widget<AnimatedOpacity>(
      find.byKey(const ValueKey('payment_link_card_artwork')),
    );

    expect(artwork().opacity, 0.5);
    expect(
      find.byKey(const ValueKey('payment_link_card_focus_ring')),
      findsNothing,
    );

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer();
    await mouse.moveTo(tester.getCenter(find.byType(PaymentLinkCardSelector)));
    await tester.pumpAndSettle();

    expect(artwork().opacity, 1);
    await tester.tap(find.byType(PaymentLinkCardSelector));
    expect(selected, isTrue);

    await _pump(
      tester,
      PaymentLinkCardSelector(
        artwork: PaymentLinkCardArtwork.knight,
        selected: true,
        onSelected: () {},
      ),
    );
    expect(
      find.byKey(const ValueKey('payment_link_card_focus_ring')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('payment_link_card_check')),
      findsOneWidget,
    );
  });

  testWidgets('custom card targets activate from desktop keyboards', (
    tester,
  ) async {
    var selectorActivations = 0;
    await _pump(
      tester,
      PaymentLinkCardSelector(
        artwork: PaymentLinkCardArtwork.knight,
        selected: false,
        onSelected: () => selectorActivations += 1,
      ),
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(selectorActivations, 2);

    var cardActivations = 0;
    await _pump(
      tester,
      PaymentLinkGiftCard(
        artwork: PaymentLinkCardArtwork.gift,
        onTap: () => cardActivations += 1,
      ),
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.numpadEnter);
    expect(cardActivations, 1);
  });

  testWidgets('selector rail exposes all designs and reports a selection', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    PaymentLinkCardArtwork? selected;
    await _pump(
      tester,
      PaymentLinkCardSelectorRail(
        artworks: PaymentLinkCardArtwork.values,
        selected: PaymentLinkCardArtwork.crystal,
        onSelected: (artwork) => selected = artwork,
      ),
    );

    final list = tester.widget<ListView>(
      find.byKey(const ValueKey('payment_link_card_selector_scroll')),
    );
    final rail = find.byKey(const ValueKey('payment_link_card_selector_rail'));
    expect(tester.getSize(rail), const Size(396, 50));
    expect(
      tester.getSize(find.byType(PaymentLinkCardSelector).first),
      const Size(64, 48),
    );
    expect(list.semanticChildCount, PaymentLinkCardArtwork.values.length);
    expect(
      list.childrenDelegate.estimatedChildCount,
      PaymentLinkCardArtwork.values.length,
    );
    expect(list.itemExtent, 72);
    expect(
      find.descendant(of: rail, matching: find.byType(RawScrollbar)),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('payment_link_card_selector_edge_fade')),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(const ValueKey('payment_link_card_selector_diamond')),
    );
    expect(selected, PaymentLinkCardArtwork.diamond);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('selector rail announces unique design indexes', (tester) async {
    final semantics = tester.ensureSemantics();
    await _pump(
      tester,
      PaymentLinkCardSelectorRail(
        artworks: PaymentLinkCardArtwork.values,
        selected: PaymentLinkCardArtwork.crystal,
        onSelected: (_) {},
      ),
    );

    List<int> announcedIndexes() {
      final indexes = <int>[];
      void visit(SemanticsNode node) {
        if (node.indexInParent != null) indexes.add(node.indexInParent!);
        node.visitChildren((child) {
          visit(child);
          return true;
        });
      }

      visit(
        tester.getSemantics(
          find.byKey(const ValueKey('payment_link_card_selector_rail')),
        ),
      );
      return indexes;
    }

    final announced = announcedIndexes();
    expect(announced, isNotEmpty);
    expect(announced.toSet().length, announced.length);
    expect(
      announced,
      everyElement(lessThan(PaymentLinkCardArtwork.values.length)),
    );

    // Reaching the end keeps the last designs accessible without wrapping
    // back to another copy of the first design.
    await tester.drag(
      find.byKey(const ValueKey('payment_link_card_selector_scroll')),
      Offset(-72.0 * PaymentLinkCardArtwork.values.length, 0),
    );
    await tester.pumpAndSettle();

    final afterDrag = announcedIndexes();
    expect(afterDrag, isNotEmpty);
    expect(afterDrag.toSet().length, afterDrag.length);
    expect(
      afterDrag,
      everyElement(lessThan(PaymentLinkCardArtwork.values.length)),
    );
    expect(afterDrag, everyElement(greaterThanOrEqualTo(0)));
    semantics.dispose();
  });

  testWidgets('selector rail recenters externally selected artwork', (
    tester,
  ) async {
    var selected = PaymentLinkCardArtwork.knight;
    late StateSetter update;
    await _pump(
      tester,
      StatefulBuilder(
        builder: (context, setState) {
          update = setState;
          return PaymentLinkCardSelectorRail(
            artworks: PaymentLinkCardArtwork.values,
            selected: selected,
            onSelected: (artwork) => setState(() => selected = artwork),
          );
        },
      ),
    );

    update(() => selected = PaymentLinkCardArtwork.gift);
    await tester.pumpAndSettle();

    final rail = find.byKey(const ValueKey('payment_link_card_selector_rail'));
    final selectedCard = find.byKey(
      const ValueKey('payment_link_card_selector_gift'),
    );
    expect(selectedCard, findsOneWidget);
    expect(
      tester.getCenter(selectedCard).dx,
      moreOrLessEquals(tester.getCenter(rail).dx, epsilon: 0.5),
    );
  });

  testWidgets('selector rail lays items out on the item gap', (tester) async {
    await _pump(
      tester,
      PaymentLinkCardSelectorRail(
        artworks: PaymentLinkCardArtwork.values,
        selected: PaymentLinkCardArtwork.knight,
        itemWidth: 80,
        itemHeight: 60,
        onSelected: (_) {},
      ),
    );

    final list = tester.widget<ListView>(
      find.byKey(const ValueKey('payment_link_card_selector_scroll')),
    );
    expect(list.itemExtent, 88);
  });

  testWidgets('selector rail accepts mouse dragging', (tester) async {
    await _pump(
      tester,
      PaymentLinkCardSelectorRail(
        artworks: PaymentLinkCardArtwork.values,
        selected: PaymentLinkCardArtwork.knight,
        onSelected: (_) {},
      ),
    );

    final list = tester.widget<ListView>(
      find.byKey(const ValueKey('payment_link_card_selector_scroll')),
    );
    final controller = list.controller!;
    final initialOffset = controller.offset;
    expect(initialOffset, 0);

    await tester.dragFrom(
      tester.getCenter(
        find.byKey(const ValueKey('payment_link_card_selector_rail')),
      ),
      const Offset(-140, 0),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();

    expect(controller.offset, greaterThan(initialOffset));
  });

  for (final size in [const Size(396, 50), const Size(375, 60)]) {
    testWidgets('selector rail stops at both ends at $size', (tester) async {
      final mobileSize = size.height == 60;
      await _pump(
        tester,
        SizedBox(
          width: size.width,
          child: PaymentLinkCardSelectorRail(
            artworks: PaymentLinkCardArtwork.values,
            selected: PaymentLinkCardArtwork.knight,
            itemWidth: mobileSize ? 80 : 64,
            itemHeight: size.height,
            onSelected: (_) {},
          ),
        ),
      );
      final rail = find.byKey(
        const ValueKey('payment_link_card_selector_rail'),
      );
      final scroll = find.byKey(
        const ValueKey('payment_link_card_selector_scroll'),
      );
      final controller = tester.widget<ListView>(scroll).controller!;
      expect(controller.offset, 0);
      expect(
        tester
            .getCenter(
              find.byKey(const ValueKey('payment_link_card_selector_knight')),
            )
            .dx,
        closeTo(tester.getCenter(rail).dx, 0.01),
      );
      await tester.drag(scroll, const Offset(-4000, 0));
      await tester.pumpAndSettle();
      final end = controller.offset;
      expect(end, controller.position.maxScrollExtent);
      expect(
        tester
            .getCenter(
              find.byKey(
                ValueKey(
                  'payment_link_card_selector_${PaymentLinkCardArtwork.values.last.name}',
                ),
              ),
            )
            .dx,
        closeTo(tester.getCenter(rail).dx, 0.01),
      );
      await tester.drag(scroll, const Offset(-500, 0));
      await tester.pumpAndSettle();
      expect(controller.offset, end);
      await tester.drag(scroll, const Offset(4000, 0));
      await tester.pumpAndSettle();
      expect(controller.offset, 0);
      await tester.drag(scroll, const Offset(500, 0));
      await tester.pumpAndSettle();
      expect(controller.offset, 0);
      expect(tester.takeException(), isNull);
    });
  }
}

Future<void> _pump(WidgetTester tester, Widget child) {
  return tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      builder: (_, appChild) =>
          AppTheme(data: AppThemeData.dark, child: appChild!),
      home: Scaffold(body: Center(child: child)),
    ),
  );
}

Rect _globalCaretRect(RenderEditable editable, int offset) {
  final caretLocal = editable.getLocalRectForCaret(
    TextPosition(offset: offset),
  );
  return editable.localToGlobal(caretLocal.topLeft) & caretLocal.size;
}

RenderEditable _findRenderEditable(RenderObject root) {
  if (root is RenderEditable) return root;
  RenderEditable? found;
  root.visitChildren((child) {
    found ??= _findRenderEditable(child);
  });
  return found!;
}
