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

/// Post-quantum vault v2 pages (Vault at 1080×720), light and dark, into
/// build/post-quantum-captures/desktop. Run with
/// `--update-goldens --tags figma-capture --run-skipped`.
const _pages = [
  'pq-intro',
  'pq-about',
  'pq-vault',
  'pq-vault-phase',
  'pq-vault-empty',
  'pq-withdraw',
  'pq-deposit',
  'pq-before-move',
  'qv-review-shielded',
  'receive-desktop-quantum-safe',
  'receive-desktop-legacy',
  'receive-desktop-live-shielded',
  'desktop-home-quantum-safe',
  'pq-picker',
  'pq-deposit-notice-blocked',
  'qv-move-out',
];

void main() {
  final output =
      '${Directory.current.path}/build/post-quantum-captures/desktop';
  const viewport = Size(1080, 750);
  for (final (index, id) in _pages.indexed) {
    for (final theme in [ThemeMode.light, ThemeMode.dark]) {
      final number = '${index + 1}'.padLeft(2, '0');
      final size =
          id.startsWith('pq-vault') ||
              const {
                'pq-deposit',
                'pq-picker',
                'pq-deposit-notice-blocked',
                'pq-withdraw',
                'pq-before-move',
                'qv-review-shielded',
                'qv-move-out',
                'pq-deposited',
                'pq-withdrawn',
              }.contains(id)
          ? const Size(1080, 720)
          : viewport;
      runFigmaCompareCaptureTest(
        captureRootOverlay: const {
          'pq-picker',
          'pq-deposit-notice-blocked',
        }.contains(id),
        expectedFormFactor: AppFormFactor.desktop,
        defaultLogicalSize: viewport,
        defaultPixelRatio: 2,
        overrideConfiguration: FigmaCompareConfiguration(
          scenarioId: id,
          themeMode: theme,
          outputPath: autoUpdateGoldenFiles
              ? '$output/$number-$id-${theme.name}.png'
              : '',
          logicalSize: size,
          pixelRatio: 2,
        ),
        // The receive QR is rasterized off the test clock.
        beforeCapture: id != 'receive-desktop-quantum-safe'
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
