@Tags(['mobile', 'figma-capture'])
library;

import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart'
    show Tags, autoUpdateGoldenFiles;
import 'package:zcash_wallet/figma_compare/figma_compare_configuration.dart';
import 'package:zcash_wallet/src/core/layout/app_form_factor.dart';

import 'figma_compare_capture_support.dart';

void main() {
  const viewport = Size(393, 852);
  for (final id in [
    'pq-intro',
    'pq-about',
    'pq-vault',
    'pq-vault-phase',
    'pq-vault-empty',
    'pq-withdraw',
    'pq-deposit',
    'pq-before-move',
    'qv-review-shielded',
    'mobile-receive-quantum-safe',
    'mobile-receive-legacy',
    'mobile-receive-shielded',
    'mobile-home-quantum-safe',
    'pq-picker',
    'pq-deposit-notice-blocked',
    'qv-move-out',
    'pq-deposited',
    'pq-withdrawn',
  ]) {
    for (final theme in [ThemeMode.light, ThemeMode.dark]) {
      runFigmaCompareCaptureTest(
        captureRootOverlay: const {
          'pq-picker',
          'pq-deposit-notice-blocked',
        }.contains(id),
        expectedFormFactor: AppFormFactor.mobile,
        // Match the Vault reference's frame; retain device insets elsewhere.
        logicalSafeInsets:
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
            ? const EdgeInsets.only(top: 55, bottom: 24)
            : const EdgeInsets.only(top: 59, bottom: 34),
        defaultLogicalSize: viewport,
        defaultPixelRatio: 3,
        overrideConfiguration: FigmaCompareConfiguration(
          scenarioId: id,
          themeMode: theme,
          outputPath: autoUpdateGoldenFiles
              ? 'build/post-quantum-captures/mobile/$id-${theme.name}.png'
              : '',
          logicalSize: viewport,
          pixelRatio: 3,
        ),
      );
    }
  }
}
