import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/figma_compare/figma_compare_app.dart';
import 'package:zcash_wallet/figma_compare/figma_compare_scenarios.dart';
import 'package:zcash_wallet/src/core/layout/app_form_factor.dart';
import 'package:zcash_wallet/src/core/widgets/app_segmented_control.dart';
import 'package:zcash_wallet/src/features/receive/widgets/receive_address_widgets.dart';
import 'package:zcash_wallet/src/features/receive/widgets/transparent_receive_selector.dart';
import '../../support/app_test_fonts.dart';

void receiveLayoutContractTests() {
  setUpAll(loadAppTestFonts);
  const mobile = kAppFormFactor == AppFormFactor.mobile;
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(tester.takeException(), isNull);
  }

  for (final theme in [ThemeMode.light, ThemeMode.dark]) {
    testWidgets(
      '${theme.name} Receive preserves its slots across all NU8 receivers',
      (tester) async {
        String? copied;
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        });
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(SystemChannels.platform, null),
        );
        await tester.binding.setSurfaceSize(
          mobile ? const Size(393, 852) : const Size(1080, 720),
        );
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final captureKey = GlobalKey();
        final scenario = figmaCompareScenarios.firstWhere(
          (s) =>
              s.id ==
              (mobile
                  ? 'mobile-receive-subtype-transition'
                  : 'receive-desktop-subtype-transition'),
        );
        await tester.pumpWidget(
          FigmaCompareApp(
            scenario: scenario,
            themeMode: theme,
            captureBoundaryKey: captureKey,
          ),
        );
        await settle(tester);
        final tabs = tester.getRect(find.byType(ReceiveTabs));
        final details = tester.getRect(
          find.byKey(const ValueKey('receive_details_slot')),
        );
        Rect qr(ReceiveAddressType pool) => tester.getRect(
          find.byWidgetPredicate(
            (w) => w is ReceiveQrSurface && w.type == pool,
          ),
        );
        final pqQr = qr(ReceiveAddressType.transparent);
        final warmedImages = <bool, ui.Image>{};
        final publicSurfaces = find.byWidgetPredicate(
          (w) =>
              w is ReceiveQrSurface && w.type == ReceiveAddressType.transparent,
          skipOffstage: false,
        );
        expect(publicSurfaces, findsNWidgets(2));
        for (final element in publicSurfaces.evaluate()) {
          final surface = element.widget as ReceiveQrSurface;
          final raw = find.descendant(
            of: find.byWidget(surface, skipOffstage: false),
            matching: find.byType(RawImage, skipOffstage: false),
            skipOffstage: false,
          );
          expect(raw, findsOneWidget);
          warmedImages[surface.quantumSafe] = tester
              .widget<RawImage>(raw)
              .image!;
        }
        Future<List<int>> paddingPixel() async {
          final boundary =
              captureKey.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final point = boundary.globalToLocal(
            Offset(pqQr.left - 8, pqQr.center.dy),
          );
          return (await tester.runAsync(() async {
            final image = await boundary.toImage(pixelRatio: 1);
            final bytes = (await image.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            ))!.buffer.asUint8List();
            final offset =
                (point.dy.floor() * image.width + point.dx.floor()) * 4;
            final pixel = bytes.sublist(offset, offset + 4);
            image.dispose();
            return pixel;
          }))!;
        }

        final landing = find.byWidgetPredicate(
          (w) =>
              w is Text &&
              (w.semanticsLabel?.contains('lands in your post-quantum') ??
                  false),
        );
        final paragraph = tester.renderObject<RenderParagraph>(
          find.descendant(of: landing, matching: find.byType(RichText)),
        );
        final text = paragraph.text.toPlainText(includeSemanticsLabels: false);
        final start = text.indexOf('post');
        final end = text.indexOf('quantum') + 'quantum'.length;
        expect(start, isNonNegative);
        expect(
          text.substring(start, end).replaceAll('\u2060', ''),
          'post-quantum',
        );
        final boxes = paragraph.getBoxesForSelection(
          TextSelection(baseOffset: start, extentOffset: end),
        );
        expect(boxes.map((box) => box.top).toSet(), hasLength(1));
        final paddingBefore = await paddingPixel();
        final initialNameTop = tester
            .getTopLeft(find.text('Account Name').last)
            .dy;
        final control = tester.widget<AppSegmentedControl<ReceiveAddressType>>(
          find.byKey(const ValueKey('receive_address_type_tabs')),
        );
        expect(
          control.selectedBackground,
          theme == ThemeMode.dark
              ? const Color(0xFFF7F7F7)
              : const Color(0xFF2E3232),
        );
        expect(
          control.backgroundColor,
          theme == ThemeMode.dark
              ? const Color(0xFF1B1F1F)
              : const Color(0xFFFFFFFF),
        );
        tester
            .widget<TransparentReceiveSelector>(
              find.byType(TransparentReceiveSelector),
            )
            .onChanged(TransparentReceiveKind.legacy);
        await tester.pump();
        expect(
          tester.getTopLeft(find.text('Account Name').last).dy,
          initialNameTop,
        );
        expect(landing, findsOneWidget);
        final landingOpacity = find
            .ancestor(of: landing, matching: find.byType(Opacity))
            .first;
        expect(tester.widget<Opacity>(landingOpacity).opacity, 0);
        // A warmed public receiver changes without a blank QR/spinner frame.
        final visibleBitmap = find.descendant(
          of: find.byType(ReceiveQrSurface),
          matching: find.byType(RawImage),
        );
        expect(
          tester.widget<RawImage>(visibleBitmap).image,
          same(warmedImages[false]),
        );
        expect(find.byType(CircularProgressIndicator), findsNothing);
        final currentSurface = tester.widget<ReceiveQrSurface>(
          find.byType(ReceiveQrSurface),
        );
        expect(currentSurface.quantumSafe, isFalse);
        final line = tester.widget<ReceiveAddressLine>(
          find.byType(ReceiveAddressLine),
        );
        expect(line.address, currentSurface.address);
        await tester.tap(find.text('Copy address'));
        await tester.pump();
        expect(copied, currentSurface.address);
        await tester.pump(Duration(milliseconds: mobile ? 45 : 210));
        final selector = tester
            .widget<AppSegmentedControl<TransparentReceiveKind>>(
              find.byKey(const ValueKey('receive_transparent_kind_tabs')),
            );
        expect(selector.position, 0);
        final paddingDuring = await paddingPixel();
        for (var channel = 0; channel < 4; channel++) {
          expect(
            (paddingBefore[channel] - paddingDuring[channel]).abs(),
            lessThanOrEqualTo(1),
            reason:
                'The QR card body must stay opaque when its receiver changes.',
          );
        }
        await settle(tester);
        expect(
          tester.getTopLeft(find.text('Account Name').last).dy,
          greaterThan(initialNameTop),
        );
        expect(tester.getRect(find.byType(ReceiveTabs)), tabs);
        expect(
          tester.getRect(find.byKey(const ValueKey('receive_details_slot'))),
          details,
        );
        expect(qr(ReceiveAddressType.transparent), pqQr);
        for (final kind in [
          TransparentReceiveKind.quantumSafe,
          TransparentReceiveKind.legacy,
          TransparentReceiveKind.quantumSafe,
          TransparentReceiveKind.legacy,
        ]) {
          tester
              .widget<TransparentReceiveSelector>(
                find.byType(TransparentReceiveSelector),
              )
              .onChanged(kind);
          await tester.pump(const Duration(milliseconds: 16));
          final surface = tester.widget<ReceiveQrSurface>(
            find.byType(ReceiveQrSurface),
          );
          final bitmap = find.descendant(
            of: find.byType(ReceiveQrSurface),
            matching: find.byType(RawImage),
          );
          expect(
            surface.quantumSafe,
            kind == TransparentReceiveKind.quantumSafe,
          );
          expect(
            tester.widget<RawImage>(bitmap).image,
            same(warmedImages[surface.quantumSafe]),
          );
          expect(
            tester
                .widget<ReceiveAddressLine>(find.byType(ReceiveAddressLine))
                .address,
            surface.address,
          );
          expect(find.byType(CircularProgressIndicator), findsNothing);
        }
        await settle(tester);
        tester
            .widget<ReceiveTabs>(find.byType(ReceiveTabs))
            .onChanged(ReceiveAddressType.shielded);
        await settle(tester);
        expect(tester.getRect(find.byType(ReceiveTabs)), tabs);
        expect(
          tester.getRect(find.byKey(const ValueKey('receive_details_slot'))),
          details,
        );
        // Neither pager edge may paint beyond its fading/clipping envelope.
        final pager = tester.widget<PageView>(find.byType(PageView));
        final pagerRect = tester.getRect(find.byType(PageView));
        final boundary =
            captureKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        Future<List<int>> edgePixels() async =>
            (await tester.runAsync(() async {
              final image = await boundary.toImage(pixelRatio: 1);
              try {
                final bytes = (await image.toByteData(
                  format: ui.ImageByteFormat.rawRgba,
                ))!.buffer.asUint8List();
                final pixels = <int>[];
                for (final x in [pagerRect.left - 2, pagerRect.right + 2]) {
                  final p = boundary.globalToLocal(
                    Offset(x, pagerRect.center.dy),
                  );
                  final i = (p.dy.floor() * image.width + p.dx.floor()) * 4;
                  pixels.addAll(bytes.sublist(i, i + 4));
                }
                return pixels;
              } finally {
                image.dispose();
              }
            }))!;
        final outsideBefore = await edgePixels();
        tester
            .widget<ReceiveTabs>(find.byType(ReceiveTabs))
            .onChanged(ReceiveAddressType.transparent);
        await tester.pump();
        pager.controller!.jumpTo(
          pager.controller!.position.viewportDimension * .35,
        );
        await tester.pump();
        expect(await edgePixels(), outsideBefore);
        expect(
          find.ancestor(
            of: find.byType(ReceiveAddressLine),
            matching: find.byType(Opacity),
          ),
          findsNothing,
        );
        expect(
          tester
              .widget<ReceiveAddressLine>(find.byType(ReceiveAddressLine))
              .address,
          isNotEmpty,
        );
        pager.controller!.jumpTo(0);
        await settle(tester);
        final shieldedQr = qr(ReceiveAddressType.shielded);
        expect(shieldedQr.top, pqQr.top - (mobile ? 25 : 22.5));
        expect(shieldedQr.size, Size.square(mobile ? 248 : 200));
        final surface = tester.widget<ReceiveQrSurface>(
          find.byType(ReceiveQrSurface),
        );
        expect(surface.showFrame, isFalse);
        expect(
          surface.backgroundColor,
          theme == ThemeMode.dark
              ? const Color(0xFF232828)
              : const Color(0xFF2E3232),
        );
        await tester.pumpWidget(const SizedBox());
        for (final image in warmedImages.values) {
          expect(image.debugDisposed, isTrue);
        }
      },
    );
  }
}
