@Tags(['figma-capture'])
library;

import 'dart:io';

import 'package:flutter/material.dart'
    show CircularProgressIndicator, ThemeMode;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/figma_compare/figma_compare_configuration.dart';
import 'package:zcash_wallet/src/core/layout/app_form_factor.dart';

import 'figma_compare_capture_support.dart';

/// Quantum vault v2 pages at 1280×800, light and dark, into
/// build/quantum-vault-captures. Run with
/// `--update-goldens --tags figma-capture --run-skipped`.
const _pages = [
  'qv-home',
  'qv-home-backup',
  'qv-home-backup-vault',
  'qv-settings',
  'qv-empty',
  'qv-vault',
  'qv-receive',
  'qv-move-in',
  'qv-before-move',
  'qv-review-shielded',
  'qv-review-transparent',
  'qv-review-all',
  'qv-progress',
  'qv-done',
  'qv-move-out',
  'desktop-home-quantum-safe',
  'desktop-home-quantum-safe-breakdown',
];

void main() {
  final output = '${Directory.current.path}/build/quantum-vault-captures';
  const viewport = Size(1280, 800);
  for (final (index, id) in _pages.indexed) {
    for (final theme in [ThemeMode.light, ThemeMode.dark]) {
      final number = '${index + 1}'.padLeft(2, '0');
      runFigmaCompareCaptureTest(
        expectedFormFactor: AppFormFactor.desktop,
        defaultLogicalSize: viewport,
        defaultPixelRatio: 2,
        overrideConfiguration: FigmaCompareConfiguration(
          scenarioId: id,
          themeMode: theme,
          outputPath: autoUpdateGoldenFiles
              ? '$output/$number-$id-${theme.name}.png'
              : '',
          logicalSize: viewport,
          pixelRatio: 2,
        ),
        // The receive QR is rasterized off the test clock.
        beforeCapture: id != 'qv-receive'
            ? null
            : (tester) async {
                for (var i = 0; i < 50; i++) {
                  await tester.runAsync(
                    () =>
                        Future<void>.delayed(const Duration(milliseconds: 20)),
                  );
                  await tester.pump();
                  if (find
                      .byType(CircularProgressIndicator)
                      .evaluate()
                      .isEmpty) {
                    break;
                  }
                }
                expect(find.byType(CircularProgressIndicator), findsNothing);
              },
      );
    }
  }
}
