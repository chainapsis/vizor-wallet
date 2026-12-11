@Tags(['mobile'])
library;

import 'package:flutter/material.dart' show MaterialApp;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/layout/mobile/app_mobile_sheet.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/receive/screens/mobile/mobile_receive_screen.dart';
import 'package:zcash_wallet/src/features/receive/widgets/mobile/receive_address_info_sheet.dart';
import 'package:zcash_wallet/src/features/receive/widgets/mobile/receive_options_sheet.dart';
import 'package:zcash_wallet/src/features/receive/widgets/receive_address_widgets.dart';
import 'package:zcash_wallet/widgetbook/receive_use_cases.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';

import '../figma_compare/figma_compare_font_loader.dart';

void main() {
  setUpAll(loadFigmaCompareFonts);

  testWidgets('receive mobile shielded use case renders receive screen', (
    tester,
  ) async {
    await _pumpReceiveMobileUseCase(tester, buildReceiveMobileShieldedUseCase);

    expect(tester.takeException(), isNull);
    expect(find.byType(MobileReceiveScreen), findsOneWidget);
    expect(find.text('Receive ZEC'), findsOneWidget);
    expect(find.text('Account Name'), findsOneWidget);
    expect(find.text('Copy address'), findsOneWidget);
    _expectCopyTypography(tester);
    expect(
      tester.getSize(find.byKey(const ValueKey('mobile_receive_copy'))).height,
      44,
    );
    expect(
      tester.getSize(find.byKey(const ValueKey('receive_options'))),
      const Size(44, 44),
    );
    expect(
      tester.getSize(find.byKey(const ValueKey('receive_address_type_tabs'))),
      const Size(284, 44),
    );
    expect(
      tester.getSize(find.byType(ReceiveQrSurface)),
      const Size.square(248),
    );
    await _expectRequestOption(tester);
  });

  testWidgets('receive mobile transparent use case renders transparent state', (
    tester,
  ) async {
    await _pumpReceiveMobileUseCase(
      tester,
      buildReceiveMobileTransparentUseCase,
    );

    expect(tester.takeException(), isNull);
    expect(find.text('Copy address'), findsOneWidget);
    _expectCopyTypography(tester);
    await _expectRequestOption(tester);
  });

  testWidgets('receive mobile shielded sheet use case opens info sheet', (
    tester,
  ) async {
    await _pumpReceiveMobileUseCase(
      tester,
      buildReceiveMobileShieldedSheetUseCase,
    );

    expect(tester.takeException(), isNull);
    expect(find.text('Shielded address'), findsOneWidget);
    expect(find.text('Strong privacy by default.'), findsOneWidget);
    expect(find.text('Close'), findsOneWidget);
    _expectFloatingInfoSheet(tester);
    final firstItem = find.byKey(const ValueKey('receive_address_info_item_0'));
    final secondItem = find.byKey(
      const ValueKey('receive_address_info_item_1'),
    );
    final lastItem = find.byKey(const ValueKey('receive_address_info_item_2'));
    final closeButton = find.byKey(
      const ValueKey('receive_address_info_close'),
    );
    expect(tester.getSize(closeButton), const Size(329, 50));
    // The shared sheet template draws the title and its close button.
    expect(find.byType(MobileModalScaffold), findsOneWidget);
    expect(
      tester.getTopLeft(secondItem).dy - tester.getBottomLeft(firstItem).dy,
      moreOrLessEquals(8, epsilon: 0.1),
    );
    expect(
      tester.getTopLeft(closeButton).dy - tester.getBottomLeft(lastItem).dy,
      moreOrLessEquals(24, epsilon: 0.1),
    );
    expect(
      tester.getBottomLeft(find.byType(ReceiveAddressInfoSheet)).dy -
          tester.getBottomLeft(closeButton).dy,
      moreOrLessEquals(AppSpacing.md, epsilon: 0.1),
    );
  });

  testWidgets(
    'receive mobile options sheet shows address and gift card options',
    (tester) async {
      await _pumpReceiveMobileUseCase(
        tester,
        buildReceiveMobileOptionsSheetUseCase,
      );

      expect(tester.takeException(), isNull);
      expect(find.byType(ReceiveOptionsSheet), findsOneWidget);
      expect(find.text('Request ZEC'), findsNothing);
      for (final label in [
        'Receive ZEC',
        'Share your address or QR code',
        'Redeem gift card',
        'Add a card someone sent you',
      ]) {
        expect(find.text(label), findsOneWidget);
      }
    },
  );

  testWidgets('receive mobile transparent sheet use case opens info sheet', (
    tester,
  ) async {
    await _pumpReceiveMobileUseCase(
      tester,
      buildReceiveMobileTransparentSheetUseCase,
    );

    expect(tester.takeException(), isNull);
    expect(find.text('Transparent address'), findsOneWidget);
    expect(find.text('Publicly visible'), findsOneWidget);
    expect(find.text('Close'), findsOneWidget);
    expect(
      find.textContaining('next transparent address will automatically change'),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('receive_address_info_item_3')),
      findsOneWidget,
    );
    _expectFloatingInfoSheet(tester);
  });
}

void _expectFloatingInfoSheet(WidgetTester tester) {
  final sheet = find.byType(ReceiveAddressInfoSheet);
  final rect = tester.getRect(sheet);
  expect(rect.left, 16);
  expect(rect.width, 361);
  expect(rect.bottom, 852 - 16);
  // Copy can grow the sheet; the frame must keep its bottom and side gaps,
  // and the actual app font must fit every explainer without truncation.
  final text = find.descendant(of: sheet, matching: find.byType(Text));
  for (final paragraph in tester.renderObjectList<RenderParagraph>(text)) {
    expect(paragraph.didExceedMaxLines, isFalse);
  }
}

Future<void> _pumpReceiveMobileUseCase(
  WidgetTester tester,
  Widget Function(BuildContext context) builder,
) async {
  tester.view.physicalSize = const Size(393, 852);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      home: AppTheme(
        data: AppThemeData.dark,
        child: Builder(builder: builder),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump(const Duration(milliseconds: 300));
}

void _expectCopyTypography(WidgetTester tester) {
  final copyLabel = tester.renderObject<RenderParagraph>(
    find.descendant(
      of: find.text('Copy address'),
      matching: find.byType(RichText),
    ),
  );
  expect(copyLabel.text.style?.fontSize, AppTypography.labelLarge.fontSize);
}

Future<void> _expectRequestOption(WidgetTester tester) async {
  // The new Receive design keeps request creation in the options menu.
  await tester.tap(find.byKey(const ValueKey('receive_options')));
  await tester.pump();
  expect(find.byKey(const ValueKey('receive_request_button')), findsOneWidget);
}
