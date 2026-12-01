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
import 'package:zcash_wallet/src/features/keystone/widgets/keystone_signing_modal.dart';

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
              child: KeystoneSigningModal(
                phase: KeystoneSigningModalPhase.ready,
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

Future<void> _openClose(WidgetTester tester, {bool keyboard = false}) async {
  if (keyboard) {
    tester.widget<AppButton>(find.byKey(_enlarge)).focusNode!.requestFocus();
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
    expect(enlargeFocus.hasFocus, isTrue);
    await tester.pumpWidget(const SizedBox());
  });
  for (final target in ['title', 'instruction', 'QR']) {
    testWidgets(
      '$target click clears restored button focus and preserves Escape',
      (tester) async {
        var dismissed = 0;
        final focus = await _pump(tester, onDismiss: () => dismissed++);
        await _openClose(tester);
        expect(focus.hasFocus, isTrue);
        final finder = switch (target) {
          'title' => find.text('Confirm with Keystone'),
          'instruction' => find.text('After you scanned, click Get signature.'),
          _ => find.byKey(const ValueKey('keystone_qr_normal')),
        };
        await tester.tap(finder, kind: PointerDeviceKind.mouse);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        expect(focus.hasFocus, isFalse);
        final ring = find.descendant(
          of: find.byKey(_enlarge),
          matching: find.byType(AnimatedOpacity),
        );
        expect(tester.widget<AnimatedOpacity>(ring).opacity, 0);
        expect(dismissed, 0);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        expect(dismissed, 1);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  testWidgets(
    'clicking help transfers keyboard activation away from Enlarge QR',
    (tester) async {
      final focus = await _pump(tester);
      await _openClose(tester);
      await tester.tap(find.byKey(_help), kind: PointerDeviceKind.mouse);
      await tester.pump();
      expect(focus.hasFocus, isFalse);
      expect(find.byKey(_details), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(find.byKey(_details), findsNothing);
      expect(find.byKey(_focusedQr), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('clicking Get signature also changes its keyboard target', (
    tester,
  ) async {
    var calls = 0;
    final focus = await _pump(tester, onPrimary: () => calls++);
    await _openClose(tester);
    await tester.tap(
      find.byKey(const ValueKey('keystone_signing_primary_action')),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    expect(focus.hasFocus, isFalse);
    expect(calls, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(calls, 2);
    expect(find.byKey(_focusedQr), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('keyboard close restores Enlarge QR and help remains reachable', (
    tester,
  ) async {
    final focus = await _pump(tester);
    await _openClose(tester, keyboard: true);
    expect(focus.hasFocus, isTrue);
    // Reading-order traversal follows the two-column geometry rather than
    // widget insertion order. Verify reachability without pinning that order.
    var reachedHelp = false;
    for (var i = 0; i < 8; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      final context = FocusManager.instance.primaryFocus!.context!;
      expect(
        context.findAncestorWidgetOfExactType<AppPaneModalOverlay>(),
        isNotNull,
      );
      if (context.findAncestorWidgetOfExactType<AppButton>()?.key == _help) {
        reachedHelp = true;
        break;
      }
    }
    expect(reachedHelp, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(find.byKey(_details), findsOneWidget);
    expect(find.byKey(_focusedQr), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Tab remains in the modal after clearing button focus', (
    tester,
  ) async {
    final focus = await _pump(tester);
    await _openClose(tester);
    await tester.tap(
      find.text('Confirm with Keystone'),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    expect(focus.hasFocus, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    final context = FocusManager.instance.primaryFocus!.context!;
    expect(
      context.findAncestorWidgetOfExactType<AppPaneModalOverlay>(),
      isNotNull,
    );
    expect(context.findAncestorWidgetOfExactType<AppButton>(), isNotNull);
    await tester.pumpWidget(const SizedBox());
  });
}
