@Tags(['mobile'])
library;

import 'package:flutter/material.dart' show MaterialApp, ThemeMode;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/config/network_config.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/features/activity/activity_row_mapper.dart';
import 'package:zcash_wallet/src/features/activity/models/activity_row_data.dart';
import 'package:zcash_wallet/src/features/activity/widgets/activity_feed.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';

import '../../support/app_test_fonts.dart';

void main() {
  setUpAll(loadAppTestFonts);

  testWidgets(
    'vault directions stay readable in narrow Home and Activity rows',
    (tester) async {
      const title = 'Withdrawn from vault';
      const direction = 'Post-quantum → Transparent';
      for (final width in [358.0, 328.0]) {
        for (final homeStyle in [false, true]) {
          await tester.pumpWidget(
            MaterialApp(
              localizationsDelegates: appLocalizationsDelegates,
              home: AppTheme(
                data: AppThemeData.light,
                child: Center(
                  child: SizedBox(
                    width: width,
                    child: ActivityFeedRow(
                      homeStyle: homeStyle,
                      row: _row(
                        title: title,
                        subtitle: direction,
                        leadingIconName: AppIcons.postQuantum,
                        labelMaxLines: 2,
                        amountText: '1.99947 TAZ',
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          for (final label in [title, direction]) {
            final paragraph = tester.renderObject<RenderParagraph>(
              find.text(label),
            );
            expect(
              paragraph.didExceedMaxLines,
              isFalse,
              reason: '$width, home=$homeStyle, $label',
            );
          }
        }
      }
    },
  );

  for (final theme in [ThemeMode.light, ThemeMode.dark]) {
    testWidgets('Home pool badge colors stay isolated from Activity ($theme)', (
      tester,
    ) async {
      final data = theme == ThemeMode.light
          ? AppThemeData.light
          : AppThemeData.dark;
      for (final homeStyle in [false, true]) {
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            home: AppTheme(
              data: data,
              child: Column(
                children: [
                  for (final icon in [
                    AppIcons.shieldKeyhole,
                    AppIcons.postQuantum,
                    AppIcons.transparentBalance,
                  ])
                    ActivityFeedRow(
                      homeStyle: homeStyle,
                      row: _row(
                        title: 'Received',
                        subtitle: 'Pool',
                        subtitleIconName: icon,
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
        Color? iconColor(String name) => tester
            .widget<AppIcon>(
              find.byWidgetPredicate(
                (widget) => widget is AppIcon && widget.name == name,
              ),
            )
            .color;
        expect(
          iconColor(AppIcons.shieldKeyhole),
          data.colors.icon.brandCrimson,
        );
        expect(
          iconColor(AppIcons.postQuantum),
          homeStyle
              ? iconColor(AppIcons.shieldKeyhole)
              : data.colors.icon.muted,
        );
        expect(iconColor(AppIcons.transparentBalance), data.colors.icon.muted);
      }
    });
  }

  testWidgets('mobile leading activity avatar is a 44px circle', (
    tester,
  ) async {
    await _pumpActivityFeed(tester, rows: [_row(title: 'Sent')]);

    final avatar = tester.getSize(
      find.byWidgetPredicate(
        (widget) =>
            widget is DecoratedBox &&
            widget.decoration is BoxDecoration &&
            (widget.decoration as BoxDecoration).shape == BoxShape.circle,
      ),
    );
    expect(avatar, const Size.square(44));
  });

  testWidgets('mobile leading activity icon is a 20px glyph', (tester) async {
    await _pumpActivityFeed(
      tester,
      rows: [_row(title: 'Sent', leadingIconName: AppIcons.plane)],
    );

    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is AppIcon &&
            widget.name == AppIcons.plane &&
            widget.size == 20,
      ),
      findsOneWidget,
    );
  });

  testWidgets('mobile sub-line shows the filled shield at the medium size', (
    tester,
  ) async {
    await _pumpActivityFeed(
      tester,
      rows: [
        _row(
          title: 'Sent',
          subtitle: 'Shielded',
          subtitleIconName: AppIcons.shieldKeyhole,
        ),
      ],
    );

    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is AppIcon &&
            widget.name == AppIcons.shieldKeyhole &&
            widget.size == AppIconSize.medium,
      ),
      findsOneWidget,
    );
  });

  testWidgets('mobile sub-line text uses the 16px label token', (tester) async {
    await _pumpActivityFeed(
      tester,
      rows: [_row(title: 'Sent', subtitle: 'Shielded')],
    );

    final subtitle = tester.widget<Text>(find.text('Shielded'));
    expect(subtitle.style?.fontSize, AppTypographyMobile.labelLarge.fontSize);
  });

  testWidgets('mobile activity rows sit on the page with no card', (
    tester,
  ) async {
    await _pumpActivityFeed(tester, rows: [_row(title: 'Sent')]);

    expect(
      find.byWidgetPredicate((widget) {
        if (widget is! DecoratedBox || widget.decoration is! BoxDecoration) {
          return false;
        }
        final decoration = widget.decoration as BoxDecoration;
        return decoration.color ==
                AppThemeData.light.colors.background.ground &&
            decoration.borderRadius == BorderRadius.circular(AppRadii.large);
      }),
      findsNothing,
    );
  });

  test('mobile outgoing amount color matches the title accent', () {
    final colors = AppThemeData.light.colors;
    expect(outgoingAmountColor(colors), colors.text.accent);
  });
}

Future<void> _pumpActivityFeed(
  WidgetTester tester, {
  required List<ActivityRowData> rows,
}) {
  return tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      home: AppTheme(
        data: AppThemeData.light,
        child: Center(
          child: SizedBox(
            width: 420,
            child: ActivityFeed(
              sections: [
                ActivityFeedSectionData(title: 'This week', rows: rows),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

ActivityRowData _row({
  required String title,
  String leadingIconName = AppIcons.plane,
  int labelMaxLines = 1,
  String? amountText,
  String? subtitle,
  String? subtitleIconName,
}) {
  return ActivityRowData(
    title: title,
    labelMaxLines: labelMaxLines,
    leadingIconName: leadingIconName,
    leadingBackgroundColor: const Color(0xFFE1E1E1),
    leadingIconColor: const Color(0xFF4D5252),
    subtitle: subtitle,
    subtitleIconName: subtitleIconName,
    amountText: amountText ?? '1.00 $kZcashDefaultCurrencyTicker',
    statusText: 'Completed',
    statusIsRoutine: true,
    timestampText: 'Today, 13:11',
  );
}
