@Tags(['mobile'])
library;

import 'package:flutter/material.dart' show MaterialApp, SingleChildScrollView;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/l10n/locale_typography.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/address_line_text.dart';
import 'package:zcash_wallet/src/core/widgets/mobile/mobile_serif_amount.dart';
import 'package:zcash_wallet/src/features/swap/domain/swap_asset.dart';
import 'package:zcash_wallet/src/features/swap/widgets/swap_zec_deposit_card.dart';

import '../../figma_compare/figma_compare_font_loader.dart';
import '../../support/test_l10n.dart';

const _address = '0x52908400098527886E0F7030069857D2E4169EE7';

Widget _harness(
  Widget child, {
  double width = 353,
  double textScale = 1,
  Locale locale = const Locale('en'),
}) => MaterialApp(
  locale: locale,
  supportedLocales: appSupportedLocales(),
  localizationsDelegates: appLocalizationsDelegates,
  builder: (_, navigator) => AppTheme(
    data: AppThemeData.light,
    child: LocaleTypography(child: navigator!),
  ),
  home: MediaQuery(
    data: MediaQueryData(
      size: const Size(393, 852),
      textScaler: TextScaler.linear(textScale),
      disableAnimations: true,
    ),
    child: SingleChildScrollView(
      child: Align(
        alignment: Alignment.topCenter,
        child: SizedBox(width: width, child: child),
      ),
    ),
  ),
);

SwapZecDepositCard _card({
  String payAmountText = '1.5000 ZEC',
  DateTime? expiresAt,
  DateTime Function()? now,
  VoidCallback? onExpired,
  bool oneTimeRefund = false,
  bool sending = false,
}) => SwapZecDepositCard(
  payLabel: 'You pay',
  payAmountText: payAmountText,
  payFiatText: r'$105.00',
  receiveAsset: SwapAsset.usdc,
  receiveLabel: 'You receive',
  receiveAmountText: '105.00 USDC',
  recipientLine: const AddressLine(before: 'To: ', address: _address),
  onShowFullAddress: () {},
  expiresInLabel: '2 hours',
  expiresAt: expiresAt,
  now: now,
  onExpired: onExpired,
  oneTimeRefund: oneTimeRefund,
  sending: sending,
  mobile: true,
);

void main() {
  setUpAll(loadFigmaCompareFonts);

  testWidgets('a long amount shrinks whole, ticker included', (tester) async {
    await tester.pumpWidget(
      _harness(
        _card(payAmountText: '12345.12345678 ZEC'),
        width: 280,
        textScale: 1.5,
      ),
    );
    expect(tester.takeException(), isNull);
    final amount = find.text('12,345.12345678 ZEC');
    final text = tester.widget<Text>(amount);
    expect(text.style?.fontFamily, kMobileSerifAmountStyle.fontFamily);
    final ticker = (text.textSpan! as TextSpan).children!.single;
    expect(ticker.style?.fontSize, kMobileSerifTickerStyle.fontSize);
    final paragraph = tester.renderObject<RenderParagraph>(amount);
    expect(paragraph.didExceedMaxLines, isFalse);
    final card = tester.getRect(find.byType(SwapZecDepositCard));
    expect(
      tester.getTopLeft(amount).dx,
      closeTo(card.left + AppSpacing.base, 0.01),
    );
    expect(
      tester.getTopRight(amount).dx,
      lessThanOrEqualTo(card.right - AppSpacing.base + 0.01),
    );
  });

  for (final locale in appSupportedLocales()) {
    testWidgets('fits a 320 wide phone, at large text too ($locale)', (
      tester,
    ) async {
      for (final textScale in [1.0, 1.3, 2.0]) {
        await tester.pumpWidget(
          _harness(
            _card(oneTimeRefund: true),
            width: 280,
            textScale: textScale,
            locale: locale,
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: '$textScale');
      }
    });
  }

  testWidgets('counts down and reports its deadline once', (tester) async {
    var now = DateTime.utc(2026, 12, 29);
    var expired = 0;
    await tester.pumpWidget(
      _harness(
        _card(
          expiresAt: now.add(const Duration(seconds: 2)),
          now: () => now,
          onExpired: () => expired++,
        ),
      ),
    );
    expect(find.text(testL10n.swapDepositNotSentYet), findsOneWidget);
    expect(find.text(testL10n.swapDepositTimeLeft('00:02')), findsOneWidget);

    for (var i = 0; i < 4; i++) {
      now = now.add(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
    }
    expect(find.text(testL10n.swapDepositTimeLeft('00:00')), findsOneWidget);
    expect(expired, 1);
  });

  testWidgets('sending takes the place of the time left without moving the '
      'card', (tester) async {
    Future<Size> pump({required bool sending}) async {
      await tester.pumpWidget(_harness(_card(sending: sending)));
      return tester.getSize(find.byType(SwapZecDepositCard));
    }

    final waiting = await pump(sending: false);
    expect(await pump(sending: true), waiting);
    expect(find.text(testL10n.activityTitleSendingZec), findsOneWidget);
    expect(
      find.byKey(const ValueKey('swap_zec_deposit_time_left')),
      findsNothing,
    );
  });

  testWidgets('only a one-time refund says where unused ZEC goes', (
    tester,
  ) async {
    for (final oneTime in [false, true]) {
      await tester.pumpWidget(_harness(_card(oneTimeRefund: oneTime)));
      expect(
        find.text(testL10n.swapDepositRefunds),
        oneTime ? findsOneWidget : findsNothing,
      );
    }
  });
}
