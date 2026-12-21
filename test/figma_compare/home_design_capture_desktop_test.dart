@Tags(['figma-capture'])
library;

import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/widgets/app_carousel.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/figma_compare/figma_compare_configuration.dart';
import 'package:zcash_wallet/src/core/layout/app_form_factor.dart';
import '../support/test_l10n.dart';
import 'figma_compare_capture_support.dart';

void main() {
  for (final id in [
    'desktop-home-nu7-design',
    'desktop-home-quantum-safe',
    'desktop-home-pq-empty-design',
    'desktop-home-recent-activity-design',
    'qv-home',
    'qv-home-backup',
  ]) {
    for (final theme in [ThemeMode.light, ThemeMode.dark]) {
      runFigmaCompareCaptureTest(
        expectedFormFactor: AppFormFactor.desktop,

        defaultLogicalSize: const Size(1080, 720),
        defaultPixelRatio: 2,
        beforeCapture: (tester) async {
          if (id.contains('-recent-activity-')) {
            expect(find.textContaining('Receiving'), findsOneWidget);
            expect(find.textContaining('Swapping'), findsOneWidget);
            final icons = tester.widgetList<AppIcon>(
              find.descendant(
                of: find.byKey(const ValueKey('home_desktop_activity_card')),
                matching: find.byType(AppIcon),
              ),
            );
            final colors =
                (theme == ThemeMode.light
                        ? AppThemeData.light
                        : AppThemeData.dark)
                    .colors;
            expect(
              icons
                  .singleWhere((icon) => icon.name == AppIcons.postQuantum)
                  .color,
              colors.icon.brandCrimson,
            );
            expect(
              icons
                  .singleWhere(
                    (icon) => icon.name == AppIcons.transparentBalance,
                  )
                  .color,
              colors.icon.muted,
            );
            expect(
              tester
                  .getSize(
                    find.byKey(
                      const ValueKey('home_desktop_activity_see_all_button'),
                    ),
                  )
                  .height,
              24,
            );
          }
          expect(
            find.byKey(const ValueKey('home_nu8_background')),
            id.contains('-nu7-') ? findsNothing : findsOneWidget,
          );
          final banner = find.byKey(const ValueKey('post_quantum_home_banner'));
          expect(
            banner,
            id.contains('-pq-empty-') || id.startsWith('qv-home')
                ? findsOneWidget
                : findsNothing,
          );
          if (id == 'qv-home-backup') {
            final carousel = find.byType(AppCarousel);
            expect(
              tester.widget<AppCarousel>(carousel).items.single.title,
              testL10n.homeSetupBackupTitle,
            );
            expect(
              tester.getBottomLeft(banner).dy,
              lessThanOrEqualTo(tester.getTopLeft(carousel).dy),
            );
          }
        },
        overrideConfiguration: FigmaCompareConfiguration(
          scenarioId: id,
          themeMode: theme,
          outputPath: autoUpdateGoldenFiles
              ? 'build/home-design-captures/$id-${theme.name}.png'
              : '',
          logicalSize: const Size(1080, 720),
          pixelRatio: 2,
        ),
      );
    }
  }
}
