@Tags(['mobile', 'figma-capture'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/figma_compare/figma_compare_configuration.dart';
import 'package:zcash_wallet/src/core/layout/app_form_factor.dart';
import 'figma_compare_capture_support.dart';

void main() {
  const output = String.fromEnvironment('NEARBY_SHARING_CAPTURE_DIR');
  if (output.isEmpty) return;
  for (final theme in [ThemeMode.light, ThemeMode.dark]) {
    runFigmaCompareCaptureTest(
      expectedFormFactor: AppFormFactor.mobile,
      defaultLogicalSize: const Size(393, 852),
      defaultPixelRatio: 2,
      overrideConfiguration: FigmaCompareConfiguration(
        scenarioId: 'mobile-nearby-sharing-settings',
        themeMode: theme,
        outputPath: '$output/${theme.name}.png',
        logicalSize: const Size(393, 852),
        pixelRatio: 2,
      ),
      beforeCapture: (tester) async {
        final target = find.byKey(
          const ValueKey('mobile_settings_nearby_sharing_row'),
        );
        await tester.scrollUntilVisible(target, 300);
        await Scrollable.ensureVisible(tester.element(target), alignment: 0.25);
        await tester.pumpAndSettle();
      },
    );
  }
}
