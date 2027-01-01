@Tags(['mobile'])
library;

import 'package:flutter/material.dart'
    show BorderRadius, BoxDecoration, MaterialApp, SingleChildScrollView;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pretty_qr_code/pretty_qr_code.dart';
import 'package:zcash_wallet/src/core/formatting/address_display.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/core/widgets/dot_qr_shape.dart';
import 'package:zcash_wallet/src/features/swap/domain/swap_asset.dart';
import 'package:zcash_wallet/src/features/swap/widgets/mobile/mobile_swap_timeout_content.dart';
import 'package:zcash_wallet/src/features/swap/widgets/swap_deposit_tokens_page_content.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/l10n/l10n.dart';
import 'package:zcash_wallet/src/core/l10n/locale_typography.dart';

import '../../figma_compare/figma_compare_font_loader.dart';

Widget _harness(
  Widget child, {
  Size mediaSize = const Size(393, 852),
  double width = 361,
  double textScale = 1,
  Locale locale = const Locale('en'),
}) {
  return MaterialApp(
    locale: locale,
    supportedLocales: appSupportedLocales(),
    localizationsDelegates: appLocalizationsDelegates,
    builder: (_, navigator) => AppTheme(
      data: AppThemeData.dark,
      child: LocaleTypography(child: navigator!),
    ),
    home: MediaQuery(
      data: MediaQueryData(
        size: mediaSize,
        textScaler: TextScaler.linear(textScale),
      ),
      child: SingleChildScrollView(
        child: Align(
          alignment: Alignment.topCenter,
          child: SizedBox(width: width, child: child),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets(
    'private ZEC deposit scales the full amount and ticker together',
    (tester) async {
      await loadFigmaCompareFonts();
      await tester.pumpWidget(
        _harness(
          SwapHardwareZecDepositPageContent(
            asset: SwapAsset.zec,
            amountText: '12345.12345678 ZEC',
            depositAddress: null,
            expiresInLabel: '2hrs',
            mobile: true,
            onDepositZec: () {},
          ),
          width: 288,
          textScale: 1.5,
        ),
      );
      final amount = find.text('12,345.12345678 ZEC');
      final fitted = find.ancestor(
        of: amount,
        matching: find.byType(FittedBox),
      );
      expect(tester.widget<FittedBox>(fitted).fit, BoxFit.scaleDown);
      final text = tester.widget<Text>(amount);
      expect(text.style?.fontFamily, 'Young Serif');
      expect(text.style?.fontSize, 48);
      final span = text.textSpan! as TextSpan;
      expect(span.children!.single.style?.fontSize, 38);
      final paragraph = tester.renderObject<RenderParagraph>(amount);
      expect(paragraph.didExceedMaxLines, isFalse);
      expect(paragraph.size.width, greaterThan(288));
      final bounds = tester.getRect(fitted);
      final card = tester.getRect(
        find.byKey(const ValueKey('swap_private_deposit_card')),
      );
      expect(bounds.left, card.left + AppSpacing.sm);
      expect(bounds.right, card.right - AppSpacing.sm);
      expect(tester.getTopLeft(amount).dx, closeTo(bounds.left, 0.01));
      expect(tester.getTopRight(amount).dx, closeTo(bounds.right, 0.01));
    },
  );

  for (final locale in appSupportedLocales()) {
    testWidgets(
      'private deposit card shows one line of guidance and a live timer ($locale)',
      (tester) async {
        await loadFigmaCompareFonts();
        var now = DateTime.utc(2026);
        await tester.pumpWidget(
          _harness(
            SwapHardwareZecDepositPageContent(
              asset: SwapAsset.zec,
              amountText: '1.5 ZEC',
              depositAddress: null,
              expiresInLabel: '',
              expiresAt: now.add(const Duration(minutes: 5)),
              now: () => now,
              mobile: true,
              onDepositZec: () {},
            ),
            locale: locale,
            // A 320px phone with the activity page's two 20px margins.
            width: 280,
          ),
        );
        await tester.pumpAndSettle();
        final card = find.byKey(const ValueKey('swap_private_deposit_card'));
        final guidance = find.descendant(
          of: card,
          matching: find.text(
            lookupAppLocalizations(locale).swapDepositPrivateGuidance,
          ),
        );
        final paragraph = tester.renderObject<RenderParagraph>(guidance);
        expect(paragraph.didExceedMaxLines, isFalse);
        expect(
          paragraph.size.height,
          lessThan(2 * AppTypography.bodyMedium.fontSize!),
        );
        expect(tester.getSize(card).width, 280);
        expect(find.byType(PrettyQrView), findsNothing);
        expect(find.text('05:00'), findsOneWidget);
        now = now.add(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 1));
        expect(find.text('04:59'), findsOneWidget);
        final button = find.byKey(
          const ValueKey('swap_deposit_confirm_button'),
        );
        expect(
          tester.getTopLeft(button).dy - tester.getBottomLeft(card).dy,
          AppSpacing.lg,
        );
      },
    );
  }

  testWidgets('scaled deposit amount and deadline stay inside the QR card', (
    tester,
  ) async {
    await loadFigmaCompareFonts();
    for (final width in [288.0, 361.0]) {
      await tester.pumpWidget(
        _harness(_content(), width: width, textScale: 1.3),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      final card = tester.getRect(
        find.byKey(const ValueKey('swap_deposit_qr_card')),
      );
      final expiry = tester.getRect(
        find.byKey(const ValueKey('swap_deposit_expiry_label')),
      );
      expect(expiry.bottom, lessThanOrEqualTo(card.bottom));
      final amount = tester.renderObject<RenderParagraph>(
        find.text('999.99 USDC').first,
      );
      expect(amount.didExceedMaxLines, isFalse);
    }
  });

  testWidgets('mobile deposit layout matches the Figma QR card metrics', (
    tester,
  ) async {
    await tester.pumpWidget(_harness(_content()));

    final card = find.byKey(const ValueKey('swap_deposit_qr_card'));
    final qr = find.byKey(const ValueKey('swap_deposit_tokens_qr_code'));
    final details = find.byKey(const ValueKey('swap_deposit_details'));
    final expiry = find.byKey(const ValueKey('swap_deposit_expiry_label'));

    expect(tester.getSize(card).width, 337);
    expect(tester.getSize(qr), const Size(313, 313));
    expect(
      tester.getSize(find.byKey(const ValueKey('swap_deposit_qr_logo'))),
      const Size(57, 57),
    );
    final help = find.byKey(const ValueKey('swap_deposit_recovery_help'));
    expect(tester.getRect(help).top, greaterThan(tester.getRect(card).bottom));
    expect(tester.getRect(help).bottom, lessThan(tester.getRect(details).top));

    final cardDecoration =
        tester.widget<Container>(card).decoration! as BoxDecoration;
    expect(_radius(cardDecoration), 48);

    final qrDecoration =
        tester.widget<Container>(qr).decoration! as BoxDecoration;
    expect(_radius(qrDecoration), AppRadii.xLarge);

    final label = tester.widget<Text>(
      find.descendant(of: expiry, matching: find.text('Deposit within')),
    );
    final time = tester.widget<Text>(
      find.descendant(of: expiry, matching: find.text('2hrs')),
    );
    expect(label.style?.color, time.style?.color);
  });

  testWidgets('mobile deposit button has Figma copy and no trailing icon', (
    tester,
  ) async {
    await tester.pumpWidget(_harness(_content()));

    final button = find.byKey(const ValueKey('swap_deposit_confirm_button'));
    expect(
      find.descendant(of: button, matching: find.text('I’ve deposited tokens')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: button,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is AppIcon && widget.name == AppIcons.arrowForwardIos,
        ),
      ),
      findsNothing,
    );
  });

  testWidgets('mobile deposit QR uses the shared dotted shape', (tester) async {
    await tester.pumpWidget(_harness(_content()));

    final decoration = _qrDecoration(tester);
    expect(decoration.quietZone, PrettyQrQuietZone.zero);
    // Matches the receive screen's dotted QR (round modules + ring/dot finders).
    expect(decoration.shape, isA<DotQrShape>());
  });

  testWidgets('mobile deposit QR card fits a 360dp Android viewport', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(_content(), mediaSize: const Size(360, 800), width: 328),
    );

    expect(tester.takeException(), isNull);
    expect(
      tester.getSize(find.byKey(const ValueKey('swap_deposit_qr_card'))).width,
      328,
    );
    expect(
      tester.getSize(find.byKey(const ValueKey('swap_deposit_tokens_qr_code'))),
      const Size(304, 304),
    );
    expect(
      tester.getSize(find.byKey(const ValueKey('swap_deposit_qr_logo'))).width,
      lessThanOrEqualTo(57),
    );
  });

  testWidgets('mobile deposit copy icons match the Figma size', (tester) async {
    await tester.pumpWidget(_harness(_content()));

    final copyIcons = tester.widgetList<AppIcon>(
      find.byWidgetPredicate(
        (widget) => widget is AppIcon && widget.name == AppIcons.copy,
      ),
    );
    expect(copyIcons, isNotEmpty);
    for (final icon in copyIcons) {
      expect(icon.size, 20);
    }
  });

  testWidgets('mobile deposit amount copies the numeric amount only', (
    tester,
  ) async {
    final clipboardWrites = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          final args = call.arguments as Map<Object?, Object?>;
          clipboardWrites.add(args['text']! as String);
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
    });

    await tester.pumpWidget(_harness(_content(amountText: '113000.125 USDC')));
    expect(find.text('113,000.125 USDC'), findsNWidgets(2));
    await tester.tap(find.byKey(const ValueKey('swap_copy_deposit_amount')));
    await tester.pump();

    expect(clipboardWrites, ['113000.125']);
  });

  testWidgets('mobile deposit detail rows reserve the Figma value area', (
    tester,
  ) async {
    await tester.pumpWidget(_harness(_content()));

    final addressValue = truncatedAddress('0x123kjhc4e984ac1832f10aa4x98g20');
    final addressText = find.text(addressValue);
    final addressRight = find.byKey(
      const ValueKey('swap_deposit_address_right_item'),
    );
    final copyButton = find.byKey(const ValueKey('swap_copy_deposit_address'));

    expect(addressText, findsOneWidget);
    expect(tester.getSize(addressRight).width, greaterThanOrEqualTo(190));
    expect(tester.getSize(copyButton), const Size(20, 20));
    expect(
      tester.getRect(addressText).right,
      lessThanOrEqualTo(tester.getRect(copyButton).left - AppSpacing.xxs),
    );
    expect(
      tester.getRect(copyButton).right,
      lessThanOrEqualTo(tester.getRect(addressRight).right),
    );
    expect(tester.widget<Text>(addressText).overflow, TextOverflow.visible);
    expect(
      find.ancestor(of: addressText, matching: find.byType(FittedBox)),
      findsOneWidget,
    );
  });

  testWidgets('mobile swap failed screen matches the Figma frame metrics', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(MobileSwapTimeoutContent(onRestart: () {})),
    );

    final content = find.byKey(const ValueKey('mobile_swap_timeout_content'));
    final illustration = find.byKey(
      const ValueKey('mobile_swap_timeout_illustration'),
    );
    final message = find.byKey(const ValueKey('mobile_swap_timeout_message'));
    final button = find.byKey(const ValueKey('mobile_swap_timeout_restart'));
    final title = find.text('This deposit address is no longer valid');

    expect(tester.getSize(content).width, 340);
    expect(tester.getSize(illustration), const Size(340, 220));
    expect(
      (tester.widget<Image>(illustration).image as AssetImage).assetName,
      'assets/illustrations/swap_failed_illustration.webp',
    );
    expect(tester.getSize(message).width, 300);
    expect(
      tester.getRect(message).top - tester.getRect(illustration).bottom,
      AppSpacing.base,
    );
    expect(
      tester.getRect(button).top - tester.getRect(message).bottom,
      AppSpacing.base,
    );
    expect(tester.getSize(button).height, 36);
    expect(title, findsOneWidget);
    expect(find.text('This deposit address\nis no longer valid'), findsNothing);

    final titleText = tester.widget<Text>(title);
    expect(titleText.style?.fontSize, 24);
    expect(titleText.style?.height, 28 / 24);
    expect(
      tester
          .widget<AppIcon>(
            find.byWidgetPredicate(
              (widget) => widget is AppIcon && widget.name == AppIcons.time,
            ),
          )
          .size,
      20,
    );
    expect(
      tester
          .widget<AppIcon>(
            find.byWidgetPredicate(
              (widget) => widget is AppIcon && widget.name == AppIcons.renew,
            ),
          )
          .size,
      20,
    );
  });

  testWidgets('a timeout whose deposit the user says they sent explains it '
      'went undetected', (tester) async {
    await tester.pumpWidget(
      _harness(
        MobileSwapTimeoutContent(
          onRestart: () {},
          onLateDeposit: () {},
          depositClaimed: true,
        ),
      ),
    );

    expect(find.text('Your deposit wasn’t detected in time'), findsOneWidget);
    expect(
      find.text(
        'If it arrives late, NEAR may try to refund it to your refund address.',
      ),
      findsOneWidget,
    );
    expect(find.text('This deposit address is no longer valid'), findsNothing);
    expect(find.text('Sent a deposit?'), findsNothing);
    final check = find.byKey(const ValueKey('swap_support_prompt'));
    final restart = find.byKey(const ValueKey('mobile_swap_timeout_restart'));
    expect(
      find.descendant(of: check, matching: find.text('Get help')),
      findsOneWidget,
    );
    // The same layout as any timeout: restart first, the help link under it.
    expect(
      tester.widget<AppButton>(restart).variant,
      AppButtonVariant.secondary,
    );
    expect(tester.widget<AppButton>(check).variant, AppButtonVariant.ghost);
    expect(tester.getRect(restart).bottom, lessThan(tester.getRect(check).top));
  });

  testWidgets('the claimed timeout keeps its text whole at 200% text', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(
        MobileSwapTimeoutContent(
          onRestart: () {},
          onLateDeposit: () {},
          depositClaimed: true,
        ),
        width: 320 - 2 * 20,
        textScale: 2,
      ),
    );
    expect(tester.takeException(), isNull);
    final headline = tester.renderObject<RenderParagraph>(
      find.text('Your deposit wasn’t detected in time'),
    );
    expect(headline.didExceedMaxLines, isFalse);
  });
}

SwapDepositTokensPageContent _content({String amountText = '999.99 USDC'}) {
  return SwapDepositTokensPageContent(
    asset: SwapAsset.usdc,
    amountText: amountText,
    depositAddress: '0x123kjhc4e984ac1832f10aa4x98g20',
    expiresInLabel: '2hrs',
    onDeposited: () {},
    mobile: true,
  );
}

double _radius(BoxDecoration decoration) {
  return (decoration.borderRadius! as BorderRadius).topLeft.x;
}

PrettyQrDecoration _qrDecoration(WidgetTester tester) {
  final qrView = find.byWidgetPredicate(
    (widget) => widget.runtimeType.toString() == 'PrettyQrView',
  );
  expect(qrView, findsOneWidget);
  final dynamic widget = tester.widget(qrView);
  return widget.decoration as PrettyQrDecoration;
}
