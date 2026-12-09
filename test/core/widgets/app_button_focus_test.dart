import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';

Widget _app(Widget child) => MaterialApp(
  localizationsDelegates: appLocalizationsDelegates,
  builder: (_, child) => AppTheme(data: AppThemeData.light, child: child!),
  home: Scaffold(body: Center(child: child)),
);

FocusNode _node(WidgetTester tester, String key) => Focus.of(
  tester.element(
    find
        .descendant(
          of: find.byKey(ValueKey(key)),
          matching: find.byType(MouseRegion),
        )
        .first,
  ),
);

void main() {
  for (final external in [false, true]) {
    testWidgets(
      'pointer activation preserves existing keyboard focus (external: $external)',
      (tester) async {
        final first = FocusNode();
        final second = FocusNode();
        addTearDown(first.dispose);
        addTearDown(second.dispose);
        var firstCalls = 0;
        var secondCalls = 0;
        await tester.pumpWidget(
          _app(
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                AppButton(
                  key: const ValueKey('first'),
                  focusNode: external ? first : null,
                  onPressed: () => firstCalls++,
                  child: const Text('First'),
                ),
                AppButton(
                  key: const ValueKey('second'),
                  focusNode: external ? second : null,
                  onPressed: () => secondCalls++,
                  child: const Text('Second'),
                ),
              ],
            ),
          ),
        );
        final firstNode = _node(tester, 'first');
        final secondNode = _node(tester, 'second');
        firstNode.requestFocus();
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey('second')),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        expect(firstNode.hasFocus, isTrue);
        expect(secondNode.hasFocus, isFalse);
        expect(secondCalls, 1);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(firstCalls, 1);
        expect(secondCalls, 1);
      },
    );
  }

  for (final variant in AppButtonVariant.values) {
    testWidgets('$variant mouse click has no ring but Tab focus does', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          AppButton(
            key: const ValueKey('button'),
            variant: variant,
            onPressed: () {},
            child: const Text('Action'),
          ),
        ),
      );
      double ring() => tester
          .widget<AnimatedOpacity>(
            find.descendant(
              of: find.byKey(const ValueKey('button')),
              matching: find.byType(AnimatedOpacity),
            ),
          )
          .opacity;
      await tester.tap(
        find.byKey(const ValueKey('button')),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(_node(tester, 'button').hasFocus, isFalse);
      expect(ring(), 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(_node(tester, 'button').hasPrimaryFocus, isTrue);
      expect(ring(), 1);
    });
  }

  testWidgets('disabled and cancelled pointer activations do not steal focus', (
    tester,
  ) async {
    var calls = 0;
    await tester.pumpWidget(
      _app(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AppButton(
              key: const ValueKey('first'),
              onPressed: () {},
              child: const Text('First'),
            ),
            const AppButton(
              key: ValueKey('disabled'),
              onPressed: null,
              child: Text('Disabled'),
            ),
            AppButton(
              key: const ValueKey('cancelled'),
              onPressed: () => calls++,
              child: const Text('Cancelled'),
            ),
          ],
        ),
      ),
    );
    final first = _node(tester, 'first')..requestFocus();
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey('disabled')),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    expect(first.hasFocus, isTrue);
    final pointer = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('cancelled'))),
      kind: PointerDeviceKind.mouse,
    );
    await pointer.cancel();
    await tester.pump();
    expect(calls, 0);
    expect(first.hasFocus, isTrue);
  });

  testWidgets('a dialog opened by the callback keeps keyboard focus', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (context) => AppButton(
            key: const ValueKey('opener'),
            child: const Text('Open'),
            onPressed: () => showDialog<void>(
              context: context,
              builder: (_) => Dialog(
                child: AppButton(
                  key: const ValueKey('dialog-button'),
                  autofocus: true,
                  onPressed: () {},
                  child: const Text('Dialog action'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(
      find.byKey(const ValueKey('opener')),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(Dialog), findsOneWidget);
    expect(_node(tester, 'opener').hasPrimaryFocus, isFalse);
    expect(_node(tester, 'dialog-button').hasPrimaryFocus, isTrue);
  });
}
