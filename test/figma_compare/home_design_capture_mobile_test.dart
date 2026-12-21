@Tags(['mobile', 'figma-capture'])
library;

import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/figma_compare/figma_compare_configuration.dart';
import 'package:zcash_wallet/src/core/layout/app_form_factor.dart';
import 'figma_compare_capture_support.dart';

void main() {
  for (final id in [
    'mobile-home-nu7-design',
    'mobile-home-quantum-safe',
    'mobile-home-pq-empty-design',
    'mobile-home-recent-activity-design',
  ]) {
    for (final theme in [ThemeMode.light, ThemeMode.dark]) {
      runFigmaCompareCaptureTest(
        expectedFormFactor: AppFormFactor.mobile,
        logicalSafeInsets: const EdgeInsets.only(top: 55, bottom: 24),
        defaultLogicalSize: const Size(393, 852),
        defaultPixelRatio: 2,
        beforeCapture: (tester) async {
          if (id.contains('-recent-activity-')) {
            expect(find.textContaining('Receiving'), findsOneWidget);
            expect(find.textContaining('Swapping'), findsOneWidget);
            expect(find.text('Post-quantum'), findsOneWidget);
          }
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
          outputPath: autoUpdateGoldenFiles
              ? 'build/home-design-captures/$id-${theme.name}.png'
              : '',
          logicalSize: const Size(393, 852),
          pixelRatio: 2,
        ),
      );
    }
  }
}
