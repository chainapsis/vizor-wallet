import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/figma_compare/figma_compare_app.dart';
import 'package:zcash_wallet/figma_compare/figma_compare_scenarios.dart';
import 'package:zcash_wallet/src/core/layout/app_form_factor.dart';
import 'package:zcash_wallet/src/features/receive/widgets/receive_address_widgets.dart';
import 'package:zxing2/qrcode.dart' as zxing;

import '../../support/app_test_fonts.dart';

/// Decode pixels from the production Receive screen with an independent reader.
/// Set VIZOR_PQ_QR_CAPTURE_DIR to also save the same full-screen PNG evidence.
void postQuantumQrDecodeTests() {
  const mobile = kAppFormFactor == AppFormFactor.mobile;
  const logicalSize = mobile ? Size(393, 852) : Size(1080, 720);
  final lane = mobile ? 'mobile' : 'desktop';
  setUpAll(loadAppTestFonts);

  for (final theme in [ThemeMode.light, ThemeMode.dark]) {
    testWidgets('$lane ${theme.name} Post-quantum QR decodes on screen', (
      tester,
    ) async {
      final oldPlatform = debugDefaultTargetPlatformOverride;
      final oldShadows = debugDisableShadows;
      debugDefaultTargetPlatformOverride = mobile
          ? TargetPlatform.iOS
          : TargetPlatform.macOS;
      debugDisableShadows = false;
      try {
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          tester.view.resetPadding();
          tester.view.resetViewPadding();
        });
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = logicalSize;
        if (mobile) {
          tester.view.padding = const FakeViewPadding(top: 55, bottom: 24);
          tester.view.viewPadding = const FakeViewPadding(top: 55, bottom: 24);
        }
        final boundaryKey = GlobalKey();
        await tester.pumpWidget(
          FigmaCompareApp(
            scenario: findFigmaCompareScenario(
              mobile
                  ? 'mobile-receive-quantum-safe'
                  : 'receive-desktop-quantum-safe',
            )!,
            themeMode: theme,
            captureBoundaryKey: boundaryKey,
          ),
        );
        final surfaceFinder = find.byType(ReceiveQrSurface);
        final bitmap = find.descendant(
          of: surfaceFinder,
          matching: find.byType(RawImage),
        );
        for (var i = 0; i < 100; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 20));
          if (bitmap.evaluate().isNotEmpty) break;
        }
        expect(bitmap, findsOneWidget);
        expect(tester.takeException(), isNull);
        final surface = tester.widget<ReceiveQrSurface>(surfaceFinder);
        expect(surface.quantumSafe, isTrue);
        expect(surface.scanOptimized, isFalse);
        final boundary =
            boundaryKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        // Include the actual card padding as the quiet zone; add no synthetic one.
        final rect = tester
            .getRect(surfaceFinder)
            .inflate(16)
            .shift(-boundary.localToGlobal(Offset.zero));
        for (final ratio in [1.0, 2.0]) {
          final source = (await tester.runAsync(() async {
            final image = await boundary.toImage(pixelRatio: ratio);
            try {
              final rgba = (await image.toByteData(
                format: ui.ImageByteFormat.rawRgba,
              ))!.buffer.asUint8List();
              final argb = Int32List(image.width * image.height);
              for (var p = 0; p < argb.length; p++) {
                final i = p * 4;
                argb[p] =
                    (rgba[i + 3] << 24) |
                    (rgba[i] << 16) |
                    (rgba[i + 1] << 8) |
                    rgba[i + 2];
              }
              final output = Platform.environment['VIZOR_PQ_QR_CAPTURE_DIR'];
              if (output != null && ratio == 2) {
                final file = File('$output/$lane-${theme.name}.png');
                file.parent.createSync(recursive: true);
                file.writeAsBytesSync(
                  (await image.toByteData(
                    format: ui.ImageByteFormat.png,
                  ))!.buffer.asUint8List(),
                );
              }
              return zxing.RGBLuminanceSource(
                image.width,
                image.height,
                argb,
              ).crop(
                (rect.left * ratio).round(),
                (rect.top * ratio).round(),
                (rect.width * ratio).round(),
                (rect.height * ratio).round(),
              );
            } finally {
              image.dispose();
            }
          }))!;
          // The dark design is a light-on-dark QR; use inverted-polarity reading.
          final readable = theme == ThemeMode.dark ? source.invert() : source;
          final result = zxing.QRCodeReader().decode(
            zxing.BinaryBitmap(zxing.HybridBinarizer(readable)),
          );
          expect(result.text, surface.address);
          debugPrint('$lane ${theme.name} ${ratio}x: decoded ${result.text}');
        }
        await tester.pumpWidget(const SizedBox());
      } finally {
        // Flutter checks debug flags before addTearDown callbacks run.
        debugDefaultTargetPlatformOverride = oldPlatform;
        debugDisableShadows = oldShadows;
      }
    });
  }
}
