@Tags(['mobile'])
library;

import 'package:flutter/material.dart'
    show BoxDecoration, MaterialApp, Scaffold, TextField;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/widgets/mobile/mobile_amount_card.dart';
import 'package:zcash_wallet/src/core/layout/mobile/mobile_sticky_bottom_action.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/core/widgets/comma_to_dot_input_formatter.dart';
import 'package:zcash_wallet/src/core/widgets/decimal_amount_input_formatter.dart';
import 'package:zcash_wallet/src/features/address_book/models/address_book_contact.dart';
import 'package:zcash_wallet/src/features/pay/models/pay_recent_recipients.dart';
import 'package:zcash_wallet/src/features/pay/widgets/mobile/mobile_pay_amount_step.dart';
import 'package:zcash_wallet/src/features/pay/widgets/mobile/mobile_pay_recipient_step.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_models.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/widgets/mobile/mobile_surface_card.dart';

import '../../support/leading_decimal_input.dart';
import '../../support/app_test_fonts.dart';

const _recipient = '0x1111111111111111111111111111111111111111';
const _otherRecipient = '0x2222222222222222222222222222222222222222';
const _unknownRecipient = '0x3333333333333333333333333333333333333333';
const _recentRecipient = '0x4444444444444444444444444444444444444444';
const _otherRecentRecipient = '0x5555555555555555555555555555555555555555';
const _solanaRecipient = '4Nd1mYQx4jJXAWe3zUKgnQz5pFa9qTqfjEBWWWk3tS9e';

const _amountState = SwapState(
  direction: SwapDirection.zecToExternal,
  quoteMode: SwapQuoteMode.exactOutput,
  amountText: '1.2',
  receiveAmountText: '12',
  receiveFiatText: '24.50',
  destinationText: '',
  externalAsset: SwapAsset.usdc,
  reviewVisible: false,
  intents: [],
);

final _contacts = [
  AddressBookContact(
    id: 'contact-1',
    label: 'Mike',
    network: AddressBookNetwork.ethereum,
    address: _recipient,
    profilePictureId: 'pfp-01',
    createdAtMs: 0,
    updatedAtMs: 0,
  ),
  AddressBookContact(
    id: 'contact-2',
    label: 'Alice',
    network: AddressBookNetwork.ethereum,
    address: _otherRecipient,
    profilePictureId: 'pfp-02',
    createdAtMs: 0,
    updatedAtMs: 0,
  ),
];

final _recents = [
  PayRecentRecipient(
    address: _recentRecipient,
    amountText: '1.25 USDC',
    lastUsedAt: DateTime(2026, 7, 7),
  ),
  PayRecentRecipient(
    address: _otherRecentRecipient,
    amountText: '4 USDC',
    lastUsedAt: DateTime(2026, 7, 1),
  ),
];

void main() {
  setUpAll(loadAppTestFonts);
  testWidgets('amount input displays a leading zero and keeps the cursor', (
    tester,
  ) async {
    final controller = TextEditingController();
    final focusNode = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);
    for (final mode in SwapAmountInputMode.values) {
      await _pumpStep(
        tester,
        MobilePayAmountStep(
          state: _amountState.copyWith(receiveAmountInputMode: mode),
          controller: controller,
          focusNode: focusNode,
          onAmountChanged: (_) {},
          onFiatAmountChanged: (_) {},
          onToggleFiatInputMode: () {},
          onOpenAssetSelector: () {},
          zecAvailableZatoshi: BigInt.from(1000000000),
          slippageLabel: '0.5%',
          confidentialReveal: 0,
          onOpenSlippage: () {},
          onContinue: () {},
          onRetryPricing: () {},
        ),
      );
      await expectLeadingDecimalInput(
        tester,
        find.byKey(const ValueKey('mobile_pay_amount_input')),
      );
    }
  });

  group('MobilePayAmountStep', () {
    testWidgets('matches the mobile amount card and pinned action geometry', (
      tester,
    ) async {
      final controller = TextEditingController(text: '12');
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      var assetOpened = false;
      var slippageOpened = false;
      var continued = false;

      await _pumpStep(
        tester,
        MobilePayAmountStep(
          state: _amountState,
          controller: controller,
          focusNode: focusNode,
          zecAvailableZatoshi: BigInt.from(10 * 100000000),
          onAmountChanged: (_) {},
          onFiatAmountChanged: (_) {},
          onToggleFiatInputMode: () {},
          onOpenAssetSelector: () => assetOpened = true,
          slippageLabel: '0.5%',
          confidentialReveal: 0,
          onOpenSlippage: () => slippageOpened = true,
          onContinue: () => continued = true,
          onRetryPricing: () {},
        ),
      );

      expect(tester.takeException(), isNull);
      expect(
        tester.getSize(find.byKey(const ValueKey('mobile_pay_amount_card'))),
        const Size(353, 240),
      );
      expect(
        tester
            .getRect(find.byKey(const ValueKey('mobile_pay_amount_card')))
            .top,
        16,
      );
      final card = tester.widget<DecoratedBox>(
        find
            .descendant(
              of: find.byKey(const ValueKey('mobile_pay_amount_card')),
              matching: find.byType(DecoratedBox),
            )
            .first,
      );
      // The card shares the soft lift of the mobile surfaces.
      expect(
        (card.decoration as BoxDecoration).boxShadow,
        mobileSurfaceShadows(AppThemeData.light.colors),
      );
      expect(
        (card.decoration as BoxDecoration).borderRadius,
        BorderRadius.circular(MobileAmountCard.cornerRadius),
      );
      expect(find.text('Paying in'), findsOneWidget);
      expect(find.text('USDC'), findsNWidgets(2));
      expect(find.text('Ethereum'), findsOneWidget);
      expect(find.text('Estimated:'), findsOneWidget);
      expect(find.text('1.2'), findsOneWidget);
      expect(find.text('Shielded'), findsOneWidget);

      final amountInput = tester.widget<TextField>(
        find.byKey(const ValueKey('mobile_pay_amount_input')),
      );
      expect(amountInput.controller?.text, '12');
      expect(amountInput.textAlign, TextAlign.center);
      expect(amountInput.cursorWidth, 3);
      expect(amountInput.cursorRadius, const Radius.circular(AppRadii.full));
      expect(
        amountInput.inputFormatters?.first,
        isA<CommaToDotInputFormatter>(),
      );
      expect(
        (amountInput.inputFormatters?.last as DecimalAmountInputFormatter)
            .maxFractionDigits,
        SwapAsset.usdc.decimals,
      );

      expect(
        tester.getSize(
          find.byKey(const ValueKey('mobile_pay_slippage_button')),
        ),
        // 90 plus the confidential mark's slot and gap.
        const Size(114, 50),
      );
      expect(
        tester
            .getRect(find.byKey(const ValueKey('mobile_pay_amount_actions')))
            .bottom,
        // The shared page footer gap above the bottom edge.
        closeTo(699 - kMobileFooterGap, 0.01),
      );

      await tester.tap(find.byKey(const ValueKey('mobile_pay_asset_selector')));
      await tester.tap(
        find.byKey(const ValueKey('mobile_pay_slippage_button')),
      );
      await tester.tap(
        find.byKey(const ValueKey('mobile_pay_amount_continue_button')),
      );
      expect(assetOpened, isTrue);
      expect(slippageOpened, isTrue);
      expect(continued, isTrue);
    });

    testWidgets('routes amount editing and shows zero values before input', (
      tester,
    ) async {
      final controller = TextEditingController();
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      String? tokenAmount;
      String? fiatAmount;
      var toggled = false;
      await _pumpStep(
        tester,
        MobilePayAmountStep(
          state: _amountState.copyWith(
            amountText: '',
            receiveAmountText: '',
            receiveFiatText: '',
            pricingLoading: true,
          ),
          controller: controller,
          focusNode: focusNode,
          zecAvailableZatoshi: BigInt.from(10 * 100000000),
          onAmountChanged: (value) => tokenAmount = value,
          onFiatAmountChanged: (value) => fiatAmount = value,
          onToggleFiatInputMode: () => toggled = true,
          onOpenAssetSelector: () {},
          slippageLabel: '0.5%',
          confidentialReveal: 0,
          onOpenSlippage: () {},
          onContinue: () {},
          onRetryPricing: () {},
        ),
      );

      final continueButton = tester.widget<AppButton>(
        find.byKey(const ValueKey('mobile_pay_amount_continue_button')),
      );
      expect(continueButton.onPressed, isNull);
      expect(find.text(r'$ 0'), findsOneWidget);
      expect(
        tester
            .widget<Text>(
              find.byKey(const ValueKey('mobile_pay_estimated_zec')),
            )
            .data,
        '0',
      );
      expect(
        find.byKey(const ValueKey('mobile_pay_amount_counterpart_skeleton')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('mobile_pay_estimated_skeleton')),
        findsNothing,
      );

      await tester.enterText(
        find.byKey(const ValueKey('mobile_pay_amount_input')),
        '3.5',
      );
      await tester.tap(
        find.byKey(const ValueKey('mobile_pay_amount_mode_toggle')),
      );
      expect(tokenAmount, '3.5');
      expect(fiatAmount, isNull);
      expect(toggled, isTrue);
    });

    testWidgets(
      'shows conversion skeletons and disables continue while pricing refreshes',
      (tester) async {
        final controller = TextEditingController(text: '12');
        final focusNode = FocusNode();
        addTearDown(controller.dispose);
        addTearDown(focusNode.dispose);

        await _pumpStep(
          tester,
          MobilePayAmountStep(
            state: _amountState.copyWith(pricingLoading: true),
            controller: controller,
            focusNode: focusNode,
            zecAvailableZatoshi: BigInt.from(10 * 100000000),
            onAmountChanged: (_) {},
            onFiatAmountChanged: (_) {},
            onToggleFiatInputMode: () {},
            onOpenAssetSelector: () {},
            slippageLabel: '0.5%',
            confidentialReveal: 0,
            onOpenSlippage: () {},
            onContinue: () {},
            onRetryPricing: () {},
          ),
        );

        expect(
          find.byKey(const ValueKey('mobile_pay_amount_counterpart_skeleton')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('mobile_pay_estimated_skeleton')),
          findsOneWidget,
        );
        expect(
          tester
              .widget<AppButton>(
                find.byKey(const ValueKey('mobile_pay_amount_continue_button')),
              )
              .onPressed,
          isNull,
        );
      },
    );

    testWidgets('keeps settled values during review quote loading', (
      tester,
    ) async {
      final controller = TextEditingController(text: '12');
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await _pumpStep(
        tester,
        MobilePayAmountStep(
          state: _amountState.copyWith(quoteLoading: true),
          controller: controller,
          focusNode: focusNode,
          zecAvailableZatoshi: BigInt.from(10 * 100000000),
          onAmountChanged: (_) {},
          onFiatAmountChanged: (_) {},
          onToggleFiatInputMode: () {},
          onOpenAssetSelector: () {},
          slippageLabel: '0.5%',
          confidentialReveal: 0,
          onOpenSlippage: () {},
          onContinue: () {},
          onRetryPricing: () {},
        ),
      );

      expect(
        find.byKey(const ValueKey('mobile_pay_amount_counterpart_skeleton')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('mobile_pay_estimated_skeleton')),
        findsNothing,
      );
      expect(find.text(r'$24.50'), findsOneWidget);
      expect(
        tester
            .widget<Text>(
              find.byKey(const ValueKey('mobile_pay_estimated_zec')),
            )
            .data,
        '1.2',
      );
      expect(
        tester
            .widget<AppButton>(
              find.byKey(const ValueKey('mobile_pay_amount_continue_button')),
            )
            .onPressed,
        isNull,
      );
    });

    testWidgets('blocks an unsupported Pay rail and shows its error', (
      tester,
    ) async {
      final controller = TextEditingController(text: '12');
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await _pumpStep(
        tester,
        MobilePayAmountStep(
          state: _amountState.copyWith(supportedExternalAssets: const []),
          controller: controller,
          focusNode: focusNode,
          zecAvailableZatoshi: BigInt.from(10 * 100000000),
          onAmountChanged: (_) {},
          onFiatAmountChanged: (_) {},
          onToggleFiatInputMode: () {},
          onOpenAssetSelector: () {},
          slippageLabel: '0.5%',
          confidentialReveal: 0,
          onOpenSlippage: () {},
          onContinue: () {},
          onRetryPricing: () {},
        ),
      );

      expect(
        find.text('USDC on Ethereum is not currently supported.'),
        findsOneWidget,
      );
      expect(
        tester
            .widget<AppButton>(
              find.byKey(const ValueKey('mobile_pay_amount_continue_button')),
            )
            .onPressed,
        isNull,
      );
    });
  });

  group('MobilePayRecipientStep', () {
    testWidgets('renders the flat recent and contact lists from Figma', (
      tester,
    ) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);

      await _pumpStep(
        tester,
        MobilePayRecipientStep(
          controller: controller,
          typedAddress: '',
          addressError: null,
          contacts: _contacts,
          recents: _recents,
          busy: false,
          externalAsset: SwapAsset.usdc,
          onAddressChanged: (_) {},
          onOpenScanner: () {},
          onChooseRecipient: (_) {},
          onSelectRecipient: () {},
          onAddToContacts: () {},
        ),
      );

      expect(tester.takeException(), isNull);
      expect(
        tester.getSize(
          find.byKey(const ValueKey('mobile_pay_recipient_field')),
        ),
        const Size(353, 60),
      );
      expect(find.text('Ethereum address'), findsOneWidget);
      expect(
        tester
            .getSize(find.byKey(const ValueKey('mobile_pay_recipient_qr_row')))
            .height,
        44,
      );
      expect(find.text('Scan a QR code'), findsOneWidget);
      expect(find.text('Recents'), findsOneWidget);
      expect(find.text('-1.25 USDC'), findsOneWidget);
      expect(find.text('Contacts'), findsOneWidget);
      expect(find.text('Mike'), findsOneWidget);
      expect(find.text('Alice'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('mobile_pay_recipient_continue_button')),
        findsNothing,
      );
    });

    testWidgets('empty input keeps same-address recent above contacts', (
      tester,
    ) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);

      await _pumpStep(
        tester,
        MobilePayRecipientStep(
          controller: controller,
          typedAddress: '',
          addressError: null,
          contacts: [_contacts.first],
          recents: const [
            PayRecentRecipient(address: _recipient, amountText: '1.25 USDC'),
          ],
          busy: false,
          externalAsset: SwapAsset.usdc,
          onAddressChanged: (_) {},
          onOpenScanner: () {},
          onChooseRecipient: (_) {},
          onSelectRecipient: () {},
          onAddToContacts: () {},
        ),
      );

      final recents = find.byKey(
        const ValueKey('mobile_pay_recent_recipients_section'),
      );
      final contacts = find.byKey(
        const ValueKey('mobile_pay_contacts_section'),
      );
      expect(recents, findsOneWidget);
      expect(contacts, findsOneWidget);
      expect(
        tester.getTopLeft(recents).dy,
        lessThan(tester.getTopLeft(contacts).dy),
      );
      expect(find.text('Mike'), findsNWidgets(2));
      expect(find.text('-1.25 USDC'), findsOneWidget);
    });

    testWidgets('a NEAR contact name search keeps the list', (tester) async {
      // A short NEAR name is itself a valid account, so the search must not
      // give way to the new-address notice.
      final controller = TextEditingController(text: 'ali');
      addTearDown(controller.dispose);

      await _pumpStep(
        tester,
        MobilePayRecipientStep(
          controller: controller,
          typedAddress: 'ali',
          addressError: null,
          contacts: const [
            AddressBookContact(
              id: 'near-alice',
              label: 'Alice',
              network: AddressBookNetwork.near,
              address: 'alice.near',
              profilePictureId: 'pfp-01',
              createdAtMs: 0,
              updatedAtMs: 0,
            ),
          ],
          recents: const [],
          busy: false,
          externalAsset: SwapAsset.near,
          onAddressChanged: (_) {},
          onOpenScanner: () {},
          onChooseRecipient: (_) {},
          onSelectRecipient: () {},
          onAddToContacts: () {},
        ),
      );

      expect(find.text('Alice'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('mobile_pay_new_address_notice')),
        findsNothing,
      );
    });

    testWidgets('new address shows the notice and two pinned actions', (
      tester,
    ) async {
      final controller = TextEditingController(text: _unknownRecipient);
      addTearDown(controller.dispose);

      var added = false;
      var continued = false;
      await _pumpStep(
        tester,
        MobilePayRecipientStep(
          controller: controller,
          typedAddress: _unknownRecipient,
          addressError: null,
          contacts: _contacts,
          recents: _recents,
          busy: false,
          externalAsset: SwapAsset.usdc,
          onAddressChanged: (_) {},
          onOpenScanner: () {},
          onChooseRecipient: (_) {},
          onSelectRecipient: () => continued = true,
          onAddToContacts: () => added = true,
        ),
      );

      expect(
        find.byKey(const ValueKey('mobile_pay_new_address_notice')),
        findsOneWidget,
      );
      expect(find.text('New address detected.'), findsOneWidget);
      expect(
        find.text("You haven't interacted with this address before."),
        findsOneWidget,
      );
      expect(find.text('Recents'), findsNothing);
      expect(find.text('Contacts'), findsNothing);
      expect(
        tester
            .getRect(find.byKey(const ValueKey('mobile_pay_recipient_actions')))
            .bottom,
        // The shared page footer gap above the bottom edge.
        closeTo(699 - kMobileFooterGap, 0.01),
      );

      await tester.tap(
        find.byKey(const ValueKey('mobile_pay_add_to_contacts_button')),
      );
      await tester.tap(
        find.byKey(const ValueKey('mobile_pay_recipient_continue_button')),
      );
      expect(added, isTrue);
      expect(continued, isTrue);
    });

    testWidgets('known recent address keeps one row and offers saving it', (
      tester,
    ) async {
      final controller = TextEditingController(text: _recentRecipient);
      addTearDown(controller.dispose);

      await _pumpStep(
        tester,
        MobilePayRecipientStep(
          controller: controller,
          typedAddress: _recentRecipient,
          addressError: null,
          contacts: const [],
          recents: [_recents.first],
          busy: false,
          externalAsset: SwapAsset.usdc,
          onAddressChanged: (_) {},
          onOpenScanner: () {},
          onChooseRecipient: (_) {},
          onSelectRecipient: () {},
          onAddToContacts: () {},
        ),
      );

      expect(find.text('Recents'), findsOneWidget);
      expect(find.text('-1.25 USDC'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('mobile_pay_add_to_contacts_button')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('mobile_pay_recipient_continue_button')),
        findsOneWidget,
      );
    });

    testWidgets('replaces Continue while the payment quote is loading', (
      tester,
    ) async {
      final controller = TextEditingController(text: _recentRecipient);
      addTearDown(controller.dispose);

      await _pumpStep(
        tester,
        MobilePayRecipientStep(
          controller: controller,
          typedAddress: _recentRecipient,
          addressError: null,
          contacts: const [],
          recents: [_recents.first],
          busy: true,
          externalAsset: SwapAsset.usdc,
          onAddressChanged: (_) {},
          onOpenScanner: () {},
          onChooseRecipient: (_) {},
          onSelectRecipient: () {},
          onAddToContacts: () {},
        ),
      );

      final continueButton = find.byKey(
        const ValueKey('mobile_pay_recipient_continue_button'),
      );
      expect(find.text('Fetching quote'), findsOneWidget);
      expect(find.text('Continue'), findsNothing);
      expect(tester.widget<AppButton>(continueButton).onPressed, isNull);
      final loader = find.descendant(
        of: continueButton,
        matching: find.byWidgetPredicate(
          (widget) => widget is AppIcon && widget.name == AppIcons.loader,
        ),
      );
      expect(loader, findsOneWidget);
      expect(
        tester.getCenter(loader).dx,
        lessThan(tester.getCenter(find.text('Fetching quote')).dx),
      );
      expect(
        tester
            .widget<TextField>(
              find.byKey(const ValueKey('mobile_pay_recipient_input')),
            )
            .enabled,
        isFalse,
      );
    });

    testWidgets('Continue waits with its reason as the label', (tester) async {
      final controller = TextEditingController(text: _recentRecipient);
      addTearDown(controller.dispose);

      await _pumpStep(
        tester,
        MobilePayRecipientStep(
          controller: controller,
          typedAddress: _recentRecipient,
          addressError: null,
          contacts: const [],
          recents: [_recents.first],
          busy: false,
          waitLabel: 'Waiting for sync…',
          externalAsset: SwapAsset.usdc,
          onAddressChanged: (_) {},
          onOpenScanner: () {},
          onChooseRecipient: (_) {},
          onSelectRecipient: () {},
          onAddToContacts: () {},
        ),
      );

      final continueButton = find.byKey(
        const ValueKey('mobile_pay_recipient_continue_button'),
      );
      expect(
        find.descendant(
          of: continueButton,
          matching: find.text('Waiting for sync…'),
        ),
        findsOneWidget,
      );
      expect(tester.widget<AppButton>(continueButton).onPressed, isNull);
    });

    testWidgets('shows support errors and blocks recipient continuation', (
      tester,
    ) async {
      final controller = TextEditingController(text: _recentRecipient);
      addTearDown(controller.dispose);

      await _pumpStep(
        tester,
        MobilePayRecipientStep(
          controller: controller,
          typedAddress: _recentRecipient,
          addressError: null,
          quoteError: 'USDC on Base is not currently supported.',
          contacts: const [],
          recents: [_recents.first],
          busy: false,
          enabled: false,
          externalAsset: SwapAsset.usdc,
          onAddressChanged: (_) {},
          onOpenScanner: () {},
          onChooseRecipient: (_) {},
          onSelectRecipient: () {},
          onAddToContacts: () {},
        ),
      );

      expect(
        find.text('USDC on Base is not currently supported.'),
        findsOneWidget,
      );
      expect(
        tester
            .widget<AppButton>(
              find.byKey(
                const ValueKey('mobile_pay_recipient_continue_button'),
              ),
            )
            .onPressed,
        isNull,
      );
    });

    testWidgets('blocks recipient rows on an unsupported Pay rail', (
      tester,
    ) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      PayRecipientSelection? chosen;

      await _pumpStep(
        tester,
        MobilePayRecipientStep(
          controller: controller,
          typedAddress: '',
          addressError: null,
          contacts: _contacts,
          recents: _recents,
          busy: false,
          enabled: false,
          externalAsset: SwapAsset.usdc,
          onAddressChanged: (_) {},
          onOpenScanner: () {},
          onChooseRecipient: (selection) => chosen = selection,
          onSelectRecipient: () {},
          onAddToContacts: () {},
        ),
      );

      await tester.tap(find.text('Mike'));
      await tester.tap(
        find.byKey(ValueKey('mobile_pay_recent_${_recents.first.address}')),
      );
      expect(chosen, isNull);
    });

    testWidgets('recent rows preserve same-address contact identities', (
      tester,
    ) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      final second = AddressBookContact(
        id: 'contact-duplicate',
        label: 'Second Mike',
        network: AddressBookNetwork.ethereum,
        address: _recipient,
        profilePictureId: 'pfp-03',
        createdAtMs: 1,
        updatedAtMs: 1,
      );
      PayRecipientSelection? chosen;

      await _pumpStep(
        tester,
        MobilePayRecipientStep(
          controller: controller,
          typedAddress: '',
          addressError: null,
          contacts: [_contacts.first, second],
          recents: const [
            PayRecentRecipient(address: _recipient, contactId: 'contact-1'),
            PayRecentRecipient(
              address: _recipient,
              contactId: 'contact-duplicate',
            ),
          ],
          busy: false,
          externalAsset: SwapAsset.usdc,
          onAddressChanged: (_) {},
          onOpenScanner: () {},
          onChooseRecipient: (selection) => chosen = selection,
          onSelectRecipient: () {},
          onAddToContacts: () {},
        ),
      );

      final recentSection = find.byKey(
        const ValueKey('mobile_pay_recent_recipients_section'),
      );
      expect(
        find.descendant(of: recentSection, matching: find.text('Mike')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: recentSection, matching: find.text('Second Mike')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(
          const ValueKey('mobile_pay_recent_${_recipient}_contact-duplicate'),
        ),
      );
      expect(chosen?.contactId, 'contact-duplicate');
    });

    testWidgets(
      'address filtering preserves all same-address stale recent identities',
      (tester) async {
        final controller = TextEditingController(text: _recipient);
        addTearDown(controller.dispose);

        await _pumpStep(
          tester,
          MobilePayRecipientStep(
            controller: controller,
            typedAddress: _recipient,
            addressError: null,
            contacts: const [],
            recents: const [
              PayRecentRecipient(
                address: _recipient,
                contactId: 'deleted-contact-1',
              ),
              PayRecentRecipient(
                address: _recipient,
                contactId: 'deleted-contact-2',
              ),
            ],
            busy: false,
            externalAsset: SwapAsset.usdc,
            onAddressChanged: (_) {},
            onOpenScanner: () {},
            onChooseRecipient: (_) {},
            onSelectRecipient: () {},
            onAddToContacts: () {},
          ),
        );

        expect(
          find.byKey(
            const ValueKey('mobile_pay_recent_${_recipient}_deleted-contact-1'),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(
            const ValueKey('mobile_pay_recent_${_recipient}_deleted-contact-2'),
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets('keeps duplicate-address contacts individually selectable', (
      tester,
    ) async {
      final controller = TextEditingController(text: _recipient);
      addTearDown(controller.dispose);
      final second = AddressBookContact(
        id: 'contact-duplicate',
        label: 'Second Mike',
        network: AddressBookNetwork.ethereum,
        address: _recipient,
        profilePictureId: 'pfp-03',
        createdAtMs: 1,
        updatedAtMs: 1,
      );
      PayRecipientSelection? chosen;

      await _pumpStep(
        tester,
        MobilePayRecipientStep(
          controller: controller,
          typedAddress: _recipient,
          addressError: null,
          contacts: [_contacts.first, second],
          recents: const [PayRecentRecipient(address: _recipient)],
          busy: false,
          selectedContactId: second.id,
          externalAsset: SwapAsset.usdc,
          onAddressChanged: (_) {},
          onOpenScanner: () {},
          onChooseRecipient: (selection) => chosen = selection,
          onSelectRecipient: () {},
          onAddToContacts: () {},
        ),
      );

      expect(find.text('Contacts'), findsOneWidget);
      expect(find.text('Mike'), findsOneWidget);
      expect(find.text('Second Mike'), findsOneWidget);
      expect(find.text('Recents'), findsNothing);
      expect(
        find.byKey(
          const ValueKey('mobile_pay_contact_selection_slot_contact-1'),
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(
          const ValueKey('mobile_pay_contact_selection_slot_contact-duplicate'),
        ),
        findsOneWidget,
      );
      expect(find.bySemanticsLabel('Selected contact'), findsOneWidget);

      await tester.tap(find.text('Second Mike'));
      expect(chosen?.contactId, 'contact-duplicate');
    });

    testWidgets('unique selected contact does not show a selection check', (
      tester,
    ) async {
      final controller = TextEditingController(text: _recipient);
      addTearDown(controller.dispose);

      await _pumpStep(
        tester,
        MobilePayRecipientStep(
          controller: controller,
          typedAddress: _recipient,
          addressError: null,
          contacts: [_contacts.first],
          recents: const [],
          busy: false,
          selectedContactId: _contacts.first.id,
          externalAsset: SwapAsset.usdc,
          onAddressChanged: (_) {},
          onOpenScanner: () {},
          onChooseRecipient: (_) {},
          onSelectRecipient: () {},
          onAddToContacts: () {},
        ),
      );

      expect(
        find.byKey(
          const ValueKey('mobile_pay_contact_selection_slot_contact-1'),
        ),
        findsNothing,
      );
      expect(find.bySemanticsLabel('Selected contact'), findsNothing);
    });

    testWidgets('a long recipient list fades out at the bottom edge', (
      tester,
    ) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);

      await _pumpStep(
        tester,
        MobilePayRecipientStep(
          controller: controller,
          typedAddress: '',
          addressError: null,
          contacts: [
            for (var index = 0; index < 12; index++)
              AddressBookContact(
                id: 'contact-$index',
                label: 'Contact $index',
                network: AddressBookNetwork.ethereum,
                address: '0x${index.toString().padLeft(40, '0')}',
                profilePictureId: 'pfp-01',
                createdAtMs: 0,
                updatedAtMs: 0,
              ),
          ],
          recents: _recents,
          busy: false,
          externalAsset: SwapAsset.usdc,
          onAddressChanged: (_) {},
          onOpenScanner: () {},
          onChooseRecipient: (_) {},
          onSelectRecipient: () {},
          onAddToContacts: () {},
        ),
      );
      await tester.pump();

      final fade = tester.widget<DecoratedBox>(
        find.byKey(const ValueKey('mobile_bottom_scroll_fade_layer')),
      );
      final gradient = (fade.decoration as BoxDecoration).gradient!;
      expect(gradient.colors.last.a, 1);
    });

    testWidgets('a contact name search keeps matches and hides the error', (
      tester,
    ) async {
      final controller = TextEditingController(text: 'ali');
      addTearDown(controller.dispose);

      await _pumpStep(
        tester,
        MobilePayRecipientStep(
          controller: controller,
          typedAddress: 'ali',
          addressError: 'Invalid Ethereum address',
          contacts: _contacts,
          recents: _recents,
          busy: false,
          externalAsset: SwapAsset.usdc,
          onAddressChanged: (_) {},
          onOpenScanner: () {},
          onChooseRecipient: (_) {},
          onSelectRecipient: () {},
          onAddToContacts: () {},
        ),
      );

      expect(find.text('Alice'), findsOneWidget);
      expect(find.text('Mike'), findsNothing);
      expect(find.text('Recents'), findsNothing);
      expect(
        find.byKey(const ValueKey('mobile_pay_recipient_error')),
        findsNothing,
      );
    });

    testWidgets('an address prefix shows the error without suggestions', (
      tester,
    ) async {
      final controller = TextEditingController(text: '0x11');
      addTearDown(controller.dispose);

      await _pumpStep(
        tester,
        MobilePayRecipientStep(
          controller: controller,
          typedAddress: '0x11',
          addressError: 'Invalid Ethereum address',
          contacts: _contacts,
          recents: _recents,
          busy: false,
          externalAsset: SwapAsset.usdc,
          onAddressChanged: (_) {},
          onOpenScanner: () {},
          onChooseRecipient: (_) {},
          onSelectRecipient: () {},
          onAddToContacts: () {},
        ),
      );

      expect(find.text('Mike'), findsNothing);
      expect(find.text('Contacts'), findsNothing);
      expect(
        find.byKey(const ValueKey('mobile_pay_recipient_error')),
        findsOneWidget,
      );
    });

    testWidgets('Solana recipient matching remains case-sensitive', (
      tester,
    ) async {
      final typed = _solanaRecipient.toLowerCase();
      final controller = TextEditingController(text: typed);
      addTearDown(controller.dispose);

      await _pumpStep(
        tester,
        MobilePayRecipientStep(
          controller: controller,
          typedAddress: typed,
          addressError: null,
          contacts: const [
            AddressBookContact(
              id: 'sol-contact',
              label: 'Sol friend',
              network: AddressBookNetwork.solana,
              address: _solanaRecipient,
              profilePictureId: 'pfp-01',
              createdAtMs: 0,
              updatedAtMs: 0,
            ),
          ],
          recents: const [PayRecentRecipient(address: _solanaRecipient)],
          busy: false,
          externalAsset: SwapAsset.sol,
          onAddressChanged: (_) {},
          onOpenScanner: () {},
          onChooseRecipient: (_) {},
          onSelectRecipient: () {},
          onAddToContacts: () {},
        ),
      );

      expect(
        find.byKey(const ValueKey('mobile_pay_new_address_notice')),
        findsOneWidget,
      );
      expect(find.text('Sol friend'), findsNothing);
      expect(
        find.byKey(const ValueKey('mobile_pay_add_to_contacts_button')),
        findsOneWidget,
      );
    });
  });
}

Future<void> _pumpStep(WidgetTester tester, Widget child) async {
  tester.view.physicalSize = const Size(393, 699);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      home: AppTheme(
        data: AppThemeData.light,
        child: Scaffold(body: SizedBox(width: 393, height: 699, child: child)),
      ),
    ),
  );
  await tester.pump();
}
