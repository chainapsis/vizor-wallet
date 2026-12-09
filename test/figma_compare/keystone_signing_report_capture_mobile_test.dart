@Tags(['mobile', 'figma-capture'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/layout/app_form_factor.dart';
import 'package:zcash_wallet/figma_compare/figma_compare_configuration.dart';
import 'package:zcash_wallet/src/features/home/widgets/mobile/shield/keystone_shield_morph.dart';
import 'figma_compare_capture_support.dart';

void main() {
  const output = String.fromEnvironment('KEYSTONE_QR_REPORT_DIR');
  if (output.isEmpty) return;
  for (final flow in [
    'send',
    'tex-one',
    'tex-two',
    'shield',
    'swap',
    'gift',
    'migration-prep',
    'migration-batch',
    'voting',
  ]) {
    for (final theme in [ThemeMode.dark, ThemeMode.light]) {
      runFigmaCompareCaptureTest(
        expectedFormFactor: AppFormFactor.mobile,
        defaultLogicalSize: const Size(393, 852),
        defaultPixelRatio: 3,
        overrideConfiguration: FigmaCompareConfiguration(
          scenarioId: flow == 'voting'
              ? 'mobile-voting-keystone-request'
              : 'qr-report-mobile-$flow',
          themeMode: theme,
          logicalSize: const Size(393, 852),
          pixelRatio: 3,
          outputPath: '$output/mobile/$flow-${theme.name}.png',
        ),
        beforeCapture: (tester) async {
          tester.view.padding = const FakeViewPadding(
            top: 59 * 3,
            bottom: 34 * 3,
          );
          tester.view.viewPadding = const FakeViewPadding(
            top: 59 * 3,
            bottom: 34 * 3,
          );
          addTearDown(tester.view.resetPadding);
          addTearDown(tester.view.resetViewPadding);
          await tester.pump();
          if (flow != 'shield') return;
          for (var i = 0; i < 8; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 20)),
            );
            await tester.pump(const Duration(milliseconds: 200));
          }
          await tester.pump(const Duration(seconds: 2));
          final anchor = tester.widget<KeystoneShieldAnchor>(
            find.byKey(const ValueKey('mobile_shield_keystone_qr')),
          );
          expect(anchor.morph.qrReady, isTrue);
        },
      );
    }
  }
}
