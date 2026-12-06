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
}
