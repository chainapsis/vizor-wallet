import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/theme/app_theme_host.dart';
import 'package:zcash_wallet/src/core/widgets/app_segmented_control.dart';
import '../../support/app_test_fonts.dart';

void main() {
  setUpAll(loadAppTestFonts);
  testWidgets(
    'tracking preserves selected label opacity with translucent unselected ink',
    (tester) async {
      final key = GlobalKey();
      Future<Uint8List> render(double? position) async {
        await tester.pumpWidget(
          MaterialApp(
            home: AppThemeHost(
              themeMode: ThemeMode.light,
              child: Center(
                child: RepaintBoundary(
                  key: key,
                  child: SizedBox(
                    width: 240,
                    height: 44,
                    child: AppSegmentedControl<int>(
                      segments: const [
                        AppSegment(value: 0, label: 'Selected'),
                        AppSegment(value: 1, label: 'Other'),
                      ],
                      selected: 0,
                      onChanged: (_) {},
                      height: 44,
                      position: position,
                      labelStyle: const TextStyle(
                        fontSize: 14,
                        decoration: TextDecoration.none,
                      ),
                      selectedForeground: Colors.black,
                      unselectedForeground: Colors.black.withValues(alpha: .5),
                      selectedBackground: Colors.white,
                      backgroundColor: Colors.white,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        return (await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 1);
          final bytes = (await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!.buffer.asUint8List();
          image.dispose();
          return bytes;
        }))!;
      }

      final reference = await render(null), tracking = await render(0);
      var delta = 0;
      // Compare only the selected segment; both paths must render its ink equally.
      for (var y = 0; y < 44; y++) {
        for (var x = 0; x < 120; x++) {
          for (var c = 0; c < 3; c++) {
            final i = (y * 240 + x) * 4 + c;
            delta += (reference[i] - tracking[i]).abs();
          }
        }
      }
      expect(delta / (44 * 120 * 3), lessThan(.5));
    },
  );
}
