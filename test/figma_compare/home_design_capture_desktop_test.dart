@Tags(['figma-capture'])
library;

import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/figma_compare/figma_compare_configuration.dart';
import 'package:zcash_wallet/src/core/layout/app_form_factor.dart';
import 'figma_compare_capture_support.dart';

void main() {
  for (final id in [
    'desktop-home-nu7-design',
    'desktop-home-quantum-safe',
    'desktop-home-pq-empty-design',
  ]) {
    for (final theme in [ThemeMode.light, ThemeMode.dark]) {
      runFigmaCompareCaptureTest(
        expectedFormFactor: AppFormFactor.desktop,

        defaultLogicalSize: const Size(1080, 720),
        defaultPixelRatio: 2,
        beforeCapture: (tester) async {
          expect(
            find.byKey(const ValueKey('home_nu8_background')),
            id.contains('-nu7-') ? findsNothing : findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('post_quantum_home_banner')),
            id.contains('-pq-empty-') ? findsOneWidget : findsNothing,
          );
        },
        overrideConfiguration: FigmaCompareConfiguration(
          scenarioId: id,
          themeMode: theme,
          outputPath: 'build/home-design-captures/$id-${theme.name}.png',
          logicalSize: const Size(1080, 720),
          pixelRatio: 2,
        ),
      );
    }
  }
}
