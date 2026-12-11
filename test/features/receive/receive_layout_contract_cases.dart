import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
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

        final paddingBefore = await paddingPixel();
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
        await tester.pump(Duration(milliseconds: mobile ? 45 : 210));
        final selector = tester
            .widget<AppSegmentedControl<TransparentReceiveKind>>(
              find.byKey(const ValueKey('receive_transparent_kind_tabs')),
            );
        expect(selector.position, greaterThan(0));
        expect(selector.position, lessThan(1));
        final paddingDuring = await paddingPixel();
        for (var channel = 0; channel < 4; channel++) {
          expect(
            (paddingBefore[channel] - paddingDuring[channel]).abs(),
            lessThanOrEqualTo(1),
            reason:
                'The QR card body must stay opaque while its tabs crossfade.',
          );
        }
        await settle(tester);
        expect(tester.getRect(find.byType(ReceiveTabs)), tabs);
        expect(
          tester.getRect(find.byKey(const ValueKey('receive_details_slot'))),
          details,
        );
        expect(qr(ReceiveAddressType.transparent), pqQr);
        tester
            .widget<ReceiveTabs>(find.byType(ReceiveTabs))
            .onChanged(ReceiveAddressType.shielded);
        await settle(tester);
        expect(tester.getRect(find.byType(ReceiveTabs)), tabs);
        expect(
          tester.getRect(find.byKey(const ValueKey('receive_details_slot'))),
          details,
        );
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
      },
    );
  }
}
