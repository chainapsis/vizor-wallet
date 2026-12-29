@Tags(['mobile'])
library;

import '../../support/test_l10n.dart';
import 'package:flutter/material.dart'
    show MaterialApp, SingleChildScrollView, Tooltip;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/l10n/l10n.dart';
import 'package:zcash_wallet/src/core/layout/mobile/mobile_top_nav.dart'
    show kMobilePageMargin;
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/address_line_text.dart';
import 'package:zcash_wallet/src/features/address_book/models/address_book_contact.dart';
import 'package:zcash_wallet/src/features/swap/domain/swap_address_plan.dart';
import 'package:zcash_wallet/src/features/swap/domain/swap_contract.dart';
import 'package:zcash_wallet/src/core/formatting/address_display.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_detail_tooltips.dart';
import 'package:zcash_wallet/src/features/swap/widgets/mobile/mobile_swap_review_content.dart';
import 'package:zcash_wallet/src/features/swap/widgets/mobile/mobile_swap_review_header.dart';
import 'package:zcash_wallet/src/features/swap/widgets/one_time_address_label.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/l10n/locale_typography.dart';
import '../../core/widgets/support/review_info_row_trailing_cases.dart';
import '../../figma_compare/figma_compare_font_loader.dart';
import 'support/test_swap_rates.dart';

Widget _harness(Widget child) {
  return MaterialApp(
    localizationsDelegates: appLocalizationsDelegates,
    builder: (_, navigator) =>
        AppTheme(data: AppThemeData.light, child: navigator!),
    home: Directionality(
      textDirection: TextDirection.ltr,
      child: MediaQuery(
        data: const MediaQueryData(size: Size(393, 852)),
        child: SingleChildScrollView(child: child),
      ),
    ),
  );
}

MobileSwapReviewContent _content({
  Iterable<AddressBookContact> addressBookContacts = const [],
  String? userExternalContactId,
  SwapDirection direction = SwapDirection.zecToExternal,
  bool oneTimeZecAddress = false,
}) {
  const externalAddress = '0x9aDFd236b6ccD57bd571ca3C538dbB55FE4819E2';
  const walletAddress =
      'u1q6g2k3r4s5t6u7v8w9x0yzaabbccddeeff00112233445566778899';
  final quote = SwapQuote.estimate(
    direction: direction,
    externalAsset: SwapAsset.usdc,
    externalPerZec: testSwapRate(SwapAsset.usdc),
    amount: 1.12,
  );
  final addressPlan = SwapAddressPlan.fromUserInput(
    direction: direction,
    externalAsset: SwapAsset.usdc,
    userExternalAddress: externalAddress,
    walletZecAddress: walletAddress,
    oneTimeZecAddress: oneTimeZecAddress,
  );

  return MobileSwapReviewContent(
    quote: quote,
    addressPlan: addressPlan,
    accountLabel: 'Main account',
    accountProfilePictureId: 'default',
    addressBookContacts: addressBookContacts,
    userExternalContactId: userExternalContactId,
    expired: false,
    amountWarning: null,
    startError: null,
  );
}

void main() {
  reviewInfoRowTrailingTests();

  testWidgets('a one-time payout address is named on the ZEC row', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(
        _content(
          direction: SwapDirection.externalToZec,
          oneTimeZecAddress: true,
        ),
      ),
    );

    expect(find.text('One-time address'), findsOneWidget);
    expect(find.text('One-time refund address'), findsNothing);
  });

  testWidgets('a swap sending ZEC names its one-time refund address', (
    tester,
  ) async {
    await tester.pumpWidget(_harness(_content(oneTimeZecAddress: true)));

    expect(find.text('One-time refund address'), findsOneWidget);
    // The recipient row keeps its own address action.
    expect(find.text('Full address'), findsOneWidget);
  });

  testWidgets('a narrow screen shortens the refund label instead of '
      'overflowing', (tester) async {
    await loadFigmaCompareFonts();
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        builder: (context, navigator) => AppTheme(
          data: AppThemeData.light,
          child: MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(1.3)),
            child: navigator!,
          ),
        ),
        // The screen's side padding.
        home: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
          child: _content(oneTimeZecAddress: true),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.text('One-time address'), findsOneWidget);
    // Screen readers still hear what the address is for.
    expect(find.bySemanticsLabel('One-time refund address'), findsOneWidget);
  });

  testWidgets('an ordinary address shows no one-time label', (tester) async {
    await tester.pumpWidget(
      _harness(_content(direction: SwapDirection.externalToZec)),
    );

    expect(find.text('One-time address'), findsNothing);
  });

  testWidgets(
    'review card omits account destination and price protection rows',
    (tester) async {
      await tester.pumpWidget(_harness(_content()));

      expect(find.text('From'), findsNothing);
      expect(find.text('To'), findsNothing);
      expect(find.text('Price protection'), findsNothing);
      expect(find.text('Minimum receive'), findsNothing);
      expect(find.text('Tx fee'), findsNothing);

      expect(find.text('Slippage tolerance'), findsOneWidget);
      expect(find.text('Guaranteed minimum'), findsOneWidget);
      expect(find.text('Swap fee'), findsOneWidget);
    },
  );

  testWidgets('review card omits saved address book identity', (tester) async {
    await tester.pumpWidget(
      _harness(
        _content(
          addressBookContacts: const [
            AddressBookContact(
              id: 'treasury',
              label: 'Treasury',
              network: AddressBookNetwork.ethereum,
              address: '0x9aDFd236b6ccD57bd571ca3C538dbB55FE4819E2',
              profilePictureId: 'default',
              createdAtMs: 0,
              updatedAtMs: 0,
            ),
          ],
        ),
      ),
    );

    expect(find.text('Saved recipient'), findsNothing);
    expect(find.text('Treasury'), findsNothing);
    expect(find.text('Slippage tolerance'), findsOneWidget);
  });

  testWidgets('header To: line names a matched saved contact', (tester) async {
    await tester.pumpWidget(
      _harness(
        _content(
          addressBookContacts: const [
            AddressBookContact(
              id: 'treasury',
              label: 'Treasury',
              network: AddressBookNetwork.ethereum,
              address: '0x9aDFd236b6ccD57bd571ca3C538dbB55FE4819E2',
              profilePictureId: 'default',
              createdAtMs: 0,
              updatedAtMs: 0,
            ),
          ],
        ),
      ),
    );

    final compactAddress = truncatedAddress(
      '0x9aDFd236b6ccD57bd571ca3C538dbB55FE4819E2',
    );
    expect(find.text('To: Treasury ($compactAddress)'), findsOneWidget);
  });

  testWidgets('header names the selected duplicate contact', (tester) async {
    const address = '0x9aDFd236b6ccD57bd571ca3C538dbB55FE4819E2';
    await tester.pumpWidget(
      _harness(
        _content(
          userExternalContactId: 'second',
          addressBookContacts: const [
            AddressBookContact(
              id: 'first',
              label: 'First',
              network: AddressBookNetwork.ethereum,
              address: address,
              profilePictureId: 'default',
              createdAtMs: 0,
              updatedAtMs: 0,
            ),
            AddressBookContact(
              id: 'second',
              label: 'Second',
              network: AddressBookNetwork.ethereum,
              address: address,
              profilePictureId: 'default',
              createdAtMs: 0,
              updatedAtMs: 0,
            ),
          ],
        ),
      ),
    );

    final compactAddress = truncatedAddress(address);
    expect(find.text('To: Second ($compactAddress)'), findsOneWidget);
    expect(find.textContaining('First'), findsNothing);
  });

  testWidgets('review detail help icons use desktop tooltip copy', (
    tester,
  ) async {
    await tester.pumpWidget(_harness(_content()));

    expect(
      _tooltipWithMessage(swapMinimumReceiveTooltip(testL10n, 'USDC')),
      findsOneWidget,
    );
    expect(_tooltipWithMessage(swapFeeTooltip(testL10n)), findsOneWidget);
  });

  testWidgets('external address compact text keeps a single middle ellipsis', (
    tester,
  ) async {
    await tester.pumpWidget(_harness(_content()));

    final compactAddress = truncatedAddress(
      '0x9aDFd236b6ccD57bd571ca3C538dbB55FE4819E2',
    );
    expect(find.text('To: $compactAddress'), findsOneWidget);
    expect(compactAddress.endsWith('...'), isFalse);
  });

  testWidgets('external pay review omits the refund address line', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(_content(direction: SwapDirection.externalToZec)),
    );

    expect(find.text("You're paying"), findsOneWidget);
    expect(find.textContaining('From:'), findsNothing);
    expect(find.textContaining('Refund to:'), findsNothing);
    expect(find.text('Full address'), findsNothing);
  });

  testWidgets('full address sheet uses wrapping monospace and a copy control', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    const address =
        '111112222233333444445555566666777778888899999AAAAABBBBBCCCCC';
    await tester.pumpWidget(
      _harness(
        MobileSwapReviewHeader(
          pay: MobileSwapReviewHeaderRow(
            label: "You're paying",
            amountText: '1.12 ZEC',
            asset: SwapAsset.zec,
            bottomText: r'$250.12',
          ),
          receive: MobileSwapReviewHeaderRow(
            label: "You're receiving",
            amountText: '100.12 SOL',
            asset: SwapAsset.sol,
            bottomText: 'To: 11111 ... CCCCC',
            fullAddress: address,
            addressNetworkLabel: 'Solana address',
          ),
        ),
      ),
    );

    await tester.tap(find.text('Full address'));
    await tester.pumpAndSettle();

    expect(find.text('Solana address'), findsOneWidget);
    final title = tester.widget<Text>(find.text('Solana address'));
    expect(title.style?.fontSize, AppTypography.bodyLarge.fontSize);
    expect(title.style?.fontWeight, FontWeight.w600);

    final addressScope = find.byKey(
      const ValueKey('mobile_address_verify_chunks'),
    );
    expect(addressScope, findsOneWidget);
    expect(
      find.descendant(of: addressScope, matching: find.text(address)),
      findsOneWidget,
    );
    final addressText = tester.widget<Text>(
      find.byKey(const ValueKey('full_address_text')),
    );
    expect(addressText.softWrap, isTrue);
    expect(addressText.style?.fontFamily, 'Geist Mono');
    expect(find.text('Copy address'), findsOneWidget);
    expect(find.text('Cancel'), findsNothing);
    expect(find.bySemanticsLabel('Close'), findsOneWidget);
  });

  group('the header address line keeps its head and tail', () {
    const externalAddress = '0x9aDFd236b6ccD57bd571ca3C538dbB55FE4819E2';
    final compactAddress = truncatedAddress(externalAddress);

    Future<void> pumpOnPhone(
      WidgetTester tester,
      Widget child, {
      required String locale,
      Size size = const Size(393, 852),
      double textScale = 1,
    }) async {
      await loadFigmaCompareFonts();
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          locale: Locale(locale),
          supportedLocales: appSupportedLocales(preview: true),
          localizationsDelegates: appLocalizationsDelegates,
          builder: (context, navigator) => AppTheme(
            data: AppThemeData.light,
            child: MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(textScale)),
              // The language's own fonts, as the app sets them.
              child: LocaleTypography(child: navigator!),
            ),
          ),
          // The page's side margins.
          home: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: kMobilePageMargin),
            child: child,
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    void expectAddressWhole(
      WidgetTester tester,
      String address, {
      String? name,
    }) {
      final lines = [
        for (final element in find.byType(RichText).evaluate())
          if ((element.renderObject! as RenderParagraph).text
              .toPlainText()
              .contains(address))
            element.renderObject! as RenderParagraph,
      ];
      expect(lines, isNotEmpty, reason: 'No line shows $address');
      for (final line in lines) {
        expect(
          line.didExceedMaxLines,
          isFalse,
          reason: '"${line.text.toPlainText()}" is cut short',
        );
        // A saved contact stays named, on its own line when the row is narrow.
        if (name != null) {
          expect(line.text.toPlainText(), contains(name.substring(0, 3)));
        }
      }
    }

    for (final locale in const ['en', 'ko', 'zh']) {
      for (final label in const [null, 'Mike', 'Treasury', 'Rowan Ledger']) {
        testWidgets('review, $locale, ${label ?? 'no contact'}', (
          tester,
        ) async {
          await pumpOnPhone(
            tester,
            _content(
              addressBookContacts: [
                if (label != null)
                  AddressBookContact(
                    id: 'contact',
                    label: label,
                    network: AddressBookNetwork.ethereum,
                    address: externalAddress,
                    profilePictureId: 'default',
                    createdAtMs: 0,
                    updatedAtMs: 0,
                  ),
              ],
            ),
            locale: locale,
          );
          expectAddressWhole(tester, compactAddress, name: label);
        });
      }

      // The status screen's ZEC payout line, at half the strip beside the
      // one-time address label.
      testWidgets('status beside the one-time label, $locale', (tester) async {
        const zecAddress = 'u1q6g2 ... 78899';
        await pumpOnPhone(
          tester,
          Builder(
            builder: (context) => MobileSwapReviewHeader(
              pay: const MobileSwapReviewHeaderRow(
                label: 'You paid',
                amountText: '100.12 USDC',
                asset: SwapAsset.usdc,
              ),
              receive: MobileSwapReviewHeaderRow(
                label: 'You received',
                amountText: '1.12 ZEC',
                asset: SwapAsset.zec,
                bottomAddress: AddressLine.inTemplate(
                  context.l10n.swapPanelRecipientTo,
                  address: zecAddress,
                ),
                oneTimeAddress: OneTimeAddressRole.payout,
              ),
            ),
          ),
          locale: locale,
        );
        expectAddressWhole(tester, zecAddress);
      });
    }

    testWidgets('a narrow phone with larger text', (tester) async {
      await pumpOnPhone(
        tester,
        _content(),
        locale: 'ko',
        size: const Size(320, 900),
        textScale: 1.3,
      );
      expectAddressWhole(tester, compactAddress);
    });
  });
}

Finder _tooltipWithMessage(String message) {
  return find.byWidgetPredicate(
    (widget) => widget is Tooltip && widget.message == message,
  );
}
