@Tags(['figma-capture'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/layout/app_form_factor.dart';
import 'package:zcash_wallet/figma_compare/figma_compare_configuration.dart';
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
    'migration-immediate',
    'migration-private',
    'voting',
  ]) {
    for (final mode in ['normal', 'help', 'focus']) {
      final focus = mode == 'focus';
      final suffix = switch (mode) {
        'focus' => '-focus',
        'help' => '-help-open',
        _ => '',
      };
      final id = switch (flow) {
        'migration-immediate' =>
          'ironwood-migration-immediate-keystone-request',
        'migration-private' => 'ironwood-migration-private-keystone-request',
        'voting' =>
          focus
              ? 'desktop-voting-keystone-enlarged'
              : 'desktop-voting-keystone-request',
        _ => 'qr-report-desktop-$flow${focus ? '-focus' : ''}',
      };
      for (final theme in [ThemeMode.dark, ThemeMode.light]) {
        runFigmaCompareCaptureTest(
          expectedFormFactor: AppFormFactor.desktop,
          captureRootOverlay: true,
          defaultLogicalSize: const Size(1080, 720),
          defaultPixelRatio: 1,
          overrideConfiguration: FigmaCompareConfiguration(
            scenarioId: id,
            themeMode: theme,
            logicalSize: const Size(1080, 720),
            pixelRatio: 1,
            outputPath: '$output/desktop/$flow$suffix-${theme.name}.png',
          ),
          beforeCapture: (tester) async {
            if (flow == 'migration-private') {
              await tester.tap(find.text('Begin signing'));
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 400));
            }
            if (!focus) {
              if (flow == 'migration-private') {
                await tester.ensureVisible(
                  find.byKey(const ValueKey('keystone_qr_normal')),
                );
                await tester.pump();
              }
              if (mode == 'help') {
                final toggle = find.byKey(
                  ValueKey(
                    flow == 'voting'
                        ? 'voting_scan_help'
                        : 'keystone_scan_help_toggle',
                  ),
                );
                await tester.ensureVisible(toggle);
                await tester.tap(toggle);
                await tester.pump();
                expect(
                  find.byKey(const ValueKey('keystone_scan_help_details')),
                  findsOneWidget,
                );
              }
              return;
            }
            if (flow == 'voting') return;
            // Normal scenarios become focus screenshots through the real control.
            final button = find.byKey(const ValueKey('keystone_qr_enlarge'));
            await tester.ensureVisible(button);
            await tester.tap(button);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 400));
            expect(
              find.byKey(const ValueKey('keystone_qr_focus')),
              findsOneWidget,
            );
          },
        );
      }
    }
  }
}
