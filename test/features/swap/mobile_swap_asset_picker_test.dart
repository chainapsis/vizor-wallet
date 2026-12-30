@Tags(['mobile'])
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/layout/mobile/app_mobile_sheet.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/swap/widgets/swap_asset_picker.dart';
import 'package:zcash_wallet/widgetbook/fixtures/swap_catalog_fixture.dart';

import '../../support/app_test_fonts.dart';

void main() {
  setUpAll(loadAppTestFonts);

  final assets = swapCatalogFixture();
  final menu = find.byKey(const ValueKey('swap_external_asset_menu'));
  final field = find.byKey(const ValueKey('swap_asset_search_field'));
  final usdc = find.byKey(const ValueKey('swap_asset_group_USDC'));

  /// The picker in the app's own sheet, over a real router.
  Future<void> open(WidgetTester tester, {double textScale = 1}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(393, 852);
    addTearDown(tester.view.reset);
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (context, _) => Center(
            child: GestureDetector(
              onTap: () => unawaited(
                showAppMobileSheet<void>(
                  context: context,
                  builder: (context) => SwapAssetPicker(
                    assets: assets,
                    selected: assets.first,
                    receiving: true,
                    onSelected: (_) {},
                    onClose: () => Navigator.of(context).pop(),
                  ),
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      MaterialApp.router(
        routerConfig: router,
        localizationsDelegates: appLocalizationsDelegates,
        builder: (context, child) => AppTheme(
          data: AppThemeData.light,
          child: MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(menu, findsOneWidget);
  }

  testWidgets('system back leaves the networks, then the sheet', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(usdc);
    await tester.pumpAndSettle();
    expect(find.text('USDC networks'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Select asset'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(menu, findsNothing);
  });

  final platforms = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
  });

  testWidgets('tapping outside closes the sheet from the networks', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(usdc);
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(menu, findsNothing);
  }, variant: platforms);

  testWidgets('dragging down closes the sheet from the networks', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(usdc);
    await tester.pumpAndSettle();
    await tester.fling(find.text('USDC networks'), const Offset(0, 500), 2000);
    await tester.pumpAndSettle();
    expect(menu, findsNothing);
  }, variant: platforms);

  testWidgets('waits for a tap before raising the keyboard', (tester) async {
    await open(tester);
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.tap(field);
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.tap(usdc);
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isFalse);
  });

  for (final scale in [1.0, 2.0]) {
    testWidgets('holds one height and stays above the keyboard at '
        '${scale}x text', (tester) async {
      await open(tester, textScale: scale);
      final height = tester.getSize(menu).height;
      await tester.enterText(field, 'no such token');
      await tester.pumpAndSettle();
      expect(find.text('No tokens or networks found'), findsOneWidget);
      expect(tester.getSize(menu).height, height);
      await tester.enterText(field, '');
      await tester.pumpAndSettle();
      await tester.tap(usdc);
      await tester.pumpAndSettle();
      expect(tester.getSize(menu).height, height);

      tester.view.viewInsets = const FakeViewPadding(bottom: 336);
      await tester.pumpAndSettle();
      expect(tester.getRect(menu).bottom, lessThanOrEqualTo(852 - 336));
      expect(tester.getRect(menu).top, greaterThanOrEqualTo(0));
      expect(
        tester.getSize(find.byType(CustomScrollView)).height,
        greaterThan(56),
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('the scrollbar reaches the exact bottom', (tester) async {
    await open(tester);
    final bar = find.byKey(const ValueKey('swap_asset_selector_scrollbar'));
    final rect = tester.getRect(bar);
    // The thumb shows once the list has moved.
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -60));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.dragFrom(
      Offset(rect.right - 8, rect.top + 28),
      const Offset(0, 1000),
    );
    await tester.pump();
    final position = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!
        .position;
    expect(
      position.pixels,
      moreOrLessEquals(position.maxScrollExtent, epsilon: 0.1),
    );
  });
}
