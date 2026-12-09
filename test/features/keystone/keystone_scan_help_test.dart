import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/keystone/widgets/keystone_scan_help.dart';

import '../../support/app_test_fonts.dart';

const _toggle = ValueKey('keystone_scan_help_toggle');
const _details = ValueKey('keystone_scan_help_details');
const _link = ValueKey('keystone_firmware_link');

Widget _app({
  bool visible = true,
  double width = 240,
  double scale = 1,
  List<String> urParts = const ['request-one'],
}) => MaterialApp(
  localizationsDelegates: appLocalizationsDelegates,
  builder: (context, child) => AppTheme(
    data: AppThemeData.dark,
    child: MediaQuery(
      data: MediaQuery.of(
        context,
      ).copyWith(textScaler: TextScaler.linear(scale)),
      child: child!,
    ),
  ),
  home: Center(
    child: SizedBox(
      width: width,
      child: KeystoneScanHelp(visible: visible, urParts: urParts),
    ),
  ),
);

void main() {
  setUpAll(loadAppTestFonts);

  testWidgets('starts collapsed and toggles help in the body', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(_app());

    expect(find.text('Scanning issues?'), findsOneWidget);
    expect(find.byKey(_details), findsNothing);
    expect(find.byType(OverlayPortal), findsNothing);
    final body = tester.getRect(find.byType(KeystoneScanHelp));
    final toggle = tester.getRect(find.byKey(_toggle));
    expect(toggle.left, body.left);
    expect(toggle.width, lessThan(body.width));
    expect(
      tester.getSemantics(find.byKey(_toggle)),
      matchesSemantics(
        isButton: true,
        hasEnabledState: true,
        isEnabled: true,
        hasExpandedState: true,
        isExpanded: false,
        hasTapAction: true,
        hasFocusAction: true,
        isFocusable: true,
        label: 'Scanning issues?',
      ),
    );

    await tester.tap(find.byKey(_toggle));
    await tester.pump();
    expect(find.byKey(_details), findsOneWidget);
    expect(find.byKey(_link), findsOneWidget);
    expect(
      tester.getSemantics(find.byKey(_toggle)).flagsCollection.isExpanded,
      Tristate.isTrue,
    );

    await tester.tap(find.byKey(_toggle));
    await tester.pump();
    expect(find.byKey(_details), findsNothing);
    expect(find.byKey(_link), findsNothing);
    semantics.dispose();
  });

  testWidgets('hides and resets when the request leaves the ready state', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    await tester.tap(find.byKey(_toggle));
    await tester.pump();
    await tester.pumpWidget(_app(visible: false));
    expect(find.text('Scanning issues?'), findsNothing);
    expect(find.byKey(_details), findsNothing);

    await tester.pumpWidget(_app());
    expect(find.byKey(_toggle), findsOneWidget);
    expect(find.byKey(_details), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('resets for new ready requests but preserves identical parts', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    await tester.tap(find.byKey(_toggle));
    await tester.pump();
    expect(find.byKey(_details), findsOneWidget);

    // Rebuilding the same request with a new list is not a new session.
    await tester.pumpWidget(_app(urParts: List.of(['request-one'])));
    expect(find.byKey(_details), findsOneWidget);

    // A round can replace its request without leaving the ready state.
    await tester.pumpWidget(_app(urParts: const ['request-two']));
    expect(find.byKey(_toggle), findsOneWidget);
    expect(find.byKey(_details), findsNothing);
    await tester.tap(find.byKey(_toggle));
    await tester.pump();
    expect(find.byKey(_details), findsOneWidget);
  });

  testWidgets('opens and closes from the keyboard', (tester) async {
    await tester.pumpWidget(_app());
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(find.byKey(_details), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(find.byKey(_details), findsNothing);
  });

  for (final keyboard in [false, true]) {
    testWidgets(
      'firmware link opens externally via ${keyboard ? 'keyboard' : 'tap'}',
      (tester) async {
        const channel = MethodChannel('plugins.flutter.io/url_launcher');
        final calls = <MethodCall>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          (call) async {
            if (call.method == 'launch') calls.add(call);
            return true;
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            channel,
            null,
          ),
        );
        await tester.pumpWidget(_app());
        if (keyboard) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
          await tester.sendKeyRepeatEvent(LogicalKeyboardKey.space);
          await tester.sendKeyRepeatEvent(LogicalKeyboardKey.space);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
        } else {
          await tester.tap(find.byKey(_toggle));
          await tester.pump();
          await tester.tap(find.byKey(_link));
        }
        await tester.pump();
        expect(calls, hasLength(1));
        expect(
          (calls.single.arguments as Map)['url'],
          'https://keyst.one/firmware',
        );
        expect((calls.single.arguments as Map)['useSafariVC'], isFalse);
      },
    );
  }

  testWidgets('expanded help wraps inside a narrow body at large text sizes', (
    tester,
  ) async {
    await tester.pumpWidget(_app(width: 180, scale: 2));
    await tester.tap(find.byKey(_toggle));
    await tester.pump();
    final body = tester.getRect(find.byType(KeystoneScanHelp));
    final details = tester.getRect(find.byKey(_details));
    final link = tester.getRect(find.byKey(_link));
    expect(body.contains(details.topLeft), isTrue);
    expect(body.right, greaterThanOrEqualTo(link.right));
    expect(body.left, lessThanOrEqualTo(link.left));
    expect(tester.takeException(), isNull);
  });
}
