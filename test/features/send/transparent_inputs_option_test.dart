import 'dart:ui' show CheckedState, SemanticsAction, Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/send/widgets/transparent_inputs_option.dart';

import '../../figma_compare/figma_compare_font_loader.dart';
import '../../support/test_l10n.dart';

Widget _app(Widget child, {double textScale = 1}) => MaterialApp(
  localizationsDelegates: appLocalizationsDelegates,
  home: AppTheme(
    data: AppThemeData.dark,
    child: Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(textScale)),
        child: Scaffold(
          body: Center(child: SizedBox(width: 280, child: child)),
        ),
      ),
    ),
  ),
);

void main() {
  testWidgets('keyboard, pointer and semantics share one enabled checkbox', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      var value = false;
      var enabled = true;
      var changes = 0;
      late StateSetter rebuild;
      await tester.pumpWidget(
        _app(
          StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return TransparentInputsOption(
                value: value,
                onChanged: enabled
                    ? (next) => setState(() {
                        value = next;
                        changes++;
                      })
                    : null,
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      final target = find.byKey(
        const ValueKey('send_transparent_inputs_checkbox'),
      );
      expect(tester.getSemantics(target).flagsCollection.isButton, isTrue);
      expect(
        tester.getSemantics(target).label,
        testL10n.sendTransparentInputsRequired,
      );
      expect(find.text(testL10n.sendTransparentInputsHint), findsOneWidget);
      expect(
        tester.getSemantics(target).hint,
        testL10n.sendTransparentInputsHint,
      );
      expect(
        tester.getSemantics(target).flagsCollection.isChecked,
        CheckedState.isFalse,
      );

      final mark = find.byKey(const ValueKey('send_transparent_inputs_mark'));
      final markSize = tester.getSize(mark);
      final hint = find.text(testL10n.sendTransparentInputsHint);
      final hintRect = tester.getRect(hint);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(tester.getSize(mark), markSize);
      expect(
        tester.getSemantics(target).flagsCollection.isFocused,
        Tristate.isTrue,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pumpAndSettle();
      expect(changes, 1);
      expect(
        tester.getSemantics(target).flagsCollection.isChecked,
        CheckedState.isTrue,
      );
      expect(
        tester.getSemantics(target).hint,
        testL10n.sendTransparentInputsHint,
      );
      expect(hint, findsOneWidget);
      expect(tester.getRect(hint), hintRect);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(changes, 2);
      expect(value, isFalse);
      await tester.tap(find.text(testL10n.sendTransparentInputsHint));
      await tester.pumpAndSettle();
      expect(changes, 3);
      final node = tester.getSemantics(target);
      node.owner!.performAction(node.id, SemanticsAction.tap);
      await tester.pumpAndSettle();
      expect(changes, 4);
      expect(value, isFalse);

      rebuild(() => enabled = false);
      await tester.pumpAndSettle();
      final disabled = tester.getSemantics(target);
      expect(disabled.flagsCollection.isButton, isTrue);
      expect(disabled.flagsCollection.isEnabled, Tristate.isFalse);
      expect(
        disabled.getSemanticsData().hasAction(SemanticsAction.tap),
        isFalse,
      );
      await tester.tap(target);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pumpAndSettle();
      expect(changes, 4);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('long English copy grows at large text without truncation', (
    tester,
  ) async {
    await tester.runAsync(loadFigmaCompareFonts);
    await tester.binding.setSurfaceSize(const Size(320, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _app(
        TransparentInputsOption(value: true, onChanged: (_) {}),
        textScale: 1.8,
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final label = find.text(testL10n.sendTransparentInputsRequired);
    final description = find.text(testL10n.sendTransparentInputsHint);
    expect(description, findsOneWidget);
    expect(tester.getTopLeft(description).dx, tester.getTopLeft(label).dx);
    expect(
      tester.getTopLeft(description).dy,
      greaterThan(tester.getBottomLeft(label).dy),
    );
    expect(tester.widget<Text>(description).maxLines, isNull);
    expect(
      tester.widget<Text>(description).overflow,
      isNot(TextOverflow.ellipsis),
    );
  });
}
