@Tags(['mobile'])
library;

import 'package:flutter/material.dart' show MaterialApp, Tooltip;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/formatting/address_display.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/features/activity/screens/mobile/mobile_swap_activity_detail_screen.dart';
import 'package:zcash_wallet/src/features/address_book/models/address_book_contact.dart';
import 'package:zcash_wallet/src/features/address_book/providers/address_book_provider.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_activity_status_mapper.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_models.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_status_presentation.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_state_provider.dart';
import 'package:zcash_wallet/src/features/swap/widgets/mobile/mobile_swap_review_header.dart';
import 'package:zcash_wallet/src/features/swap/widgets/mobile/mobile_swap_status_content.dart';
import 'package:zcash_wallet/src/features/swap/widgets/swap_activity_panel.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;
import 'package:zcash_wallet/src/core/l10n/app_language.dart';

import '../../fakes/fake_sync_notifier.dart';
import '../../figma_compare/figma_compare_font_loader.dart';
import '../../support/test_l10n.dart';

const _recipient = '0x12351aBcDeF01234567890123456789076123';

Widget _harness(
  Widget child, {
  AppThemeData theme = AppThemeData.light,
  bool scroll = true,
  double width = 393,
  double textScale = 1,
  bool animate = false,
}) {
  return MaterialApp(
    localizationsDelegates: appLocalizationsDelegates,
    builder: (_, navigator) => AppTheme(data: theme, child: navigator!),
    home: Directionality(
      textDirection: TextDirection.ltr,
      child: MediaQuery(
        data: MediaQueryData(
          size: Size(width, 852),
          textScaler: TextScaler.linear(textScale),
          disableAnimations: !animate,
        ),
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: width,
            height: 852,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: scroll ? SingleChildScrollView(child: child) : child,
            ),
          ),
        ),
      ),
    ),
  );
}

MobileSwapReviewHeaderRow _unusedRow() => MobileSwapReviewHeaderRow(
  label: "You're receiving",
  amountText: '4.125 ZEC',
  asset: SwapAsset.zec,
);

SwapActivityStatusPresentation _presentation({
  required bool completed,
  bool confidential = false,
}) {
  return SwapActivityStatusPresentation(
    title: completed ? 'Payment complete' : 'Payment in progress',
    payAsset: SwapAsset.zec,
    receiveAsset: SwapAsset.usdc,
    payFiatText: r'$250.12',
    receiveFiatText: r'$250.12',
    payAmountText: '4.125 ZEC',
    receiveAmountText: '990 USDC',
    payStatus: PayActivityStatusPresentation(
      phase: completed
          ? PayActivityStatusPhase.completed
          : PayActivityStatusPhase.inProgress,
      timestampText: 'May 20, 2026 13:20',
      txIdText: '0123123124512512',
      txIdUri: confidential
          ? null
          : Uri.parse('https://explorer.near-intents.org/transactions/1'),
      txIdCopyText: '0123123124512512',
      convertedFromText: '4.125 ZEC',
      transactionFeeText: '0.0001 ZEC',
    ),
    badgeKind: completed
        ? SwapStatusBadgeKind.completed
        : SwapStatusBadgeKind.liveQuote,
    progressIndex: completed ? 3 : 1,
    steps: const [],
    details: const [
      SwapStatusDetailRowData(
        label: 'Network + conversion fees',
        value: '0.0125 ZEC',
        help: true,
      ),
    ],
    progressTabLabel: 'Payment progress',
    paymentMode: true,
    showTabs: !completed,
  );
}

Widget _content({required bool completed, bool confidential = false}) {
  return MobileSwapStatusContent(
    presentation: _presentation(
      completed: completed,
      confidential: confidential,
    ),
    paymentHeader: MobilePayStatusHeader(
      asset: SwapAsset.usdc,
      amountText: '990 USDC',
      fiatText: r'$250.12',
      recipientAddress: _recipient,
      label: completed ? 'You paid' : "You're paying",
      recipientName: 'Mike',
      recipientProfilePictureId: 'pfp-08',
    ),
    payHeaderRow: _unusedRow(),
    receiveHeaderRow: _unusedRow(),
    activeTab: SwapStatusTab.details,
    detailsExpanded: false,
    onTabChanged: (_) {},
    onToggleDetails: () {},
  );
}

void main() {
  testWidgets('confidential Pay copies the tx id instead of linking it', (
    tester,
  ) async {
    await tester.pumpWidget(_harness(_content(completed: true)));
    await tester.pump();
    expect(_appIcon(AppIcons.arrowTopRight), findsOneWidget);
    final standardCopyIcons = _appIcon(AppIcons.copy).evaluate().length;

    await tester.pumpWidget(
      _harness(_content(completed: true, confidential: true)),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(_appIcon(AppIcons.arrowTopRight), findsNothing);
    expect(_appIcon(AppIcons.copy).evaluate().length, standardCopyIcons + 1);
  });

  testWidgets('scaled Pay headers and detail labels remain fully readable', (
    tester,
  ) async {
    await loadFigmaCompareFonts();
    for (final width in [320.0, 393.0]) {
      await tester.pumpWidget(
        _harness(_content(completed: false), width: width, textScale: 1.3),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      final header = tester.getRect(
        find.byKey(const ValueKey('mobile_pay_status_header')),
      );
      for (final text in ['990 USDC', 'Full address', 'Converted from']) {
        final target = find.text(text);
        final paragraph = tester.renderObject<RenderParagraph>(target);
        expect(paragraph.didExceedMaxLines, isFalse, reason: text);
        expect(
          paragraph.size.height,
          greaterThanOrEqualTo(
            paragraph.getMaxIntrinsicHeight(paragraph.size.width) - 0.1,
          ),
          reason: text,
        );
      }
      expect(
        tester.getRect(find.text('Full address')).bottom,
        lessThanOrEqualTo(header.bottom),
      );
    }
  });

  testWidgets('paying uses payment asset and recipient status layout', (
    tester,
  ) async {
    await tester.pumpWidget(_harness(_content(completed: false)));
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.text("You're paying"), findsOneWidget);
    expect(find.text('990 USDC'), findsOneWidget);
    expect(find.text(r'$250.12'), findsOneWidget);
    expect(find.text('To'), findsOneWidget);
    expect(find.text('Mike'), findsOneWidget);
    expect(find.text(truncatedAddress(_recipient)), findsOneWidget);
    expect(find.text('Full address'), findsOneWidget);
    expect(find.text('Payment progress'), findsOneWidget);
    expect(find.text('Transaction details'), findsOneWidget);
    expect(find.text('In progress'), findsOneWidget);
    expect(find.text('Timestamp'), findsOneWidget);
    expect(find.text('Tx ID'), findsOneWidget);
    expect(find.text('Converted from'), findsOneWidget);
    expect(find.text('Tx fee'), findsOneWidget);
    expect(find.text('0.0001 ZEC'), findsOneWidget);
    expect(find.text('0.0125 ZEC'), findsNothing);
    expect(_tooltipWithMessage(testL10n.txFeeHelpTooltip), findsOneWidget);
    expect(find.text("You're receiving"), findsNothing);

    expect(
      tester.getSize(find.byKey(const ValueKey('mobile_pay_status_header'))),
      const Size(361, 252),
    );
    expect(
      tester
          .getSize(find.byKey(const ValueKey('mobile_swap_status_card')))
          .width,
      361,
    );

    final statusLabel = tester.widget<Text>(find.text('Status'));
    final statusValue = tester.widget<Text>(find.text('In progress'));
    expect(statusLabel.style?.fontSize, AppTypography.labelLarge.fontSize);
    expect(statusLabel.style?.fontWeight, AppTypography.labelLarge.fontWeight);
    expect(statusValue.style?.fontSize, AppTypography.labelLarge.fontSize);
    expect(statusValue.style?.fontWeight, FontWeight.w500);
    expect(statusValue.style?.color, AppThemeData.light.colors.text.primary);

    final statusRowRect = tester.getRect(
      find.byKey(const ValueKey('mobile_pay_status_row')),
    );
    final statusValueRect = tester.getRect(
      find.byKey(const ValueKey('mobile_pay_status_value')),
    );
    expect(
      statusValueRect.right,
      closeTo(statusRowRect.right - AppSpacing.xxs, 0.01),
      reason: 'the icon and status copy must be pinned to the right edge',
    );

    final detailLabels = ['Timestamp', 'Tx ID', 'Converted from', 'Tx fee'];
    for (final label in detailLabels) {
      final labelText = tester.widget<Text>(find.text(label));
      expect(
        labelText.style?.fontSize,
        AppTypography.labelLarge.fontSize,
        reason: '$label should use the Pay detail label token',
      );
    }

    expect(
      tester.widget<AppIcon>(_appIcon(AppIcons.loader)).color,
      AppThemeData.light.colors.icon.regular,
    );
    expect(
      tester.widget<AppIcon>(_appIcon(AppIcons.arrowTopRight)).color,
      AppThemeData.light.colors.icon.muted,
    );
    expect(
      tester.widget<AppIcon>(_appIcon(AppIcons.shieldKeyhole)).color,
      AppThemeData.light.colors.icon.accent,
    );
    expect(
      tester.widget<AppIcon>(_appIcon(AppIcons.help)).color,
      AppThemeData.light.colors.icon.muted,
    );
  });

  testWidgets('paid keeps the Figma card offset and dark theme tokens', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(_content(completed: true), theme: AppThemeData.dark),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.text('Completed'), findsOneWidget);
    expect(find.text('You paid'), findsOneWidget);
    expect(find.text('Payment progress'), findsNothing);
    expect(find.text('Transaction details'), findsNothing);

    final header = tester.getRect(
      find.byKey(const ValueKey('mobile_pay_status_header')),
    );
    final card = tester.getRect(
      find.byKey(const ValueKey('mobile_swap_status_card')),
    );
    expect(card.top - header.bottom, 76);
  });

  testWidgets('refunded Pay keeps its amount header and refund evidence', (
    tester,
  ) async {
    final intent = _intent(
      status: SwapIntentStatus.refunded,
      depositTxHash: null,
      originChainTxHash: 'provider-origin-txid',
      providerRefundInfo: const SwapProviderRefundInfo(
        depositedAmountText: '4.125 ZEC',
        refundedAmountText: '4.100 ZEC',
      ),
    ).copyWith(oneClickRefundTo: 'u1refund-address');
    final presentation = swapActivityStatusPresentationForIntent(
      testL10n,
      _state(),
      intent,
    );

    await tester.pumpWidget(
      _harness(
        MobileSwapStatusContent(
          presentation: presentation,
          paymentHeader: const MobilePayStatusHeader(
            asset: SwapAsset.usdc,
            amountText: '10 USDC',
            fiatText: r'$10.00',
            label: 'Amount',
            recipientAddress: '0x1234567890123456789012345678901234567890',
          ),
          payHeaderRow: MobileSwapReviewHeaderRow(
            label: presentation.payLabel,
            amountText: presentation.payAmountText,
            asset: presentation.payAsset,
          ),
          receiveHeaderRow: MobileSwapReviewHeaderRow(
            label: presentation.receiveLabel,
            amountText: presentation.receiveAmountText,
            asset: presentation.receiveAsset,
          ),
          activeTab: SwapStatusTab.details,
          detailsExpanded: false,
          onTabChanged: (_) {},
          onToggleDetails: () {},
        ),
      ),
    );
    await tester.pump();

    expect(presentation.payStatus?.phase, PayActivityStatusPhase.refunded);
    expect(find.text('Amount'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_pay_status_header')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('mobile_pay_status_asset_row')),
      findsOneWidget,
    );
    expect(find.text('Refund to'), findsOneWidget);
    expect(find.text('Refunded amount'), findsOneWidget);
    expect(find.text('Tx fee'), findsNothing);
    expect(
      find.byKey(const ValueKey('mobile_pay_status_details')),
      findsOneWidget,
    );
  });

  testWidgets('failed Pay keeps the amount header and source amount', (
    tester,
  ) async {
    final presentation = swapActivityStatusPresentationForIntent(
      testL10n,
      _state(),
      _intent(
        status: SwapIntentStatus.failed,
        providerRefundInfo: const SwapProviderRefundInfo(
          depositedAmountText: '4.125 ZEC',
          refundedAmountText: '0 ZEC',
        ),
      ).copyWith(oneClickRefundTo: 'u1refund-address'),
    );

    await tester.pumpWidget(
      _harness(
        MobileSwapStatusContent(
          presentation: presentation,
          paymentHeader: const MobilePayStatusHeader(
            asset: SwapAsset.usdc,
            amountText: '10 USDC',
            fiatText: r'$10.00',
            label: 'Amount',
            recipientAddress: '0x1234567890123456789012345678901234567890',
          ),
          payHeaderRow: MobileSwapReviewHeaderRow(
            label: presentation.payLabel,
            amountText: presentation.payAmountText,
            asset: presentation.payAsset,
          ),
          receiveHeaderRow: MobileSwapReviewHeaderRow(
            label: presentation.receiveLabel,
            amountText: presentation.receiveAmountText,
            asset: presentation.receiveAsset,
          ),
          activeTab: SwapStatusTab.details,
          detailsExpanded: false,
          onTabChanged: (_) {},
          onToggleDetails: () {},
        ),
      ),
    );
    await tester.pump();

    expect(presentation.payStatus?.phase, PayActivityStatusPhase.failed);
    expect(
      find.byKey(const ValueKey('mobile_pay_status_header')),
      findsOneWidget,
    );
    expect(find.text('Failed'), findsOneWidget);
    expect(find.text('Source amount'), findsOneWidget);
    expect(find.text('Refund to'), findsOneWidget);
    expect(find.text('Refunded amount'), findsNothing);
    expect(find.text('Tx fee'), findsNothing);
  });

  testWidgets('wrapped Pay outcome labels keep a gap to the next row', (
    tester,
  ) async {
    final presentation = swapActivityStatusPresentationForIntent(
      testL10n,
      _state(),
      _intent(
        status: SwapIntentStatus.refunded,
        depositTxHash: null,
        originChainTxHash: 'provider-origin-txid',
        providerRefundInfo: const SwapProviderRefundInfo(
          depositedAmountText: '4.125 ZEC',
          refundedAmountText: '4.1249 ZEC',
          recordedRefundFeeText: '0.0001 ZEC',
        ),
      ).copyWith(oneClickRefundTo: 'u1refund-address'),
    );

    await tester.pumpWidget(
      _harness(
        MobileSwapStatusContent(
          presentation: presentation,
          paymentHeader: const MobilePayStatusHeader(
            asset: SwapAsset.usdc,
            amountText: '10 USDC',
            fiatText: r'$10.00',
            label: 'Amount',
            recipientAddress: '0x1234567890123456789012345678901234567890',
          ),
          payHeaderRow: MobileSwapReviewHeaderRow(
            label: presentation.payLabel,
            amountText: presentation.payAmountText,
            asset: presentation.payAsset,
          ),
          receiveHeaderRow: MobileSwapReviewHeaderRow(
            label: presentation.receiveLabel,
            amountText: presentation.receiveAmountText,
            asset: presentation.receiveAsset,
          ),
          activeTab: SwapStatusTab.details,
          detailsExpanded: false,
          onTabChanged: (_) {},
          onToggleDetails: () {},
        ),
        width: 320,
        textScale: 1.3,
      ),
    );
    await tester.pump();

    final amount = tester.getRect(find.text('Refunded amount'));
    final refundTo = tester.getRect(find.text('Refund to'));
    final lineHeight = tester.getRect(find.text('Refund to')).height;
    expect(amount.height, greaterThan(lineHeight * 1.5));
    expect(refundTo.top - amount.bottom, greaterThanOrEqualTo(8));
  });

  test(
    'mobile pay keeps the confirmed deposit fee separate from route fees',
    () {
      final presentation = swapActivityStatusPresentationForIntent(
        testL10n,
        _state(),
        _intent(status: SwapIntentStatus.processing),
        confirmedDepositFeeZatoshi: BigInt.from(10000),
      );

      expect(presentation.paymentMode, isTrue);
      expect(presentation.payStatus?.transactionFeeText, '0.0001 ZEC');
      expect(
        presentation.details.map((row) => row.label),
        contains('Network + conversion fees'),
      );
      expect(
        presentation.details.map((row) => row.label),
        isNot(contains('Tx fee')),
      );

      final withoutConfirmedDeposit = swapActivityStatusPresentationForIntent(
        testL10n,
        _state(),
        _intent(status: SwapIntentStatus.processing),
      );
      expect(
        withoutConfirmedDeposit.payStatus?.transactionFeeText,
        'Not reported',
      );
    },
  );

  testWidgets(
    'mobile Pay loads the confirmed wallet deposit fee and Zcash tooltip',
    (tester) async {
      const depositTxid =
          'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
      final intent = _intent(
        status: SwapIntentStatus.processing,
        depositTxHash: null,
        originChainTxHash: depositTxid,
      ).copyWith(accountUuid: 'account-1');
      final state = SwapState(
        direction: SwapDirection.zecToExternal,
        amountText: '',
        receiveAmountText: '',
        destinationText: '',
        externalAsset: SwapAsset.usdc,
        reviewVisible: false,
        intents: [intent],
        selectedIntentId: intent.id,
        payMode: true,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            accountProvider.overrideWith(_PayAccountNotifier.new),
            addressBookProvider.overrideWith(_EmptyAddressBookNotifier.new),
            swapStateProvider.overrideWith(() => _PayStatusNotifier(state)),
            syncProvider.overrideWith(
              () => FakeSyncNotifier(
                SyncState(
                  accountUuid: 'account-1',
                  hasAccountScopedData: true,
                  recentTransactions: [
                    _sentZecTransaction(
                      txidHex: depositTxid,
                      fee: BigInt.from(10000),
                    ),
                  ],
                ),
              ),
            ),
          ],
          child: _harness(
            SwapActivityDetailPagePanel(
              state: state,
              intent: intent,
              layout: SwapActivityDetailLayout.mobile,
              depositChecking: false,
              depositCheckWarning: null,
              onRefreshStatus: () {},
              onMarkDeposited: () {},
              onDepositTxHashChanged: (_) {},
              onSubmitDepositTransaction: () {},
              onReviewFreshQuote: () {},
              onSignZecDeposit: (_) {},
              intentIsHardware: false,
              hardwareDepositSignable: true,
            ),
            scroll: false,
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.text('View on NEAR Intents'), findsOneWidget);
      await tester.tap(find.text('Transaction details'));
      await tester.pump();
      expect(find.text('0.0001 ZEC'), findsOneWidget);
      expect(find.text('0.0125 ZEC'), findsNothing);
      expect(_tooltipWithMessage(testL10n.txFeeHelpTooltip), findsOneWidget);
    },
  );

  testWidgets('a confidential route flows on mobile only while in progress', (
    tester,
  ) async {
    final flowing = find.byKey(
      const ValueKey('swap_confidential_route_flowing'),
    );
    final route = find.byKey(const ValueKey('swap_confidential_route'));
    for (final payMode in [true, false]) {
      for (final status in [
        SwapIntentStatus.processing,
        SwapIntentStatus.complete,
      ]) {
        final intent = _intent(
          status: status,
          payMode: payMode,
        ).copyWith(accountUuid: 'account-1', confidential: true);
        final state = SwapState(
          direction: SwapDirection.zecToExternal,
          amountText: '',
          receiveAmountText: '',
          destinationText: '',
          externalAsset: SwapAsset.usdc,
          reviewVisible: false,
          intents: [intent],
          selectedIntentId: intent.id,
          payMode: payMode,
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              accountProvider.overrideWith(_PayAccountNotifier.new),
              addressBookProvider.overrideWith(_EmptyAddressBookNotifier.new),
              swapStateProvider.overrideWith(() => _PayStatusNotifier(state)),
              syncProvider.overrideWith(FakeSyncNotifier.new),
            ],
            child: _harness(
              SwapActivityDetailPagePanel(
                state: state,
                intent: intent,
                layout: SwapActivityDetailLayout.mobile,
                depositChecking: false,
                depositCheckWarning: null,
                onRefreshStatus: () {},
                onMarkDeposited: () {},
                onDepositTxHashChanged: (_) {},
                onSubmitDepositTransaction: () {},
                onReviewFreshQuote: () {},
                onSignZecDeposit: (_) {},
                intentIsHardware: false,
                hardwareDepositSignable: true,
              ),
              scroll: false,
              animate: true,
            ),
          ),
        );
        // An in-progress route repeats, so it never settles.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        final reason = '${payMode ? 'Pay' : 'Swap'} ${status.name}';
        expect(route, findsOneWidget, reason: reason);
        expect(
          flowing,
          status == SwapIntentStatus.processing ? findsOneWidget : findsNothing,
          reason: reason,
        );
        expect(tester.takeException(), isNull, reason: reason);
      }
    }
  });

  testWidgets('mobile Pay Activity shows the selected duplicate contact', (
    tester,
  ) async {
    final intent = _intent(
      status: SwapIntentStatus.processing,
      userExternalContactId: 'second',
    ).copyWith(accountUuid: 'account-1');
    final state = SwapState(
      direction: SwapDirection.zecToExternal,
      amountText: '',
      receiveAmountText: '',
      destinationText: '',
      externalAsset: SwapAsset.usdc,
      reviewVisible: false,
      intents: [intent],
      selectedIntentId: intent.id,
      payMode: true,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          accountProvider.overrideWith(_PayAccountNotifier.new),
          addressBookProvider.overrideWith(_DuplicateAddressBookNotifier.new),
          swapStateProvider.overrideWith(() => _PayStatusNotifier(state)),
          syncProvider.overrideWith(FakeSyncNotifier.new),
        ],
        child: _harness(
          SwapActivityDetailPagePanel(
            state: state,
            intent: intent,
            layout: SwapActivityDetailLayout.mobile,
            depositChecking: false,
            depositCheckWarning: null,
            onRefreshStatus: () {},
            onMarkDeposited: () {},
            onDepositTxHashChanged: (_) {},
            onSubmitDepositTransaction: () {},
            onReviewFreshQuote: () {},
            onSignZecDeposit: (_) {},
            intentIsHardware: false,
            hardwareDepositSignable: true,
          ),
          scroll: false,
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('Second'), findsOneWidget);
    expect(find.text('First'), findsNothing);
  });

  test('mobile activity titles distinguish paying and paid from swap', () {
    expect(
      mobileSwapActivityTitle(
        testL10n,
        _state(),
        _intent(status: SwapIntentStatus.processing),
      ),
      'Paying ...',
    );
    expect(
      mobileSwapActivityTitle(
        testL10n,
        _state(),
        _intent(status: SwapIntentStatus.complete),
      ),
      'Paid',
    );
    expect(
      mobileSwapActivityTitle(
        testL10n,
        _state(),
        _intent(status: SwapIntentStatus.refunded),
      ),
      'Payment refunded',
    );

    final swap = _intent(status: SwapIntentStatus.processing, payMode: false);
    expect(
      mobileSwapActivityTitle(testL10n, _state(), swap),
      'Swap in progress...',
    );
  });
}

Finder _appIcon(String name) {
  return find.byWidgetPredicate(
    (widget) => widget is AppIcon && widget.name == name,
    description: 'AppIcon($name)',
  );
}

Finder _tooltipWithMessage(String message) {
  return find.byWidgetPredicate(
    (widget) => widget is Tooltip && widget.message == message,
    description: 'Tooltip("$message")',
  );
}

SwapState _state() {
  return const SwapState(
    direction: SwapDirection.zecToExternal,
    amountText: '',
    receiveAmountText: '',
    destinationText: '',
    externalAsset: SwapAsset.usdc,
    reviewVisible: false,
    intents: [],
  );
}

SwapIntent _intent({
  required SwapIntentStatus status,
  bool payMode = true,
  String? depositTxHash = 'zec-shielded-spend-txid',
  String? originChainTxHash,
  SwapProviderRefundInfo? providerRefundInfo,
  String? userExternalContactId,
}) {
  return SwapIntent(
    id: 'mobile-pay-status',
    pair: 'ZEC -> USDC',
    sellAmount: '4.125 ZEC',
    receiveEstimate: '990 USDC',
    provider: 'NEAR Intents',
    status: status,
    nextAction: 'Payment in progress',
    direction: SwapDirection.zecToExternal,
    externalAsset: SwapAsset.usdc,
    depositAddress: '0123123124512512',
    depositTxHash: depositTxHash,
    nearIntentHash: 'near-intent-hash',
    originChainTxHash: originChainTxHash,
    providerRefundInfo: providerRefundInfo,
    oneClickRecipient: _recipient,
    totalFeesText: '0.0125 ZEC',
    createdAt: DateTime.utc(2026, 5, 20, 13, 20),
    completedAt: status == SwapIntentStatus.complete
        ? DateTime.utc(2026, 5, 20, 13, 21)
        : null,
    payMode: payMode,
    userExternalContactId: userExternalContactId,
  );
}

rust_sync.TransactionInfo _sentZecTransaction({
  required String txidHex,
  required BigInt fee,
}) {
  return rust_sync.TransactionInfo(
    txidHex: txidHex,
    minedHeight: BigInt.from(2000000),
    expiredUnmined: false,
    accountBalanceDelta: -412500000,
    fee: fee,
    feeState: rust_sync.TransactionFeeState.known,
    detailsComplete: true,
    provisional: false,
    amountIncludesFee: false,
    blockTime: BigInt.from(1800000000),
    isTransparent: false,
    txKind: 'sent',
    displayAmount: BigInt.from(412500000),
    displayPool: 'shielded',
    createdTime: BigInt.from(1800000000),
  );
}

class _PayStatusNotifier extends SwapNotifier {
  _PayStatusNotifier(this.initialState);

  final SwapState initialState;

  @override
  SwapState build() => initialState;
}

class _PayAccountNotifier extends AccountNotifier {
  @override
  AccountState build() => const AccountState(
    accounts: [AccountInfo(uuid: 'account-1', name: 'Account 1', order: 0)],
    activeAccountUuid: 'account-1',
    activeAddress: 'u1payaccount',
  );
}

class _EmptyAddressBookNotifier extends AddressBookNotifier {
  @override
  AddressBookState build() => const AddressBookState();
}

class _DuplicateAddressBookNotifier extends AddressBookNotifier {
  @override
  AddressBookState build() => const AddressBookState(
    contacts: [
      AddressBookContact(
        id: 'first',
        label: 'First',
        network: AddressBookNetwork.ethereum,
        address: _recipient,
        profilePictureId: 'pfp-01',
        createdAtMs: 0,
        updatedAtMs: 0,
      ),
      AddressBookContact(
        id: 'second',
        label: 'Second',
        network: AddressBookNetwork.ethereum,
        address: _recipient,
        profilePictureId: 'pfp-02',
        createdAtMs: 1,
        updatedAtMs: 1,
      ),
    ],
  );
}
