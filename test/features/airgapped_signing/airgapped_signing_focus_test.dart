@Tags(['desktop'])
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/core/widgets/app_pane_modal_overlay.dart';
import 'package:zcash_wallet/src/features/airgapped_signing/widgets/airgapped_signing_modal.dart';

import '../../support/app_test_fonts.dart';
import '../../support/voting_qr_frames.dart';

const _enlarge = ValueKey('keystone_qr_enlarge');
const _help = ValueKey('keystone_scan_help_toggle');
const _details = ValueKey('keystone_scan_help_details');
const _focusedQr = ValueKey('keystone_qr_focus');

Future<FocusNode> _pump(
  WidgetTester tester, {
  VoidCallback? onDismiss,
  VoidCallback? onPrimary,
  List<String> urParts = votingQrFrames,
  double width = 1080,
}) async {
  tester.view.physicalSize = Size(width, 720);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      builder: (_, child) => AppTheme(data: AppThemeData.light, child: child!),
      home: Scaffold(
        body: Stack(
          children: [
            AppPaneModalOverlay(
              onDismiss: onDismiss ?? () {},
              child: AirgappedSigningModal(
                phase: AirgappedSigningModalPhase.ready,
                urParts: urParts,
                error: null,
                title: 'Confirm with Keystone',
                subtitle: 'Scan with your Keystone',
                instruction: 'After you scanned, click Get signature.',
                primaryLabel: 'Get signature',
                onPrimary: onPrimary ?? () {},
                secondaryLabel: 'Cancel',
                onSecondary: () {},
              ),
            ),
          ],
        ),
      ),
    ),
  );
  await tester.pump();
  return tester.widget<AppButton>(find.byKey(_enlarge)).focusNode!;
}

FocusNode _buttonFocus(WidgetTester tester, Key key) => Focus.of(
  tester.element(
    find
        .descendant(of: find.byKey(key), matching: find.byType(MouseRegion))
        .first,
  ),
);

double _ring(WidgetTester tester, Key key) => tester
    .widget<AnimatedOpacity>(
      find.descendant(
        of: find.byKey(key),
        matching: find.byType(AnimatedOpacity),
      ),
    )
    .opacity;

Future<void> _openClose(WidgetTester tester, {bool keyboard = false}) async {
  if (keyboard) {
    _buttonFocus(tester, _enlarge).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  } else {
    await tester.tap(find.byKey(_enlarge), kind: PointerDeviceKind.mouse);
  }
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  expect(find.byKey(_focusedQr), findsOneWidget);
  if (keyboard) {
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
  } else {
    await tester.tap(
      find.byKey(const ValueKey('keystone_qr_close_focus')),
      kind: PointerDeviceKind.mouse,
    );
  }
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  expect(find.byKey(_focusedQr), findsNothing);
}

Future<void> _tabTo(WidgetTester tester, Key key) async {
  for (var i = 0; i < 10; i++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    if (_buttonFocus(tester, key).hasPrimaryFocus) return;
  }
  fail('Could not reach $key with Tab');
}

void main() {
  setUpAll(loadAppTestFonts);
  for (final width in [1080.0, 640.0]) {
    testWidgets('new ready request collapses scan help at width $width', (
      tester,
    ) async {
      await _pump(tester, width: width);
      await tester.tap(find.byKey(_help));
      await tester.pump();
      expect(find.byKey(_details), findsOneWidget);

      await _pump(tester, width: width, urParts: List.of(votingQrFrames));
      expect(find.byKey(_details), findsOneWidget);

      await _pump(
        tester,
        width: width,
        urParts: const ['UR:BYTES/TEST-REQUEST-TWO'],
      );
      expect(find.byKey(_help), findsOneWidget);
      expect(find.byKey(_details), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('enlarged Close receives focus only after keyboard navigation', (
    tester,
  ) async {
    final enlargeFocus = await _pump(tester);
    await tester.tap(find.byKey(_enlarge), kind: PointerDeviceKind.mouse);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final close = find.byKey(const ValueKey('keystone_qr_close_focus'));
    final closeFocus = Focus.of(
      tester.element(
        find.descendant(of: close, matching: find.byType(MouseRegion)).first,
      ),
    );
    expect(closeFocus.hasFocus, isFalse);
    expect(enlargeFocus.hasFocus, isFalse);
    expect(
      tester
          .widget<AnimatedOpacity>(
            find.descendant(of: close, matching: find.byType(AnimatedOpacity)),
          )
          .opacity,
      0,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(closeFocus.hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(_focusedQr), findsNothing);
    expect(enlargeFocus.hasFocus, isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  for (final width in [1080.0, 640.0]) {
    testWidgets('mouse QR round trip leaves no button focus at $width', (
      tester,
    ) async {
      final focus = await _pump(tester, width: width);
      await _openClose(tester);
      expect(focus.hasFocus, isFalse);
      expect(_ring(tester, _enlarge), 0);
      for (final key in [LogicalKeyboardKey.enter, LogicalKeyboardKey.space]) {
        await tester.sendKeyEvent(key);
        await tester.pump();
        expect(find.byKey(_focusedQr), findsNothing);
      }
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('keyboard QR round trip restores Enlarge at $width', (
      tester,
    ) async {
      final focus = await _pump(tester, width: width);
      await _openClose(tester, keyboard: true);
      expect(focus.hasPrimaryFocus, isTrue);
      expect(_ring(tester, _enlarge), 1);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(_focusedQr), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpWidget(const SizedBox());
    });
  }

  for (final target in ['title', 'instruction', 'QR', 'help', 'primary']) {
    testWidgets(
      '$target pointer click clears restored keyboard action but preserves Escape',
      (tester) async {
        var dismisses = 0;
        var primaryCalls = 0;
        final focus = await _pump(
          tester,
          onDismiss: () => dismisses++,
          onPrimary: () => primaryCalls++,
        );
        await _openClose(tester, keyboard: true);
        expect(focus.hasPrimaryFocus, isTrue);
        final finder = switch (target) {
          'title' => find.text('Confirm with Keystone'),
          'instruction' => find.text('After you scanned, click Get signature.'),
          'QR' => find.byKey(const ValueKey('keystone_qr_normal')),
          'help' => find.byKey(_help),
          _ => find.byKey(const ValueKey('keystone_signing_primary_action')),
        };
        await tester.tap(finder, kind: PointerDeviceKind.mouse);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        expect(focus.hasFocus, isFalse);
        expect(_ring(tester, _enlarge), 0);
        expect(primaryCalls, target == 'primary' ? 1 : 0);
        if (target == 'help') expect(find.byKey(_details), findsOneWidget);
        for (final key in [
          LogicalKeyboardKey.enter,
          LogicalKeyboardKey.space,
        ]) {
          await tester.sendKeyEvent(key);
          await tester.pump();
          expect(find.byKey(_focusedQr), findsNothing);
          expect(primaryCalls, target == 'primary' ? 1 : 0);
          if (target == 'help') expect(find.byKey(_details), findsOneWidget);
        }
        expect(dismisses, 0);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        expect(dismisses, 1);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  testWidgets(
    'help and primary remain keyboard reachable after clearing focus',
    (tester) async {
      var calls = 0;
      final focus = await _pump(tester, onPrimary: () => calls++);
      await _openClose(tester, keyboard: true);
      await tester.tap(
        find.text('Confirm with Keystone'),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      expect(focus.hasFocus, isFalse);
      await _tabTo(tester, _help);
      expect(_ring(tester, _help), 1);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(find.byKey(_details), findsOneWidget);
      const primary = ValueKey('keystone_signing_primary_action');
      await _tabTo(tester, primary);
      expect(_ring(tester, primary), 1);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(calls, 1);
      expect(find.byKey(_focusedQr), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
