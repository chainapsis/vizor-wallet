import 'package:flutter/material.dart' show Material, MaterialApp, TextField;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon_hover_button.dart';
import 'package:zcash_wallet/src/core/widgets/app_profile_picture.dart';
import 'package:zcash_wallet/src/core/widgets/comma_to_dot_input_formatter.dart';
import 'package:zcash_wallet/src/core/widgets/decimal_amount_input_formatter.dart';
import 'package:zcash_wallet/src/features/address_book/models/address_book_contact.dart';
import 'package:zcash_wallet/src/features/pay/models/pay_recent_recipients.dart';
import 'package:zcash_wallet/src/features/pay/widgets/pay_add_contact_modal.dart';
import 'package:zcash_wallet/src/features/pay/widgets/pay_amount_step.dart';
import 'package:zcash_wallet/src/features/pay/widgets/pay_recipient_step.dart';
import 'package:zcash_wallet/src/features/pay/widgets/pay_review_step.dart';
import 'package:zcash_wallet/src/features/pay/widgets/pay_wizard_page.dart';
import 'package:zcash_wallet/src/features/pay/widgets/pay_wizard_stepper.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_models.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';

import '../../support/leading_decimal_input.dart';
import '../../support/app_test_fonts.dart';
import '../swap/support/test_swap_rates.dart';

const _contactAddress = '0x52908400098527886E0F7030069857D2E4169EE7';
const _recentAddress = '0x1111111111111111111111111111111111111111';
const _unknownAddress = '0x2222222222222222222222222222222222222222';
const _solanaAddress = '4Nd1mYQx4jJXAWe3zUKgnQz5pFa9qTqfjEBWWWk3tS9e';

final _contact = AddressBookContact(
  id: 'mike',
  label: 'Mike',
  network: AddressBookNetwork.ethereum,
  address: _contactAddress,
  profilePictureId: 'pfp-01',
  createdAtMs: 0,
  updatedAtMs: 0,
);

final _recentContact = AddressBookContact(
  id: 'recent-mike',
  label: 'Recent Mike',
  network: AddressBookNetwork.ethereum,
  address: _recentAddress,
  profilePictureId: 'pfp-02',
  createdAtMs: 0,
  updatedAtMs: 0,
);

Widget _harness(Widget child) {
  return MaterialApp(
    localizationsDelegates: appLocalizationsDelegates,
    home: AppTheme(
      data: AppThemeData.light,
      child: Material(
        child: SingleChildScrollView(
          child: Center(child: SizedBox(width: 396, child: child)),
        ),
      ),
    ),
  );
}

Widget _recipientStep({
  String typedAddress = '',
  AddressBookNetwork network = AddressBookNetwork.ethereum,
  String? addressError,
  List<AddressBookContact> contacts = const [],
  List<PayRecentRecipient> recents = const [],
  ValueChanged<PayRecipientSelection>? onChooseRecipient,
  VoidCallback? onSelectRecipient,
  VoidCallback? onAddToContacts,
  String? quoteError,
  bool actionsEnabled = true,
  bool busy = false,
  String? selectedContactId,
}) {
  final step = PayRecipientStep(
    controller: TextEditingController(text: typedAddress),
    typedAddress: typedAddress,
    addressError: addressError,
    network: network,
    contacts: contacts,
    recents: recents,
    busy: busy,
    enabled: actionsEnabled,
    selectedContactId: selectedContactId,
    onAddressChanged: (_) {},
    onOpenScanner: () {},
    onChooseRecipient: onChooseRecipient ?? (_) {},
  );
  final actions = PayRecipientActions(
    typedAddress: typedAddress,
    addressError: addressError,
    contacts: contacts,
    busy: busy,
    enabled: actionsEnabled,
    quoteError: quoteError,
    onSelectRecipient: onSelectRecipient ?? () {},
    onAddToContacts: onAddToContacts ?? () {},
  );
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [step, if (actions.visible) actions],
  );
}

SwapQuote _payQuote() {
  return SwapQuote.estimate(
    direction: SwapDirection.zecToExternal,
    externalAsset: SwapAsset.usdc,
    externalPerZec: testSwapRate(SwapAsset.usdc),
    mode: SwapQuoteMode.exactOutput,
    amount: 990,
  );
}

const _amountState = SwapState(
  direction: SwapDirection.zecToExternal,
  quoteMode: SwapQuoteMode.exactOutput,
  amountText: '0.25',
  receiveAmountText: '25',
  receiveFiatText: '25.00',
  destinationText: '',
  externalAsset: SwapAsset.usdc,
  reviewVisible: false,
  intents: [],
  payMode: true,
);

void main() {
  test('recipient contact lookup preserves case-sensitive addresses', () {
    final contact = AddressBookContact(
      id: 'solana',
      label: 'Solana contact',
      network: AddressBookNetwork.solana,
      address: _solanaAddress,
      profilePictureId: 'pfp-01',
      createdAtMs: 0,
      updatedAtMs: 0,
    );

    expect(
      payContactsForAddress([contact], _solanaAddress.replaceFirst('N', 'n')),
      isEmpty,
    );
  });

  testWidgets('amount input displays a leading zero and keeps the cursor', (
    tester,
  ) async {
    final controller = TextEditingController();
    final focusNode = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);
    for (final mode in SwapAmountInputMode.values) {
      await tester.pumpWidget(
        _harness(
          PayAmountStep(
            state: _amountState.copyWith(receiveAmountInputMode: mode),
            controller: controller,
            focusNode: focusNode,
            onAmountChanged: (_) {},
            onFiatAmountChanged: (_) {},
            onToggleFiatInputMode: () {},
            onOpenAssetSelector: () {},
          ),
        ),
      );
      await expectLeadingDecimalInput(
        tester,
        find.byKey(const ValueKey('pay_amount_input')),
      );
    }
  });

  group('PayAddContactModal', () {
    testWidgets('uses one generated picture for the preview and save', (
      tester,
    ) async {
      String? savedPicture;
      var generatorCalls = 0;
      await tester.pumpWidget(
        _harness(
          PayAddContactModal(
            network: AddressBookNetwork.ethereum,
            address: _unknownAddress,
            onCancel: () {},
            onSave: (_, picture) async => savedPicture = picture,
            profilePictureIdGenerator: () {
              generatorCalls += 1;
              return 'pfp-09';
            },
          ),
        ),
      );

      expect(generatorCalls, 1);
      expect(
        tester
            .widget<AppProfilePicture>(find.byType(AppProfilePicture))
            .profilePictureId,
        'pfp-09',
      );

      await tester.enterText(
        find.byKey(const ValueKey('pay_add_contact_label_field')),
        'Mike',
      );
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('pay_add_contact_save_button')),
      );
      await tester.pump();

      expect(savedPicture, 'pfp-09');
      expect(generatorCalls, 1);
    });

    testWidgets('waits for persistence and recovers from a save failure', (
      tester,
    ) async {
      var attempts = 0;
      await tester.pumpWidget(
        _harness(
          PayAddContactModal(
            network: AddressBookNetwork.ethereum,
            address: _unknownAddress,
            onCancel: () {},
            onSave: (_, _) async {
              attempts += 1;
              throw StateError('save failed');
            },
          ),
        ),
      );

      await tester.enterText(
        find.byKey(const ValueKey('pay_add_contact_label_field')),
        'Mike',
      );
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('pay_add_contact_save_button')),
      );
      await tester.pumpAndSettle();

      expect(attempts, 1);
      expect(
        find.text("Couldn't save this contact. Try again."),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('pay_add_contact_save_button')),
        findsOneWidget,
      );
    });
  });

  group('PayAmountStep', () {
    testWidgets('shows zero values without loading skeletons before input', (
      tester,
    ) async {
      final controller = TextEditingController();
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await tester.pumpWidget(
        _harness(
          PayAmountStep(
            state: _amountState.copyWith(
              amountText: '',
              receiveAmountText: '',
              receiveFiatText: '',
              pricingLoading: true,
            ),
            controller: controller,
            focusNode: focusNode,
            onAmountChanged: (_) {},
            onFiatAmountChanged: (_) {},
            onToggleFiatInputMode: () {},
            onOpenAssetSelector: () {},
          ),
        ),
      );

      expect(find.text(r'$ 0'), findsOneWidget);
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('pay_estimated_spend')))
            .data,
        '0',
      );
      expect(
        find.byKey(const ValueKey('pay_amount_counterpart_loading')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('pay_estimated_spend_loading')),
        findsNothing,
      );
    });

    testWidgets('a failed price load turns Continue into Retry', (
      tester,
    ) async {
      final controller = TextEditingController(text: '25');
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);
      final state = _amountState.copyWith(
        amountText: '',
        receiveFiatText: '',
        indicativeExternalPerZec: const {},
        pricingLoadFailed: true,
      );
      var retries = 0;

      Widget page(SwapState state) => _harness(
        Column(
          children: [
            PayAmountStep(
              state: state,
              controller: controller,
              focusNode: focusNode,
              onAmountChanged: (_) {},
              onFiatAmountChanged: (_) {},
              onToggleFiatInputMode: () {},
              onOpenAssetSelector: () {},
            ),
            PayAmountAction(
              state: state,
              onContinue: () => fail('Continue needs a price'),
              onRetryPricing: () => retries++,
            ),
          ],
        ),
      );
      await tester.pumpWidget(page(state));

      expect(find.text('--'), findsOneWidget);
      expect(find.text(r'$--'), findsOneWidget);
      expect(find.textContaining('Prices could not be loaded'), findsOneWidget);
      expect(find.text('Continue'), findsNothing);
      await tester.tap(find.text('Retry'));
      expect(retries, 1);

      // The message stays while the retry runs, and the button waits.
      await tester.pumpWidget(page(state.copyWith(pricingLoading: true)));
      // The app's buttons put the loader before the label.
      expect(
        tester
            .getCenter(
              find.byWidgetPredicate(
                (widget) => widget is AppIcon && widget.name == AppIcons.loader,
              ),
            )
            .dx,
        lessThan(tester.getCenter(find.text('Retry')).dx),
      );
      expect(find.textContaining('Prices could not be loaded'), findsOneWidget);
      await tester.tap(find.text('Retry'));
      expect(retries, 1);
    });

    testWidgets(
      'animates conversion placeholders while the pricing snapshot refreshes',
      (tester) async {
        final controller = TextEditingController(text: '25');
        final focusNode = FocusNode();
        addTearDown(controller.dispose);
        addTearDown(focusNode.dispose);

        await tester.pumpWidget(
          _harness(
            PayAmountStep(
              state: _amountState.copyWith(pricingLoading: true),
              controller: controller,
              focusNode: focusNode,
              onAmountChanged: (_) {},
              onFiatAmountChanged: (_) {},
              onToggleFiatInputMode: () {},
              onOpenAssetSelector: () {},
            ),
          ),
        );

        expect(
          find.byKey(const ValueKey('pay_amount_counterpart_loading')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('pay_estimated_spend_loading')),
          findsOneWidget,
        );
        final firstPainter = tester
            .widget<CustomPaint>(
              find.descendant(
                of: find.byKey(
                  const ValueKey('pay_amount_counterpart_loading'),
                ),
                matching: find.byType(CustomPaint),
              ),
            )
            .painter;

        await tester.pump(const Duration(milliseconds: 100));

        final nextPainter = tester
            .widget<CustomPaint>(
              find.descendant(
                of: find.byKey(
                  const ValueKey('pay_amount_counterpart_loading'),
                ),
                matching: find.byType(CustomPaint),
              ),
            )
            .painter;
        expect(identical(firstPainter, nextPainter), isFalse);
      },
    );

    testWidgets('does not use review quote loading for amount placeholders', (
      tester,
    ) async {
      final controller = TextEditingController(text: '25');
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await tester.pumpWidget(
        _harness(
          PayAmountStep(
            state: _amountState.copyWith(quoteLoading: true),
            controller: controller,
            focusNode: focusNode,
            onAmountChanged: (_) {},
            onFiatAmountChanged: (_) {},
            onToggleFiatInputMode: () {},
            onOpenAssetSelector: () {},
          ),
        ),
      );

      expect(
        find.byKey(const ValueKey('pay_amount_counterpart_loading')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('pay_estimated_spend_loading')),
        findsNothing,
      );
      expect(find.text(r'$25.00'), findsOneWidget);
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('pay_estimated_spend')))
            .data,
        '0.25',
      );
    });

    testWidgets('matches the desktop amount card geometry and typography', (
      tester,
    ) async {
      final controller = TextEditingController(text: '25');
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await tester.pumpWidget(
        _harness(
          PayAmountStep(
            state: _amountState,
            controller: controller,
            focusNode: focusNode,
            onAmountChanged: (_) {},
            onFiatAmountChanged: (_) {},
            onToggleFiatInputMode: () {},
            onOpenAssetSelector: () {},
          ),
        ),
      );

      expect(
        tester.getSize(find.byKey(const ValueKey('pay_amount_card'))).height,
        316,
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('pay_amount_step'))).height,
        416,
      );
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('pay_amount_input')))
            .style
            ?.fontSize,
        AppTypography.displayLarge.fontSize,
      );
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('pay_amount_input')))
            .textAlign,
        TextAlign.start,
      );
      final amountFormatters = tester
          .widget<TextField>(find.byKey(const ValueKey('pay_amount_input')))
          .inputFormatters!;
      expect(amountFormatters.first, isA<CommaToDotInputFormatter>());
      expect(
        (amountFormatters.last as DecimalAmountInputFormatter)
            .maxFractionDigits,
        SwapAsset.usdc.decimals,
      );
      final amountInputRow = tester.widget<Row>(
        find.byKey(const ValueKey('pay_amount_input_row')),
      );
      expect(amountInputRow.crossAxisAlignment, CrossAxisAlignment.baseline);
      expect(amountInputRow.textBaseline, TextBaseline.alphabetic);
      expect(
        tester
            .widget<Padding>(
              find.byKey(const ValueKey('pay_amount_input_padding')),
            )
            .padding,
        const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.xs,
        ),
      );
      final assetSelector = find.byKey(const ValueKey('pay_asset_selector'));
      expect(
        find.descendant(
          of: assetSelector,
          matching: find.byWidgetPredicate(
            (widget) => widget is AppIcon && widget.name == AppIcons.expand,
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: assetSelector,
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is AppIcon &&
                widget.name == AppIcons.doubleArrowVertical,
          ),
        ),
        findsNothing,
      );
    });

    testWidgets('uses the fixed-width action and shared validation contract', (
      tester,
    ) async {
      var continued = false;
      await tester.pumpWidget(
        _harness(
          Center(
            child: PayAmountAction(
              state: _amountState,
              onContinue: () => continued = true,
              onRetryPricing: () {},
            ),
          ),
        ),
      );

      expect(
        tester
            .getSize(find.byKey(const ValueKey('pay_amount_continue_button')))
            .width,
        196,
      );
      await tester.tap(
        find.byKey(const ValueKey('pay_amount_continue_button')),
      );
      expect(continued, isTrue);
    });

    testWidgets('a failed token list blocks the amount step', (tester) async {
      await tester.pumpWidget(
        _harness(
          Center(
            child: PayAmountAction(
              state: _amountState.copyWith(
                supportedAssetsError: const SwapFailureMessage(
                  SwapFailureOperation.tokenList,
                  SwapFailureCategory.torBlocked,
                  surface: SwapFailureSurface.pay,
                ),
              ),
              onContinue: () {},
              onRetryPricing: () {},
            ),
          ),
        ),
      );

      expect(
        tester
            .widget<AppButton>(
              find.byKey(const ValueKey('pay_amount_continue_button')),
            )
            .onPressed,
        isNull,
      );
    });

    testWidgets('long quote errors wrap without ellipsis', (tester) async {
      final controller = TextEditingController(text: '25');
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await tester.pumpWidget(
        _harness(
          PayAmountStep(
            state: _amountState.copyWith(
              quoteError: const SwapFailureMessage(
                SwapFailureOperation.quote,
                SwapFailureCategory.invalidRouteOrAddress,
              ),
            ),
            controller: controller,
            focusNode: focusNode,
            onAmountChanged: (_) {},
            onFiatAmountChanged: (_) {},
            onToggleFiatInputMode: () {},
            onOpenAssetSelector: () {},
          ),
        ),
      );

      final error = tester.widget<Text>(
        find.byKey(const ValueKey('pay_amount_error')),
      );
      expect(error.maxLines, isNull);
      expect(error.overflow, isNull);
    });
  });

  group('PayWizardStepper', () {
    testWidgets('marks completed, active, and upcoming steps', (tester) async {
      var tapped = -1;
      await tester.pumpWidget(
        _harness(
          PayWizardStepper(currentIndex: 1, onStepSelected: (i) => tapped = i),
        ),
      );

      expect(find.text('Amount'), findsOneWidget);
      expect(find.text('Recipient'), findsOneWidget);
      expect(find.text('Review'), findsOneWidget);
      // Completed step renders a check instead of its number.
      expect(find.text('1'), findsNothing);
      expect(find.text('2'), findsOneWidget);
      expect(find.text('3'), findsOneWidget);
      final activeIcon = tester.widget<Container>(
        find.byKey(const ValueKey('pay_wizard_step_icon_1')),
      );
      expect(
        (activeIcon.decoration! as BoxDecoration).color,
        AppThemeData.light.colors.background.raised,
      );

      await tester.tap(find.byKey(const ValueKey('pay_wizard_step_back_0')));
      expect(tapped, 0);
    });

    testWidgets('does not make upcoming steps tappable', (tester) async {
      await tester.pumpWidget(
        _harness(PayWizardStepper(currentIndex: 0, onStepSelected: (_) {})),
      );
      expect(
        find.byKey(const ValueKey('pay_wizard_step_back_1')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('pay_wizard_step_back_2')),
        findsNothing,
      );
    });
  });

  group('PayRecipientStep', () {
    testWidgets('empty input keeps contact and distinct recent sections', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          _recipientStep(
            contacts: [_contact],
            recents: const [
              PayRecentRecipient(
                address: _recentAddress,
                amountText: '-24 USDC',
              ),
            ],
          ),
        ),
      );

      expect(
        find.byKey(const ValueKey('pay_recent_recipients_card')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('pay_contacts_card')), findsOneWidget);
      expect(find.text('Mike'), findsOneWidget);
      expect(find.text('-24 USDC'), findsOneWidget);
      final userIcon = tester.widget<AppIcon>(
        find.descendant(
          of: find.byKey(const ValueKey('pay_recipient_search_field')),
          matching: find.byWidgetPredicate(
            (widget) => widget is AppIcon && widget.name == AppIcons.user,
          ),
        ),
      );
      expect(userIcon.color, AppThemeData.light.colors.icon.regular);
      final scanButton = tester.widget<AppIconHoverButton>(
        find.byKey(const ValueKey('pay_recipient_scan_button')),
      );
      expect(scanButton.iconColor, AppThemeData.light.colors.icon.regular);
      expect(
        find.byKey(const ValueKey('pay_select_recipient_button')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('pay_add_to_contacts_button')),
        findsNothing,
      );
    });

    testWidgets('empty input keeps same-address recent above contacts', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          _recipientStep(
            contacts: [_recentContact],
            recents: const [
              PayRecentRecipient(
                address: _recentAddress,
                amountText: '-24 USDC',
              ),
            ],
          ),
        ),
      );

      final recents = find.byKey(const ValueKey('pay_recent_recipients_card'));
      final contacts = find.byKey(const ValueKey('pay_contacts_card'));
      expect(recents, findsOneWidget);
      expect(contacts, findsOneWidget);
      expect(
        tester.getTopLeft(recents).dy,
        lessThan(tester.getTopLeft(contacts).dy),
      );
      expect(find.text('Recent Mike'), findsNWidgets(2));
      expect(find.text('-24 USDC'), findsOneWidget);
    });

    testWidgets('contact match filters to the contact and hides add action', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          _recipientStep(
            typedAddress: _contactAddress,
            contacts: [_contact],
            recents: const [PayRecentRecipient(address: _recentAddress)],
          ),
        ),
      );

      expect(find.byKey(const ValueKey('pay_contacts_card')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('pay_recent_recipients_card')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('pay_add_to_contacts_button')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('pay_select_recipient_button')),
        findsOneWidget,
      );
    });

    testWidgets('recents match keeps the recent row and offers add action', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          _recipientStep(
            typedAddress: _recentAddress,
            contacts: [_contact],
            recents: const [PayRecentRecipient(address: _recentAddress)],
          ),
        ),
      );

      expect(
        find.byKey(const ValueKey('pay_recent_recipients_card')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('pay_contacts_card')), findsNothing);
      expect(
        find.byKey(const ValueKey('pay_add_to_contacts_button')),
        findsOneWidget,
      );
    });

    testWidgets('shows the app spinner while the payment quote is loading', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          _recipientStep(
            typedAddress: _recentAddress,
            recents: const [PayRecentRecipient(address: _recentAddress)],
            busy: true,
          ),
        ),
      );

      final selectButton = find.byKey(
        const ValueKey('pay_select_recipient_button'),
      );
      final loader = find.descendant(
        of: selectButton,
        matching: find.byWidgetPredicate(
          (widget) => widget is AppIcon && widget.name == AppIcons.loader,
        ),
      );

      expect(find.text('Fetching quote'), findsOneWidget);
      expect(tester.widget<AppButton>(selectButton).onPressed, isNull);
      expect(loader, findsOneWidget);
      expect(
        tester.getCenter(loader).dx,
        lessThan(tester.getCenter(find.text('Fetching quote')).dx),
      );
    });

    testWidgets('contact result wins over same-address recent history', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          _recipientStep(
            typedAddress: 'recent mike',
            addressError: 'Not a valid Ethereum address.',
            contacts: [_recentContact],
            recents: const [
              PayRecentRecipient(
                address: _recentAddress,
                amountText: '-24 USDC',
              ),
            ],
          ),
        ),
      );

      expect(
        find.byKey(const ValueKey('pay_recent_recipients_card')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('pay_contacts_card')), findsOneWidget);
      expect(find.text('Recent Mike'), findsOneWidget);
      expect(find.text('-24 USDC'), findsNothing);
      expect(find.text('Not a valid Ethereum address.'), findsNothing);
      expect(
        find.byKey(const ValueKey('pay_select_recipient_button')),
        findsNothing,
      );
    });

    testWidgets('exact address prefers its saved contact over recent history', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          _recipientStep(
            typedAddress: _recentAddress,
            contacts: [_recentContact],
            recents: const [
              PayRecentRecipient(
                address: _recentAddress,
                amountText: '-24 USDC',
              ),
            ],
          ),
        ),
      );

      expect(
        find.byKey(const ValueKey('pay_recent_recipients_card')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('pay_contacts_card')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('pay_add_to_contacts_button')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('pay_select_recipient_button')),
        findsOneWidget,
      );
    });

    testWidgets('unknown valid address shows the new-address notice', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          _recipientStep(
            typedAddress: _unknownAddress,
            contacts: [_contact],
            recents: const [PayRecentRecipient(address: _recentAddress)],
          ),
        ),
      );

      expect(
        find.byKey(const ValueKey('pay_recipient_new_address_notice')),
        findsOneWidget,
      );
      expect(find.text('New address detected.'), findsOneWidget);
      expect(
        find.text("You haven't interacted with this address before."),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('pay_add_to_contacts_button')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('pay_select_recipient_button')),
        findsOneWidget,
      );
    });

    testWidgets('an address end finds the contact and hides the error', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          _recipientStep(
            typedAddress: '9EE7',
            addressError: 'Not a valid Ethereum address.',
            contacts: [_contact],
            recents: const [PayRecentRecipient(address: _recentAddress)],
          ),
        ),
      );

      expect(find.byKey(const ValueKey('pay_contacts_card')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('pay_recent_recipients_card')),
        findsNothing,
      );
      expect(find.text('Not a valid Ethereum address.'), findsNothing);
    });

    testWidgets('a bare 0x prefix lists nothing and shows the error', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          _recipientStep(
            typedAddress: '0x',
            addressError: 'Not a valid Ethereum address.',
            contacts: [_contact],
            recents: const [PayRecentRecipient(address: _recentAddress)],
          ),
        ),
      );

      expect(find.byKey(const ValueKey('pay_contacts_card')), findsNothing);
      expect(find.text('Not a valid Ethereum address.'), findsOneWidget);
    });

    testWidgets('invalid address disables continue and shows the error', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          _recipientStep(
            typedAddress: 'nonsense',
            addressError: 'Not a valid Ethereum address.',
          ),
        ),
      );

      expect(find.text('Not a valid Ethereum address.'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('pay_select_recipient_button')),
        findsNothing,
      );
    });

    testWidgets('quote failures stay visible beside the recipient actions', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          _recipientStep(
            typedAddress: _unknownAddress,
            quoteError: 'Unable to fetch a quote. Try again.',
          ),
        ),
      );

      expect(
        find.byKey(const ValueKey('pay_recipient_quote_error')),
        findsOneWidget,
      );
      expect(find.text('Unable to fetch a quote. Try again.'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('pay_select_recipient_button')),
        findsOneWidget,
      );
    });

    testWidgets('long quote errors use the content width and wrap fully', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          _recipientStep(
            typedAddress: _unknownAddress,
            quoteError:
                'This route or address was rejected.\n'
                'Edit the details and request a new quote.',
          ),
        ),
      );

      final errorFinder = find.byKey(
        const ValueKey('pay_recipient_quote_error'),
      );
      final error = tester.widget<Text>(errorFinder);
      expect(tester.getSize(errorFinder).width, PayWizardPage.innerWidth);
      expect(error.maxLines, isNull);
      expect(error.overflow, isNull);
    });

    testWidgets('unsupported asset disables recipient review with an error', (
      tester,
    ) async {
      var reviewRequested = false;
      var addRequested = false;
      await tester.pumpWidget(
        _harness(
          _recipientStep(
            typedAddress: _unknownAddress,
            quoteError: 'USDC on Base is not currently supported.',
            actionsEnabled: false,
            onSelectRecipient: () => reviewRequested = true,
            onAddToContacts: () => addRequested = true,
          ),
        ),
      );

      expect(
        find.text('USDC on Base is not currently supported.'),
        findsOneWidget,
      );
      final button = tester.widget<AppButton>(
        find.byKey(const ValueKey('pay_select_recipient_button')),
      );
      expect(button.onPressed, isNull);
      await tester.tap(
        find.byKey(const ValueKey('pay_add_to_contacts_button')),
      );
      expect(addRequested, isTrue);
      expect(reviewRequested, isFalse);
    });

    testWidgets('unsupported asset disables recipient rows', (tester) async {
      PayRecipientSelection? chosen;
      await tester.pumpWidget(
        _harness(
          _recipientStep(
            contacts: [_contact],
            recents: const [PayRecentRecipient(address: _recentAddress)],
            actionsEnabled: false,
            onChooseRecipient: (selection) => chosen = selection,
          ),
        ),
      );

      await tester.tap(find.text('Mike'));
      await tester.tap(
        find.byKey(const ValueKey('pay_recent_$_recentAddress')),
      );
      expect(chosen, isNull);
    });

    testWidgets('row selection returns the exact contact identity', (
      tester,
    ) async {
      PayRecipientSelection? chosen;
      await tester.pumpWidget(
        _harness(
          _recipientStep(
            typedAddress: _contactAddress,
            contacts: [_contact],
            onChooseRecipient: (selection) => chosen = selection,
          ),
        ),
      );

      await tester.tap(find.text('Mike'));
      expect(chosen?.address, _contactAddress);
      expect(chosen?.contactId, _contact.id);
    });

    testWidgets('recent row selection returns an address-only recipient', (
      tester,
    ) async {
      PayRecipientSelection? chosen;
      await tester.pumpWidget(
        _harness(
          _recipientStep(
            recents: const [PayRecentRecipient(address: _recentAddress)],
            onChooseRecipient: (selection) => chosen = selection,
          ),
        ),
      );

      await tester.tap(
        find.byKey(const ValueKey('pay_recent_$_recentAddress')),
      );
      expect(chosen?.address, _recentAddress);
      expect(chosen?.contactId, isNull);
    });

    testWidgets('recent rows preserve same-address contact identities', (
      tester,
    ) async {
      final second = AddressBookContact(
        id: 'second-mike',
        label: 'Second Mike',
        network: _contact.network,
        address: _contact.address,
        profilePictureId: 'pfp-02',
        createdAtMs: 1,
        updatedAtMs: 1,
      );
      PayRecipientSelection? chosen;

      await tester.pumpWidget(
        _harness(
          _recipientStep(
            contacts: [_contact, second],
            recents: const [
              PayRecentRecipient(address: _contactAddress, contactId: 'mike'),
              PayRecentRecipient(
                address: _contactAddress,
                contactId: 'second-mike',
              ),
            ],
            onChooseRecipient: (selection) => chosen = selection,
          ),
        ),
      );

      final recentCard = find.byKey(
        const ValueKey('pay_recent_recipients_card'),
      );
      expect(
        find.descendant(of: recentCard, matching: find.text('Mike')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: recentCard, matching: find.text('Second Mike')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('pay_recent_${_contactAddress}_second-mike')),
      );
      expect(chosen?.contactId, 'second-mike');
    });

    testWidgets('duplicate-address contacts remain individually selectable', (
      tester,
    ) async {
      final duplicate = _contact.copyWith(label: 'Second Mike');
      final second = AddressBookContact(
        id: 'second-mike',
        label: duplicate.label,
        network: duplicate.network,
        address: duplicate.address,
        profilePictureId: duplicate.profilePictureId,
        createdAtMs: duplicate.createdAtMs,
        updatedAtMs: duplicate.updatedAtMs,
      );
      PayRecipientSelection? chosen;

      await tester.pumpWidget(
        _harness(
          _recipientStep(
            typedAddress: _contactAddress,
            contacts: [_contact, second],
            recents: const [PayRecentRecipient(address: _contactAddress)],
            selectedContactId: second.id,
            onChooseRecipient: (selection) => chosen = selection,
          ),
        ),
      );

      expect(find.byKey(const ValueKey('pay_contacts_card')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('pay_recent_recipients_card')),
        findsNothing,
      );
      expect(find.text('Mike'), findsOneWidget);
      expect(find.text('Second Mike'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('pay_contact_selection_slot_mike')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('pay_contact_selection_slot_second-mike')),
        findsOneWidget,
      );
      expect(find.bySemanticsLabel('Selected contact'), findsOneWidget);

      await tester.tap(find.text('Second Mike'));
      expect(chosen?.contactId, 'second-mike');
    });

    testWidgets('unique selected contact does not show a selection check', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          _recipientStep(
            typedAddress: _contactAddress,
            contacts: [_contact],
            selectedContactId: _contact.id,
          ),
        ),
      );

      expect(
        find.byKey(const ValueKey('pay_contact_selection_slot_mike')),
        findsNothing,
      );
      expect(find.bySemanticsLabel('Selected contact'), findsNothing);
    });
  });

  group('PayReviewStep', () {
    Widget reviewStep({
      AddressBookContact? contact,
      String? expiresInText = '1:30',
      bool expired = false,
      bool starting = false,
      String? startBlockedReason,
      VoidCallback? onConfirm,
      VoidCallback? onReviewAgain,
    }) {
      return PayReviewStep(
        quote: _payQuote(),
        recipientAddress: _contactAddress,
        recipientContact: contact,
        payingFiatText: r'$100.10',
        convertedFiatText: r'$100.10',
        expiresInText: expiresInText,
        expired: expired,
        starting: starting,
        startBlockedReason: startBlockedReason,
        startError: null,
        onShowFullAddress: () {},
        onConfirm: onConfirm ?? () {},
        onReviewAgain: onReviewAgain ?? () {},
      );
    }

    testWidgets('shows paying, recipient, countdown, and converted rows', (
      tester,
    ) async {
      // The heights below are the Figma ones, measured with the app's fonts;
      // the test font's full-em glyphs would push the full-address action
      // onto its own line.
      await tester.runAsync(loadAppTestFonts);
      await tester.pumpWidget(_harness(reviewStep(contact: _contact)));

      expect(find.text('Paying'), findsOneWidget);
      expect(find.text('To'), findsOneWidget);
      expect(find.text('Mike'), findsOneWidget);
      expect(find.text('Converted amount'), findsOneWidget);
      expect(find.textContaining('Quote expires in'), findsOneWidget);
      expect(find.textContaining('1:30'), findsOneWidget);
      expect(
        tester.getSize(find.byKey(const ValueKey('pay_review_step'))).height,
        428,
      );
    });

    testWidgets('unknown recipient shows the wallet placeholder copy', (
      tester,
    ) async {
      await tester.pumpWidget(_harness(reviewStep()));
      expect(find.text('Unknown address'), findsOneWidget);
    });

    testWidgets('show full address delegates to the screen overlay', (
      tester,
    ) async {
      var opened = false;
      await tester.pumpWidget(
        _harness(
          PayReviewStep(
            quote: _payQuote(),
            recipientAddress: _contactAddress,
            recipientContact: null,
            payingFiatText: r'$100.10',
            convertedFiatText: r'$100.10',
            expiresInText: '1:30',
            expired: false,
            starting: false,
            startBlockedReason: null,
            startError: null,
            onShowFullAddress: () => opened = true,
            onConfirm: () {},
            onReviewAgain: () {},
          ),
        ),
      );

      expect(find.text(_contactAddress), findsNothing);
      await tester.tap(
        find.byKey(const ValueKey('pay_review_show_full_address')),
      );
      expect(opened, isTrue);
    });

    testWidgets('expired quote uses refresh treatment', (tester) async {
      var reviewedAgain = false;
      await tester.pumpWidget(
        _harness(
          Column(
            children: [
              reviewStep(expired: true),
              PayReviewAction(
                expired: true,
                starting: false,
                startBlockedReason: null,
                onConfirm: () {},
                onReviewAgain: () => reviewedAgain = true,
              ),
            ],
          ),
        ),
      );

      expect(find.text('Quote expired'), findsOneWidget);
      expect(
        tester
            .widget<Opacity>(
              find.byKey(const ValueKey('pay_review_converted_opacity')),
            )
            .opacity,
        0.5,
      );
      await tester.tap(find.text('Refresh the quote'));
      expect(reviewedAgain, isTrue);
    });

    testWidgets('blocked start disables the CTA with the balance label', (
      tester,
    ) async {
      var confirmed = false;
      await tester.pumpWidget(
        _harness(
          Column(
            children: [
              reviewStep(startBlockedReason: 'not enough'),
              PayReviewAction(
                expired: false,
                starting: false,
                startBlockedReason: 'not enough',
                onConfirm: () => confirmed = true,
                onReviewAgain: () {},
              ),
            ],
          ),
        ),
      );

      expect(find.text('not enough'), findsOneWidget);
      await tester.tap(find.text('Not enough ZEC'), warnIfMissed: false);
      expect(confirmed, isFalse);
    });
  });
}
