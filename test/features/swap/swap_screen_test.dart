// The platform-interface fakes below stub path_provider / flutter_secure_storage
// so the activity tab's tap-through to the tx-status route can resolve the
// wallet DB path under test. These are transitive deps, hence the ignore.
// ignore_for_file: depend_on_referenced_packages
import 'dart:async';
import 'dart:math';
import 'dart:io';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:zcash_wallet/src/features/swap/widgets/swap_skeleton_bar.dart';
import 'package:zcash_wallet/src/features/swap/domain/near_intents_service_status.dart';
import 'package:zcash_wallet/src/features/swap/providers/near_intents_service_status_provider.dart';

import 'support/service_status_fixture.dart';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/layout/app_desktop_shell.dart';
import 'package:zcash_wallet/src/core/layout/app_pane_scroll_scaffold.dart';
import 'package:zcash_wallet/src/core/navigation/external_action_guard_provider.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_back_link.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/core/widgets/app_toast.dart';
import 'package:zcash_wallet/src/core/widgets/review_list_row.dart';
import 'package:zcash_wallet/src/core/profile_pictures.dart';
import 'package:zcash_wallet/src/features/address_book/contact_label_generator.dart';
import 'package:zcash_wallet/src/features/address_book/models/address_book_contact.dart';
import 'package:zcash_wallet/src/features/address_book/providers/address_book_provider.dart';
import 'package:zcash_wallet/src/features/address_book/widgets/address_book_network_icon.dart';
import 'package:zcash_wallet/src/features/swap/integrations/near_intents/near_intents_one_click_swap_adapter.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_activity_status_mapper.dart'
    show SwapActivityDepositInstruction;
import 'package:zcash_wallet/src/features/swap/models/swap_activity_navigation.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_detail_tooltips.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_deposit_broadcast_result.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_intent_presentation_mapper.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_models.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_hardware_signing_service.dart';
import 'package:zcash_wallet/src/features/swap/providers/pay_deposit_transaction_provider.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_state_provider.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_ledger_completion_service.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_deposit_sender.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_max_amount_estimator.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_activity_store.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_activity_tracker.dart';
import 'package:zcash_wallet/src/features/swap/providers/pay_selected_asset_store.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_composer_preferences_store.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_receive_reservation_service.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show PlatformInt64Util;
import 'package:zcash_wallet/src/rust/api/one_time_ivk.dart'
    show
        ReceiveDeposit,
        ReceiveError,
        ReceiveErrorKind,
        SwapAccountReadiness,
        SwapRecoveryStatus;
import 'package:zcash_wallet/src/features/swap/providers/swap_zec_staging_address_service.dart';
import 'package:zcash_wallet/src/features/activity/screens/activity_screen.dart';
import 'package:zcash_wallet/src/features/activity/screens/activity_transaction_status_screen.dart';
import 'package:zcash_wallet/src/features/activity/screens/swap_activity_detail_screen.dart';
import 'package:zcash_wallet/src/features/pay/screens/pay_screen.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_signing_service.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_signed_operation_service.dart';
import 'package:zcash_wallet/src/features/swap/screens/mobile/mobile_swap_screen.dart';
import 'package:zcash_wallet/src/features/swap/screens/swap_review_screen.dart';
import 'package:zcash_wallet/src/features/swap/screens/swap_screen.dart';
import 'package:zcash_wallet/src/features/swap/widgets/swap_amount_text.dart';
import 'package:zcash_wallet/src/features/address_scan/widgets/address_qr_scan_modal.dart';
import 'package:zcash_wallet/src/features/swap/widgets/swap_asset_icon.dart';
import 'package:zcash_wallet/src/features/swap/widgets/swap_confidential_ui.dart';
import 'package:zcash_wallet/src/features/swap/widgets/swap_deposit_tokens_page_content.dart';
import 'package:zcash_wallet/src/features/swap/widgets/swap_review_page_content.dart';
import 'package:zcash_wallet/src/features/swap/widgets/swap_status_page_content.dart';
import 'package:zcash_wallet/src/features/swap/widgets/swap_summary_amount_text.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/enhance_pir_provider.dart';
import 'package:zcash_wallet/src/providers/network_privacy_provider.dart';
import 'package:zcash_wallet/src/providers/receive_address_provider.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_failover_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/providers/wallet_pir_server_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;

import 'support/swap_activity_fixture_intents.dart';

import 'package:zcash_wallet/src/core/formatting/address_display.dart';
import '../../support/address_line_finders.dart';
import '../../support/full_text_expectations.dart';
import '../../support/localized_test_scope.dart';
import '../../support/test_l10n.dart';
import '../../support/leading_decimal_input.dart';
import '../../support/widget_test_viewport.dart';
import 'package:zcash_wallet/src/core/zcash/network_upgrade_hold.dart';
import 'package:zcash_wallet/src/providers/network_upgrade_window_provider.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'support/test_swap_rates.dart';

import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:zcash_wallet/src/features/send/services/sapling_params.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_hardware_broadcast_result.dart';
import 'package:zcash_wallet/src/features/send/widgets/vault_sign_dialog.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_vault_deposit_service.dart';
import 'package:zcash_wallet/src/rust/api/vault_send.dart';
import 'package:zcash_wallet/src/rust/wallet/vault/qr_transport.dart';
part 'support/swap_screen_test_fakes.dart';
part 'support/swap_persistence_interleavings.dart';

/// The external address most swap fixtures send to.
const _reviewDestination = '0x52908400098527886e0f7030069857d2e4169ee7';
void main() {
  _swapPersistenceInterleavingTests();
  testWidgets(
    'service notice is dismissible and does not change desktop Swap eligibility',
    (tester) async {
      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _routerHarness(
          GoRouter(initialLocation: '/swap', routes: [_swapRoute()]),
          serviceStatus: serviceStatusFixture(windows: 5),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Swaps may not work right now.'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('near_intents_service_notice_ok')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('near_intents_service_notice')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('swap_review_button')).hitTestable(),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'service notice is advisory and only on the desktop Pay amount step',
    (tester) async {
      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _routerHarness(
          GoRouter(initialLocation: '/pay', routes: [_payRoute()]),
          serviceStatus: serviceStatusFixture(),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Payments may not work right now.'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('near_intents_service_notice_ok')),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('pay_amount_input')),
        '10',
      );
      await tester.pumpAndSettle();
      final button = find.byKey(const ValueKey('pay_amount_continue_button'));
      expect(tester.widget<AppButton>(button).onPressed, isNotNull);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('pay_recipient_search_field')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('near_intents_service_notice')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );

  test('swapIntentProvider uses the Vizor proxy and referral', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    final provider = container.read(swapIntentProvider);

    expect(provider, isA<NearIntentsOneClickSwapAdapter>());
    final oneClickProvider = provider as NearIntentsOneClickSwapAdapter;
    expect(
      oneClickProvider.baseUri.toString(),
      'https://functions.vizor.cash/api/near-intents/1click',
    );
    expect(oneClickProvider.referral, 'vizor');
  });

  test('compactSwapAmountText truncates visible decimals without ellipsis', () {
    expect(compactSwapAmountText('~0.123456789 BTC'), '0.123456 BTC');
    expect(compactSwapAmountText('12345.678901 USDC'), '12345.678901 USDC');
    expect(compactSwapAmountText('2 ZEC'), '2 ZEC');
    expect(
      compactSwapAmountText('1.1234567 ZEC -> ~2.7654321 USDC'),
      '1.123456 ZEC -> 2.765432 USDC',
    );
    expect(compactSwapAmountText('~0.9 BTC', maxFractionDigits: 0), '0 BTC');
  });

  test('compactSwapSummaryAmountText follows review large amount notation', () {
    expect(
      compactSwapSummaryAmountText(r'999123000.00 $SHIT'),
      r'999.123M $SHIT',
    );
    expect(compactSwapSummaryAmountText(r'999.123M $SHIT'), r'999.123M $SHIT');
    expect(compactSwapSummaryAmountText('999,999.99 USDC'), '999,999.99 USDC');
    expect(
      compactSwapSummaryAmountText(
        '999,999.99 USDC',
        forceCompactThousands: true,
      ),
      '999.999K USDC',
    );
    expect(
      compactSwapSummaryAmountText(
        r'999,999.99 $SHIT',
        forceCompactThousands: true,
        maxCharacters: 13,
      ),
      r'999.99K $SHIT',
    );
  });

  test('splitSwapSummaryAmountText keeps token symbol separate', () {
    final parts = splitSwapSummaryAmountText(r'999K $SHIT', _testShitAsset);
    expect(parts.amount, '999K');
    expect(parts.symbol, r'$SHIT');
  });

  testWidgets('amount input displays a leading zero and keeps the cursor', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: _FakeSwapProvider(),
        seedSwapActivityFixtures: false,
      ),
    );
    await tester.pumpAndSettle();
    for (var mode = 0; mode < 2; mode++) {
      if (mode == 1) {
        await tester.tap(
          find.byKey(const ValueKey('swap_fiat_value_mode_icon')),
        );
        await tester.pumpAndSettle();
      }
      for (final key in ['swap_amount_field', 'swap_receive_amount_field']) {
        await expectLeadingDecimalInput(tester, find.byKey(ValueKey(key)));
      }
    }
  });

  testWidgets('review summary fits a long pay amount via FittedBox', (
    tester,
  ) async {
    await tester.pumpWidget(
      _themeHarnessWithOverlay(
        _reviewTestPage(
          direction: SwapDirection.externalToZec,
          sellAsset: _testShitAsset,
          receiveAsset: SwapAsset.zec,
          sellAmountText: r'999,999.99 $SHIT',
          receiveAmountText: '0.251 ZEC',
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    // The redesigned summary renders the amount + symbol verbatim as a single
    // serif text and scales it down to fit, rather than compacting the digits.
    _expectReviewInfoAmountFits(
      tester,
      sideKey: const ValueKey('swap_review_info_pay'),
      amountText: r'999,999.99 $SHIT',
    );
    _expectReviewInfoAmountFits(
      tester,
      sideKey: const ValueKey('swap_review_info_receive'),
      amountText: '0.251 ZEC',
    );
  });

  testWidgets('review summary fits a long receive amount via FittedBox', (
    tester,
  ) async {
    await tester.pumpWidget(
      _themeHarnessWithOverlay(
        _reviewTestPage(
          direction: SwapDirection.zecToExternal,
          sellAsset: SwapAsset.zec,
          receiveAsset: _testShitAsset,
          sellAmountText: '0.251 ZEC',
          receiveAmountText: r'999,999.99 $SHIT',
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    _expectReviewInfoAmountFits(
      tester,
      sideKey: const ValueKey('swap_review_info_pay'),
      amountText: '0.251 ZEC',
    );
    _expectReviewInfoAmountFits(
      tester,
      sideKey: const ValueKey('swap_review_info_receive'),
      amountText: r'999,999.99 $SHIT',
    );
  });

  testWidgets('review summary fits both long amounts via FittedBox', (
    tester,
  ) async {
    await tester.pumpWidget(
      _themeHarnessWithOverlay(
        _reviewTestPage(
          direction: SwapDirection.externalToZec,
          sellAsset: _testShitAsset,
          receiveAsset: SwapAsset.zec,
          sellAmountText: r'999,999.99 $SHIT',
          receiveAmountText: '888,888.88 ZEC',
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    _expectReviewInfoAmountFits(
      tester,
      sideKey: const ValueKey('swap_review_info_pay'),
      amountText: r'999,999.99 $SHIT',
    );
    _expectReviewInfoAmountFits(
      tester,
      sideKey: const ValueKey('swap_review_info_receive'),
      amountText: '888,888.88 ZEC',
    );
  });

  testWidgets('review summary shows the recipient address line with copy', (
    tester,
  ) async {
    await tester.pumpWidget(
      _themeHarnessWithOverlay(
        _reviewTestPage(
          direction: SwapDirection.zecToExternal,
          sellAsset: SwapAsset.zec,
          receiveAsset: SwapAsset.usdc,
          sellAmountText: '0.251 ZEC',
          receiveAmountText: '999.99 USDC',
          onCopy: (_) {},
        ),
      ),
    );

    // The redesign moved the counterparty identity out of the detail card and
    // into the summary's To: line, with a Copy affordance beside it.
    final receiveSide = find.byKey(const ValueKey('swap_review_info_receive'));
    expect(
      find.descendant(
        of: receiveSide,
        matching: find.text(
          'To: ${truncatedAddress(_reviewDestination)} on Ethereum',
        ),
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('swap_review_info_receive_copy')),
      findsOneWidget,
    );
    // The review detail card no longer renders an address-book identity row.
    final details = find.byKey(const ValueKey('swap_review_details'));
    expect(
      find.descendant(
        of: details,
        matching: find.byType(AddressBookNetworkIcon),
      ),
      findsNothing,
    );
  });

  testWidgets('review summary names a matched contact in the To: line', (
    tester,
  ) async {
    await tester.pumpWidget(
      _themeHarnessWithOverlay(
        _reviewTestPage(
          direction: SwapDirection.zecToExternal,
          sellAsset: SwapAsset.zec,
          receiveAsset: SwapAsset.usdc,
          sellAmountText: '0.251 ZEC',
          receiveAmountText: '999.99 USDC',
          onCopy: (_) {},
          addressBookContacts: [
            _addressBookContact(
              id: 'treasury',
              label: 'Treasury',
              network: AddressBookNetwork.ethereum,
              address: '0x52908400098527886e0f7030069857d2e4169ee7',
            ),
          ],
        ),
      ),
    );

    final receiveSide = find.byKey(const ValueKey('swap_review_info_receive'));
    expect(
      find.descendant(
        of: receiveSide,
        matching: find.text(
          'To: Treasury (${truncatedAddress(_reviewDestination)}) on Ethereum',
        ),
      ),
      findsOneWidget,
    );
  });

  testWidgets('review summary names the selected duplicate contact', (
    tester,
  ) async {
    const address = '0x52908400098527886e0f7030069857d2e4169ee7';
    await tester.pumpWidget(
      _themeHarnessWithOverlay(
        _reviewTestPage(
          direction: SwapDirection.zecToExternal,
          sellAsset: SwapAsset.zec,
          receiveAsset: SwapAsset.usdc,
          sellAmountText: '0.251 ZEC',
          receiveAmountText: '999.99 USDC',
          userExternalContactId: 'second',
          addressBookContacts: [
            _addressBookContact(
              id: 'first',
              label: 'First',
              network: AddressBookNetwork.ethereum,
              address: address,
            ),
            _addressBookContact(
              id: 'second',
              label: 'Second',
              network: AddressBookNetwork.ethereum,
              address: address,
            ),
          ],
        ),
      ),
    );

    final receiveSide = find.byKey(const ValueKey('swap_review_info_receive'));
    expect(
      find.descendant(
        of: receiveSide,
        matching: find.text(
          'To: Second (${truncatedAddress(_reviewDestination)}) on Ethereum',
        ),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: receiveSide, matching: find.textContaining('First')),
      findsNothing,
    );
  });

  testWidgets('review summary shows the refund address line with copy', (
    tester,
  ) async {
    await tester.pumpWidget(
      _themeHarnessWithOverlay(
        _reviewTestPage(
          direction: SwapDirection.externalToZec,
          sellAsset: SwapAsset.usdc,
          receiveAsset: SwapAsset.zec,
          sellAmountText: '999.99 USDC',
          receiveAmountText: '0.251 ZEC',
          onCopy: (_) {},
        ),
      ),
    );

    final paySide = find.byKey(const ValueKey('swap_review_info_pay'));
    expect(
      find.descendant(
        of: paySide,
        matching: find.text(
          'Refund to: ${truncatedAddress(_reviewDestination)}',
        ),
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('swap_review_info_pay_copy')),
      findsOneWidget,
    );
    final details = find.byKey(const ValueKey('swap_review_details'));
    expect(
      find.descendant(
        of: details,
        matching: find.byType(AddressBookNetworkIcon),
      ),
      findsNothing,
    );
  });

  testWidgets('pay review uses payment copy and payment detail rows', (
    tester,
  ) async {
    await tester.pumpWidget(
      _themeHarnessWithOverlay(
        _reviewTestPage(
          direction: SwapDirection.zecToExternal,
          sellAsset: SwapAsset.zec,
          receiveAsset: SwapAsset.usdc,
          sellAmountText: '4.0000 ZEC',
          receiveAmountText: '100.00 USDC',
          payMode: true,
        ),
      ),
    );

    expect(find.text('Confirm payment'), findsOneWidget);
    expect(find.byKey(const ValueKey('pay_review_summary')), findsOneWidget);
    expect(find.byKey(const ValueKey('swap_review_info')), findsNothing);
    expect(find.text('You pay'), findsOneWidget);
    expect(find.text('Recipient gets'), findsOneWidget);
    expect(find.text('Privately, from shielded balance'), findsOneWidget);
    expect(find.text('Arrives in'), findsNothing);
    expect(find.text('Rate'), findsOneWidget);
    expect(find.text('Network + conversion fees'), findsNothing);
    expect(find.text('Included in shown rate'), findsNothing);
    expect(find.text('Quote holds'), findsOneWidget);
    expect(find.text('Review swap'), findsNothing);
    expect(find.text('Slippage tolerance'), findsNothing);
    expect(find.text('Guaranteed minimum'), findsNothing);
    expect(find.text('Swap fee'), findsNothing);
  });

  testWidgets('pay review action uses the output asset amount', (tester) async {
    await tester.pumpWidget(
      _themeHarness(
        SwapReviewPageActions(
          expired: false,
          starting: false,
          sendsZec: true,
          payMode: true,
          receiveAmountText: '100.00 USDC',
          onCancelReview: () {},
          onReviewAgain: () {},
          onStartIntent: () {},
        ),
      ),
    );

    expect(find.text('Pay 100.00 USDC'), findsOneWidget);
    expect(find.text('Confirm swap'), findsNothing);
  });

  testWidgets('deposit tokens countdown starts in the final fifteen minutes', (
    tester,
  ) async {
    var now = DateTime.utc(2026, 5, 26, 0, 0);
    final expiresAt = now.add(const Duration(minutes: 16));

    await tester.pumpWidget(
      _themeHarness(
        SwapDepositTokensPageContent(
          asset: SwapAsset.usdc,
          amountText: '999.99 USDC',
          depositAddress: '0x123kjhc4e984ac1832f10aa4x98g20',
          expiresInLabel: '16mins',
          expiresAt: expiresAt,
          now: () => now,
          onDeposited: () {},
        ),
      ),
    );

    String expiryLabel() {
      return _depositExpiryLabelPlainText(tester);
    }

    expect(expiryLabel(), 'Deposit within 16mins');

    now = now.add(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(expiryLabel(), 'Deposit within 15mins');

    now = now.add(const Duration(minutes: 1));
    await tester.pump(const Duration(minutes: 1));
    expect(expiryLabel(), 'Deposit within 14:59');

    now = now.add(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(expiryLabel(), 'Deposit within 14:58');

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('deposit tokens hour labels stay rounded and singularized', (
    tester,
  ) async {
    var now = DateTime.utc(2026, 5, 26, 0, 0);
    final expiresAt = now.add(const Duration(hours: 2));

    await tester.pumpWidget(
      _themeHarness(
        SwapDepositTokensPageContent(
          asset: SwapAsset.usdc,
          amountText: '999.99 USDC',
          depositAddress: '0x123kjhc4e984ac1832f10aa4x98g20',
          expiresInLabel: '2hrs',
          expiresAt: expiresAt,
          now: () => now,
          onDeposited: () {},
        ),
      ),
    );

    String expiryLabel() {
      return _depositExpiryLabelPlainText(tester);
    }

    expect(expiryLabel(), 'Deposit within 2hrs');

    now = now.add(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(expiryLabel(), 'Deposit within 2hrs');

    now = DateTime.utc(2026, 5, 26, 1, 0);
    await tester.pump(const Duration(hours: 1));
    expect(expiryLabel(), 'Deposit within 1hr');

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('deposit tokens copies numeric amount and fits compact address', (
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

    const depositAddress =
        '0x1111111111111111111111111111111111111111111111111111111111111111';
    final compactDepositAddress = truncatedAddress(depositAddress);

    await tester.pumpWidget(
      _themeHarness(
        AppToastHost(
          child: Center(
            child: SwapDepositTokensPageContent(
              asset: SwapAsset.usdc,
              amountText: '113000.125 USDC',
              depositAddress: depositAddress,
              expiresInLabel: '16mins',
              onDeposited: () {},
            ),
          ),
        ),
      ),
    );

    expect(
      find.descendant(
        of: find.byKey(const ValueKey('swap_deposit_details')),
        matching: find.text(compactDepositAddress),
      ),
      findsOneWidget,
    );
    expect(
      find.ancestor(
        of: find.text(compactDepositAddress),
        matching: find.byType(FittedBox),
      ),
      findsOneWidget,
    );
    expect(
      tester.widget<Text>(find.text(compactDepositAddress)).overflow,
      TextOverflow.visible,
    );
    final addressLabel = find.descendant(
      of: find.byKey(const ValueKey('swap_deposit_details')),
      matching: find.text('One-time address'),
    );
    expect(addressLabel, findsOneWidget);
    expect(find.text('One time'), findsNothing);
    expect(find.text('One-time Address'), findsNothing);
    expect(tester.widget<Text>(addressLabel).overflow, TextOverflow.visible);
    final detailsRect = tester.getRect(
      find.byKey(const ValueKey('swap_deposit_details')),
    );
    final amountRightRect = tester.getRect(
      find.byKey(const ValueKey('swap_deposit_amount_right_item')),
    );
    final addressRightRect = tester.getRect(
      find.byKey(const ValueKey('swap_deposit_address_right_item')),
    );
    final detailsContentRight = detailsRect.right - AppSpacing.sm;
    expect(amountRightRect.width, greaterThanOrEqualTo(120));
    expect(amountRightRect.right, closeTo(detailsContentRight, 0.01));
    expect(addressRightRect.width, closeTo(177, 0.01));
    expect(addressRightRect.right, closeTo(detailsContentRight, 0.01));
    expect(
      tester
          .getRect(
            find.descendant(
              of: find.byKey(const ValueKey('swap_deposit_amount_right_item')),
              matching: find.text('113,000.125 USDC'),
            ),
          )
          .right,
      lessThanOrEqualTo(
        tester
                .getRect(find.byKey(const ValueKey('swap_copy_deposit_amount')))
                .left -
            AppSpacing.xxs,
      ),
    );
    expect(
      tester.getRect(find.text(compactDepositAddress)).right,
      lessThanOrEqualTo(
        tester
                .getRect(
                  find.byKey(const ValueKey('swap_copy_deposit_address')),
                )
                .left -
            AppSpacing.xxs,
      ),
    );
    expect(
      tester
          .getRect(find.byKey(const ValueKey('swap_copy_deposit_address')))
          .right,
      lessThanOrEqualTo(
        tester
            .getRect(
              find.byKey(const ValueKey('swap_deposit_address_right_item')),
            )
            .right,
      ),
    );

    await tester.tap(find.byKey(const ValueKey('swap_copy_deposit_amount')));
    await tester.pump();

    expect(find.text('113,000.125 USDC'), findsNWidgets(2));
    expect(clipboardWrites.last, '113000.125');

    await tester.tap(find.byKey(const ValueKey('swap_copy_deposit_address')));
    await tester.pump();

    expect(clipboardWrites.last, depositAddress);
  });

  testWidgets('deposit amount row grows for precise token amounts', (
    tester,
  ) async {
    const preciseAmount = '0.06058709 ZEC';
    const depositAddress =
        '0x1111111111111111111111111111111111111111111111111111111111111111';

    await tester.pumpWidget(
      _themeHarness(
        AppToastHost(
          child: Center(
            child: SwapDepositTokensPageContent(
              asset: SwapAsset.zec,
              amountText: preciseAmount,
              depositAddress: depositAddress,
              expiresInLabel: '16mins',
              onDeposited: () {},
            ),
          ),
        ),
      ),
    );

    final amountRight = find.byKey(
      const ValueKey('swap_deposit_amount_right_item'),
    );
    final amountText = find.descendant(
      of: amountRight,
      matching: find.text(preciseAmount),
    );
    final copyButton = find.byKey(const ValueKey('swap_copy_deposit_amount'));
    final detailsRect = tester.getRect(
      find.byKey(const ValueKey('swap_deposit_details')),
    );
    final amountRightRect = tester.getRect(amountRight);
    final amountLabel = find.descendant(
      of: find.byKey(const ValueKey('swap_deposit_details')),
      matching: find.text('Amount'),
    );

    expect(amountLabel, findsOneWidget);
    expect(tester.widget<Text>(amountLabel).overflow, TextOverflow.visible);
    expect(amountText, findsOneWidget);
    expect(tester.widget<Text>(amountText).overflow, TextOverflow.visible);
    expect(amountRightRect.width, greaterThan(120));
    expect(
      amountRightRect.right,
      closeTo(detailsRect.right - AppSpacing.sm, 0.01),
    );
    expect(
      tester.getRect(amountText).right,
      lessThanOrEqualTo(tester.getRect(copyButton).left - AppSpacing.xxs),
    );
  });

  testWidgets('deposit timeout uses theme-specific failure illustration', (
    tester,
  ) async {
    await tester.pumpWidget(
      _themeHarnessWithTheme(
        AppThemeData.light,
        SwapDepositTimeoutPageContent(onRestart: () {}),
      ),
    );

    expect(find.text('Deposit tokens'), findsNothing);
    expect(find.text('Time’s up'), findsOneWidget);
    expect(find.text('Swap failed'), findsOneWidget);
    expect(find.text('Restart swap'), findsOneWidget);
    expect(
      tester
          .widget<AppButton>(
            find.byKey(const ValueKey('swap_deposit_restart_button')),
          )
          .variant,
      AppButtonVariant.secondary,
    );
    expect(
      (tester
                  .widget<Image>(
                    find.byKey(
                      const ValueKey('swap_deposit_timeout_illustration'),
                    ),
                  )
                  .image
              as AssetImage)
          .assetName,
      'assets/illustrations/desktop/swap_deposit_timeout_illustration.webp',
    );

    await tester.pumpWidget(
      _themeHarnessWithTheme(
        AppThemeData.dark,
        SwapDepositTimeoutPageContent(onRestart: () {}),
      ),
    );

    expect(
      (tester
                  .widget<Image>(
                    find.byKey(
                      const ValueKey('swap_deposit_timeout_illustration'),
                    ),
                  )
                  .image
              as AssetImage)
          .assetName,
      'assets/illustrations/desktop/swap_deposit_timeout_illustration.webp',
    );
  });

  testWidgets('a timeout whose deposit the user says they sent explains it '
      'went undetected', (tester) async {
    await tester.pumpWidget(
      _themeHarnessWithTheme(
        AppThemeData.light,
        SwapDepositTimeoutPageContent(
          onRestart: () {},
          onLateDeposit: () {},
          depositClaimed: true,
        ),
      ),
    );

    expect(find.text('Swap failed'), findsOneWidget);
    expect(
      find.text(
        'Your deposit wasn’t detected in time.\nIf it arrives late, NEAR may '
        'try to refund it to your refund address.',
      ),
      findsOneWidget,
    );
    expect(find.text('Sent a deposit?'), findsNothing);
    final check = find.byKey(const ValueKey('swap_support_prompt'));
    final restart = find.byKey(const ValueKey('swap_deposit_restart_button'));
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

    // Without a support sheet to open, the usual timeout stays.
    await tester.pumpWidget(
      _themeHarnessWithTheme(
        AppThemeData.light,
        SwapDepositTimeoutPageContent(onRestart: () {}, depositClaimed: true),
      ),
    );
    expect(find.text('Get help'), findsNothing);
    expect(
      find.text(
        'This deposit address is no longer valid.\nPlease, start '
        'another swap transaction.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('an expired swap the user marked as sent shows the claimed '
      'timeout in activity detail', (tester) async {
    await _setViewport(tester, const Size(1080, 720));
    final sessionStore = _FakeSwapPersistenceStore(
      initialIntents: [
        _persistedIntent(
          id: 'claimed-deposit',
          txHash: '',
          status: SwapIntentStatus.expired,
          nextAction: 'Start a fresh quote',
        ).copyWith(depositClaimedAt: DateTime.utc(2026, 5, 7, 10)),
      ],
    );
    final router = GoRouter(
      initialLocation: '/activity/swap/claimed-deposit?from=swap',
      routes: [_swapRoute(), _swapActivityRoute()],
    );

    await tester.pumpWidget(
      _routerHarness(
        router,
        seedSwapActivityFixtures: false,
        sessionStore: sessionStore,
        swapProvider: _FakeSwapProvider()
          ..unpaidDepositAddresses.add('claimed-deposit'),
      ),
    );
    await _pumpUntilPresent(
      tester,
      find.byKey(const ValueKey('swap_deposit_timeout_panel')),
    );
    await tester.pumpAndSettle();

    expect(find.text('Get help'), findsOneWidget);
    expect(find.text('Sent a deposit?'), findsNothing);
  });

  testWidgets('opening an expired swap checks its status once', (tester) async {
    await _setViewport(tester, const Size(1080, 720));
    final unpaid = _FakeSwapProvider()..unpaidDepositAddresses.add('unpaid');
    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/activity/swap/unpaid?from=swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        seedSwapActivityFixtures: false,
        swapProvider: unpaid,
        sessionStore: _FakeSwapPersistenceStore(
          initialIntents: [
            _persistedIntent(
              id: 'unpaid',
              txHash: '',
              status: SwapIntentStatus.expired,
              nextAction: 'Start a fresh quote',
            ),
          ],
        ),
      ),
    );
    await _pumpUntilPresent(
      tester,
      find.byKey(const ValueKey('swap_deposit_timeout_panel')),
    );
    await tester.pumpAndSettle();
    // Still unpaid: one check, and the timeout stays.
    expect(unpaid.statusRequests.map((r) => r.depositAddress), ['unpaid']);
    expect(
      find.byKey(const ValueKey('swap_deposit_timeout_panel')),
      findsOneWidget,
    );

    // The provider saw the deposit after the deadline: the swap moves on.
    final detected = _FakeSwapProvider();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/activity/swap/late?from=swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        seedSwapActivityFixtures: false,
        swapProvider: detected,
        sessionStore: _FakeSwapPersistenceStore(
          initialIntents: [
            _persistedIntent(
              id: 'late',
              txHash: '',
              status: SwapIntentStatus.expired,
              nextAction: 'Start a fresh quote',
            ),
          ],
        ),
      ),
    );
    await _pumpUntilPresent(
      tester,
      find.byKey(const ValueKey('swap_activity_detail_page')),
    );
    await tester.pumpAndSettle();
    expect(detected.statusRequests.map((r) => r.depositAddress), ['late']);
    expect(
      find.byKey(const ValueKey('swap_deposit_timeout_panel')),
      findsNothing,
    );
  });

  testWidgets('an expired swap opened during a refresh is checked after it', (
    tester,
  ) async {
    await _setViewport(tester, const Size(1080, 720));
    final gate = Completer<void>();
    final provider = _PendingExternalDepositSwapProvider(statusGate: gate);
    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/activity/swap/late?from=swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        seedSwapActivityFixtures: false,
        swapProvider: provider,
        sessionStore: _FakeSwapPersistenceStore(
          initialIntents: [
            _persistedIntent(id: 'open', txHash: 'open-tx'),
            _persistedIntent(
              id: 'late',
              txHash: '',
              status: SwapIntentStatus.expired,
              nextAction: 'Start a fresh quote',
            ),
          ],
        ),
      ),
    );
    await _pumpUntilPresent(
      tester,
      find.byKey(const ValueKey('swap_deposit_timeout_panel')),
    );
    await tester.pump();
    // The refresh of the open swap is still in flight.
    final requested = provider.statusRequests.map((r) => r.depositAddress);
    expect(requested, contains('open'));
    expect(requested, isNot(contains('late')));

    gate.complete();
    await tester.pumpAndSettle();
    expect(
      provider.statusRequests.where((r) => r.depositAddress == 'late'),
      hasLength(1),
    );
  });

  testWidgets(
    'expired deposit timeout content stays centered in activity detail',
    (tester) async {
      await _setViewport(tester, const Size(1080, 720));
      final sessionStore = _FakeSwapPersistenceStore(
        initialIntents: [
          _persistedIntent(
            id: 'expired-deposit',
            txHash: '',
            status: SwapIntentStatus.expired,
            nextAction: 'Start a fresh quote',
          ),
        ],
      );
      final router = GoRouter(
        initialLocation: '/activity/swap/expired-deposit?from=swap',
        routes: [_swapRoute(), _swapActivityRoute()],
      );

      await tester.pumpWidget(
        _routerHarness(
          router,
          seedSwapActivityFixtures: false,
          sessionStore: sessionStore,
          swapProvider: _FakeSwapProvider()
            ..unpaidDepositAddresses.add('expired-deposit'),
        ),
      );
      await _pumpUntilPresent(
        tester,
        find.byKey(const ValueKey('swap_deposit_timeout_panel')),
      );
      await tester.pumpAndSettle();

      expect(find.text('Time’s up'), findsOneWidget);
      expect(find.text('Restart swap'), findsOneWidget);
      // The redesigned detail pages drop the NEAR Intents attribution.
      expect(
        find.byKey(const ValueKey('swap_near_intents_attribution')),
        findsNothing,
      );
      final detailRect = tester.getRect(
        find.byKey(const ValueKey('swap_activity_detail_page')),
      );
      final timeoutRect = tester.getRect(
        find.byKey(const ValueKey('swap_deposit_timeout_panel')),
      );

      expect(timeoutRect.width, 340);
      expect(find.byKey(const ValueKey('swap_support_prompt')), findsOneWidget);
      expect(find.text('Restart swap').hitTestable(), findsOneWidget);
      expect(timeoutRect.center.dy, closeTo(detailRect.center.dy, 1));

      await tester.tap(find.text('Restart swap'));
      await tester.pumpAndSettle();

      expect(router.routerDelegate.currentConfiguration.uri.path, '/swap');
      final container = ProviderScope.containerOf(
        tester.element(find.byType(SwapScreen)),
        listen: false,
      );
      expect(container.read(swapStateProvider).payMode, isFalse);
    },
  );

  testWidgets('expired Pay restart returns to the prepared Pay composer', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final router = GoRouter(
      initialLocation: '/activity/swap/expired-pay?from=pay',
      routes: [_swapRoute(), _payRoute(), _swapActivityRoute()],
    );
    final payIntent =
        _persistedIntent(
          id: 'expired-pay',
          txHash: '',
          status: SwapIntentStatus.expired,
          nextAction: 'Start a fresh quote',
        ).copyWith(
          sellAmount: '2.45125 ZEC',
          receiveEstimate: '4 SOL',
          externalAsset: SwapAsset.sol,
          payMode: true,
        );
    final sessionStore = _FakeSwapPersistenceStore(
      initialIntents: [payIntent],
      initialPayAsset: SwapAsset.usdc,
    );

    await tester.pumpWidget(
      _routerHarness(
        router,
        seedSwapActivityFixtures: false,
        sessionStore: sessionStore,
        swapProvider: _FakeSwapProvider()
          ..unpaidDepositAddresses.add('expired-pay'),
        priceRefreshInterval: const Duration(seconds: 1),
      ),
    );
    await _pumpUntilPresent(tester, find.text('Restart swap'));

    await tester.tap(find.text('Restart swap'));
    await tester.pumpAndSettle();

    expect(router.routerDelegate.currentConfiguration.uri.path, '/pay');
    expect(find.byType(PayScreen), findsOneWidget);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(PayScreen)),
      listen: false,
    );
    final state = container.read(swapStateProvider);
    expect(state.payMode, isTrue);
    expect(state.externalAsset, SwapAsset.sol);
    expect(state.receiveAmountText, '4');
    expect(state.destinationText, '0x52908400098527886e0f7030069857d2e4169ee7');
    expect(container.read(paySelectedAssetProvider), SwapAsset.sol);

    await tester.pump(const Duration(seconds: 1));
    await tester.pump();

    expect(container.read(swapStateProvider).externalAsset, SwapAsset.sol);
    expect(container.read(paySelectedAssetProvider), SwapAsset.sol);
    expect(sessionStore.savedPayAsset, SwapAsset.sol);
  });

  testWidgets('Pay review uses the completed spendable snapshot during sync', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final router = GoRouter(initialLocation: '/pay', routes: [_payRoute()]);

    await tester.pumpWidget(
      _routerHarness(
        router,
        spendableBalance: BigInt.zero,
        displaySpendableBalance: BigInt.from(100000000),
        displaySpendableFreshness: SpendableBalanceFreshness.lastCompletedSync,
        seedSwapActivityFixtures: false,
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('pay_amount_input')),
      '25',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('pay_amount_continue_button')));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('pay_recipient_search_field')),
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('pay_select_recipient_button')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('pay_review_step')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('pay_review_blocked_reason')),
      findsNothing,
    );
    expect(
      tester
          .widget<AppButton>(find.byKey(const ValueKey('pay_confirm_button')))
          .onPressed,
      isNotNull,
    );
  });

  testWidgets('Pay contact row selects the clicked duplicate before review', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    const address = '0x52908400098527886e0f7030069857d2e4169ee7';
    final router = GoRouter(initialLocation: '/pay', routes: [_payRoute()]);

    await tester.pumpWidget(
      _routerHarness(
        router,
        seedSwapActivityFixtures: false,
        addressBookRepository: _FakeAddressBookRepository([
          const AddressBookContact(
            id: 'first',
            label: 'First',
            network: AddressBookNetwork.ethereum,
            address: address,
            profilePictureId: 'pfp-01',
            createdAtMs: 0,
            updatedAtMs: 0,
          ),
          const AddressBookContact(
            id: 'second',
            label: 'Second',
            network: AddressBookNetwork.ethereum,
            address: address,
            profilePictureId: 'pfp-02',
            createdAtMs: 1,
            updatedAtMs: 1,
          ),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('pay_amount_input')),
      '25',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('pay_amount_continue_button')));
    await tester.pumpAndSettle();

    expect(find.text('First'), findsOneWidget);
    expect(find.text('Second'), findsOneWidget);
    await tester.tap(find.text('Second'));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('pay_recipient_step')), findsOneWidget);
    expect(find.byKey(const ValueKey('pay_review_step')), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('pay_contact_second')),
        matching: find.byWidgetPredicate(
          (widget) => widget is AppIcon && widget.name == AppIcons.check,
        ),
      ),
      findsOneWidget,
    );
    final firstSelectionSlot = find.byKey(
      const ValueKey('pay_contact_selection_slot_first'),
    );
    final secondSelectionSlot = find.byKey(
      const ValueKey('pay_contact_selection_slot_second'),
    );
    expect(firstSelectionSlot, findsOneWidget);
    expect(secondSelectionSlot, findsOneWidget);
    expect(tester.getSize(firstSelectionSlot), const Size.square(18));
    expect(tester.getSize(secondSelectionSlot), const Size.square(18));
    expect(
      tester.getRect(firstSelectionSlot).center.dx,
      tester.getRect(secondSelectionSlot).center.dx,
    );
    expect(
      find.descendant(
        of: firstSelectionSlot,
        matching: find.byWidgetPredicate(
          (widget) => widget is AppIcon && widget.name == AppIcons.check,
        ),
      ),
      findsNothing,
    );
    expect(
      tester.widget(
        find.byKey(const ValueKey('pay_contact_row_surface_second')),
      ),
      isA<SizedBox>(),
    );
    expect(
      tester.widget<Text>(find.text('Second')).style?.fontWeight,
      tester.widget<Text>(find.text('First')).style?.fontWeight,
    );
    await tester.tap(find.byKey(const ValueKey('pay_select_recipient_button')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('pay_review_step')), findsOneWidget);
    expect(find.text('Second'), findsOneWidget);
    expect(find.text('First'), findsNothing);
  });

  testWidgets('Pay recovers a missing standard quote on the hidden route', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _FakeSwapProvider(standardLiquidityUnavailable: true);

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(initialLocation: '/pay', routes: [_payRoute()]),
        swapProvider: swapProvider,
        seedSwapActivityFixtures: false,
        addressBookRepository: _FakeAddressBookRepository([
          const AddressBookContact(
            id: 'merchant',
            label: 'Merchant',
            network: AddressBookNetwork.ethereum,
            address: '0x52908400098527886e0f7030069857d2e4169ee7',
            profilePictureId: 'pfp-01',
            createdAtMs: 0,
            updatedAtMs: 0,
          ),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: find.byKey(const ValueKey('pay_slippage_button')),
        matching: find.byWidgetPredicate(
          (widget) => widget is SwapConfidentialIcon && widget.on,
        ),
      ),
      findsNothing,
    );
    await tester.enterText(
      find.byKey(const ValueKey('pay_amount_input')),
      '25',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('pay_amount_continue_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Merchant'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('pay_select_recipient_button')));
    await tester.pumpAndSettle();

    expect(swapProvider.requests.single.confidential, isFalse);
    expect(find.text('No quote for this amount'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('pay_select_recipient_button')),
        matching: find.text('Get confidential quote'),
      ),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('pay_select_recipient_button')));
    await tester.pumpAndSettle();

    expect(swapProvider.requests.last.confidential, isTrue);
    expect(find.byKey(const ValueKey('pay_review_step')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('swap_confidential_route')),
      findsOneWidget,
    );
  });

  testWidgets('Pay retry waits for its original dynamic asset', (tester) async {
    await _setDesktopViewport(tester);
    final savedBaseUsdc = SwapAsset.live(
      assetId: 'saved-base-usdc',
      symbol: 'USDC',
      blockchain: 'base',
      decimals: 6,
    );
    final liveBaseUsdc = SwapAsset.live(
      assetId: 'live-base-usdc',
      symbol: 'USDC',
      blockchain: 'base',
      decimals: 6,
    );
    final swapProvider = _DeferredSupportedAssetsSwapProvider()
      ..unpaidDepositAddresses.add('dynamic-pay');
    final router = GoRouter(
      initialLocation: '/activity/swap/dynamic-pay?from=pay',
      routes: [_swapRoute(), _payRoute(), _swapActivityRoute()],
    );
    final payIntent =
        _persistedIntent(
          id: 'dynamic-pay',
          txHash: '',
          status: SwapIntentStatus.expired,
          nextAction: 'Start a fresh quote',
        ).copyWith(
          sellAmount: '1.5000 ZEC',
          receiveEstimate: '100 USDC',
          externalAsset: savedBaseUsdc,
          payMode: true,
          userExternalContactId: 'second',
        );
    final sessionStore = _DelayedPayAssetLoadSwapPersistenceStore(
      initialIntents: [payIntent],
      initialPayAsset: SwapAsset.usdc,
    );

    await tester.pumpWidget(
      _routerHarness(
        router,
        swapProvider: swapProvider,
        sessionStore: sessionStore,
        seedSwapActivityFixtures: false,
      ),
    );
    await _pumpUntilPresent(tester, find.text('Restart swap'));

    await tester.tap(find.text('Restart swap'));
    await _pumpUntilPresent(tester, find.byType(PayScreen));

    final container = ProviderScope.containerOf(
      tester.element(find.byType(PayScreen)),
      listen: false,
    );
    var state = container.read(swapStateProvider);
    expect(state.externalAsset, savedBaseUsdc);
    expect(state.receiveAmountText, '100');
    expect(state.destinationText, '0x52908400098527886e0f7030069857d2e4169ee7');
    expect(state.userExternalContactId, 'second');
    expect(
      tester
          .widget<AppButton>(
            find.byKey(const ValueKey('pay_amount_continue_button')),
          )
          .onPressed,
      isNull,
    );

    swapProvider.completeSupportedAssets([liveBaseUsdc]);
    await tester.pumpAndSettle();

    state = container.read(swapStateProvider);
    expect(state.externalAsset, liveBaseUsdc);
    expect(state.receiveAmountText, '100');
    expect(state.destinationText, '0x52908400098527886e0f7030069857d2e4169ee7');
    expect(state.userExternalContactId, 'second');
    expect(container.read(paySelectedAssetProvider), liveBaseUsdc);
    expect(
      tester
          .widget<AppButton>(
            find.byKey(const ValueKey('pay_amount_continue_button')),
          )
          .onPressed,
      isNotNull,
    );

    // A Pay preference load that started before the retry must not overwrite
    // the intent-pinned asset when it finishes later.
    sessionStore.completePayAssetLoad();
    await tester.pumpAndSettle();

    expect(container.read(swapStateProvider).externalAsset, liveBaseUsdc);
    expect(container.read(paySelectedAssetProvider), liveBaseUsdc);
  });

  testWidgets('Pay retry does not substitute an unsupported asset', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final savedBaseUsdc = SwapAsset.live(
      assetId: 'removed-base-usdc',
      symbol: 'USDC',
      blockchain: 'base',
      decimals: 6,
    );
    final swapProvider = _DeferredSupportedAssetsSwapProvider()
      ..unpaidDepositAddresses.add('removed-pay');
    final router = GoRouter(
      initialLocation: '/activity/swap/removed-pay?from=pay',
      routes: [_swapRoute(), _payRoute(), _swapActivityRoute()],
    );
    final payIntent =
        _persistedIntent(
          id: 'removed-pay',
          txHash: '',
          status: SwapIntentStatus.expired,
          nextAction: 'Start a fresh quote',
        ).copyWith(
          sellAmount: '1.5000 ZEC',
          receiveEstimate: '100 USDC',
          externalAsset: savedBaseUsdc,
          payMode: true,
        );

    await tester.pumpWidget(
      _routerHarness(
        router,
        swapProvider: swapProvider,
        sessionStore: _FakeSwapPersistenceStore(initialIntents: [payIntent]),
        seedSwapActivityFixtures: false,
      ),
    );
    await _pumpUntilPresent(tester, find.text('Restart swap'));

    await tester.tap(find.text('Restart swap'));
    await tester.pump();
    swapProvider.completeSupportedAssets(const [SwapAsset.usdc]);
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(PayScreen)),
      listen: false,
    );
    final state = container.read(swapStateProvider);
    expect(state.externalAsset, savedBaseUsdc);
    expect(container.read(paySelectedAssetProvider), savedBaseUsdc);
    expect(
      state.externalAssetSupportError(testL10n),
      'USDC on Base is not currently supported.',
    );
    expect(find.byKey(const ValueKey('pay_amount_error')), findsOneWidget);
    expect(
      tester
          .widget<AppButton>(
            find.byKey(const ValueKey('pay_amount_continue_button')),
          )
          .onPressed,
      isNull,
    );
  });

  testWidgets('swap status summary shows the captured fiat from the mapper', (
    tester,
  ) async {
    await _setViewport(tester, const Size(1080, 720));
    final sessionStore = _FakeSwapPersistenceStore(
      initialIntents: [
        _persistedIntent(
          id: 'status-fiat',
          txHash: '',
          status: SwapIntentStatus.complete,
          nextAction: 'Swap complete',
        ).copyWith(
          receiveEstimate: '123.45 USDC',
          fiatValueBasis: SwapFiatValueBasis(
            capturedAt: DateTime.utc(2026, 5, 7, 10),
            sellUsdUnitPrice: 70.1733333333,
            receiveUsdUnitPrice: 1,
          ),
        ),
      ],
    );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/activity/swap/status-fiat?from=swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        // Live pricing must NOT affect the page anymore — the captured fiat
        // basis is formatted once in the mapper and rendered verbatim.
        swapProvider: _PricingSwapProvider([200]),
        seedSwapActivityFixtures: false,
        sessionStore: sessionStore,
      ),
    );
    await _pumpUntilPresent(
      tester,
      find.byKey(const ValueKey('swap_review_info')),
    );
    await tester.pumpAndSettle();

    final summary = find.byKey(const ValueKey('swap_review_info'));
    // ZEC pay side shows the captured fiat (1.5 ZEC * 70.1733... = $105.26).
    expect(
      find.descendant(of: summary, matching: find.text(r'$105.26')),
      findsOneWidget,
    );
    // The external receive side carries the recipient address line, not a
    // recomputed fiat figure.
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('swap_review_info_receive')),
        matching: findAddressLineContaining('To: '),
      ),
      findsOneWidget,
    );
  });

  testWidgets('swap status draws the recorded confidential route', (
    tester,
  ) async {
    await _setViewport(tester, const Size(1080, 720));
    Future<void> pumpStatus({required bool confidential}) async {
      await tester.pumpWidget(
        _routerHarness(
          GoRouter(
            initialLocation: '/activity/swap/status-route?from=swap',
            routes: [_swapRoute(), _swapActivityRoute()],
          ),
          swapProvider: _PricingSwapProvider([200]),
          seedSwapActivityFixtures: false,
          sessionStore: _FakeSwapPersistenceStore(
            initialIntents: [
              _persistedIntent(
                id: 'status-route',
                txHash: '',
                status: SwapIntentStatus.complete,
                nextAction: 'Swap complete',
              ).copyWith(confidential: confidential),
            ],
          ),
        ),
      );
      await _pumpUntilPresent(
        tester,
        find.byKey(const ValueKey('swap_review_info')),
      );
      await tester.pumpAndSettle();
    }

    await pumpStatus(confidential: true);
    expect(
      find.byKey(const ValueKey('swap_confidential_route')),
      findsOneWidget,
    );

    // Drop the first ProviderScope so its swap state does not carry over.
    await tester.pumpWidget(const SizedBox());
    await pumpStatus(confidential: false);
    expect(find.byKey(const ValueKey('swap_confidential_route')), findsNothing);
  });

  testWidgets('status progress route shows the animated active-step loader', (
    tester,
  ) async {
    await tester.pumpWidget(_themeHarness(_statusTestPage()));

    // The redesigned summary is the shared SwapReviewInfo block, which shows a
    // chain badge for the external asset and none for ZEC.
    final summary = find.byKey(const ValueKey('swap_review_info'));
    expect(summary, findsOneWidget);
    expect(
      find.descendant(
        of: summary,
        matching: find.byKey(const ValueKey('swap_asset_chain_badge_zec')),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: summary,
        matching: find.byKey(const ValueKey('swap_asset_chain_badge_usdc')),
      ),
      findsOneWidget,
    );

    // The in-progress (liveQuote) state animates the active step's loader. The
    // old pulsing live-quote LED and the standalone explorer button are gone.
    final loader = tester.widget<AppIcon>(
      find.byKey(const ValueKey('swap_status_active_step_loader')),
    );
    expect(loader.name, AppIcons.loader);
    expect(loader.animated, isTrue);
    expect(
      find.byKey(const ValueKey('swap_status_active_step_spinner_rotation')),
      findsNothing,
    );

    expect(
      tester
          .getSize(
            find.byKey(const ValueKey('swap_activity_route_step_0_active')),
          )
          .height,
      90,
    );
    expect(
      tester
          .getSize(
            find.byKey(const ValueKey('swap_activity_route_step_1_pending')),
          )
          .height,
      37,
    );

    final firstLineRect = tester.getRect(
      find.byKey(const ValueKey('swap_activity_route_step_0_line')),
    );
    final secondLineRect = tester.getRect(
      find.byKey(const ValueKey('swap_activity_route_step_1_line')),
    );
    expect(firstLineRect.center.dx, secondLineRect.center.dx);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('status summary fits a long pay amount via FittedBox', (
    tester,
  ) async {
    await tester.pumpWidget(
      _themeHarness(
        _statusTestPage(
          payAmountText: r'999,999.99 $SHIT',
          receiveAmountText: '0.251 ZEC',
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    _expectReviewInfoAmountFits(
      tester,
      sideKey: const ValueKey('swap_review_info_pay'),
      amountText: r'999,999.99 $SHIT',
    );
    _expectReviewInfoAmountFits(
      tester,
      sideKey: const ValueKey('swap_review_info_receive'),
      amountText: '0.251 ZEC',
    );
  });

  testWidgets('status summary fits a long receive amount via FittedBox', (
    tester,
  ) async {
    await tester.pumpWidget(
      _themeHarness(
        _statusTestPage(
          payAmountText: '0.251 ZEC',
          receiveAmountText: r'999,999.99 $SHIT',
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    _expectReviewInfoAmountFits(
      tester,
      sideKey: const ValueKey('swap_review_info_pay'),
      amountText: '0.251 ZEC',
    );
    _expectReviewInfoAmountFits(
      tester,
      sideKey: const ValueKey('swap_review_info_receive'),
      amountText: r'999,999.99 $SHIT',
    );
  });

  testWidgets('status summary fits both long card amounts via FittedBox', (
    tester,
  ) async {
    await tester.pumpWidget(
      _themeHarness(
        _statusTestPage(
          payAmountText: r'999,999.99 $SHIT',
          receiveAmountText: '888,888.88 USDC',
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    _expectReviewInfoAmountFits(
      tester,
      sideKey: const ValueKey('swap_review_info_pay'),
      amountText: r'999,999.99 $SHIT',
    );
    _expectReviewInfoAmountFits(
      tester,
      sideKey: const ValueKey('swap_review_info_receive'),
      amountText: '888,888.88 USDC',
    );
  });

  testWidgets('status terminal details lead with the Status row', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _themeHarnessWithOverlay(
        _statusTestPage(
          title: 'Swap completed',
          statusLabel: 'Completed',
          badgeKind: SwapStatusBadgeKind.completed,
          showTabs: false,
          details: const [
            SwapStatusDetailRowData(
              label: 'USDC deposit to',
              kind: SwapStatusDetailKind.depositAddress,
              value: '0x123kjhc ... 4x98g20',
              copyable: true,
            ),
            SwapStatusDetailRowData(
              label: 'Realized slippage',
              value: '0.25 USDC (0.27%)',
            ),
            SwapStatusDetailRowData(
              label: 'Timestamp',
              kind: SwapStatusDetailKind.timestamp,
              value: 'May 20, 2026 13:20',
            ),
            SwapStatusDetailRowData(
              label: 'Total fees',
              kind: SwapStatusDetailKind.totalFees,
              value: '~0.25 USDC',
              help: true,
            ),
          ],
        ),
      ),
    );

    // The terminal layout leads with the Status row inside the single detail
    // card; the old success/failed pill badge is gone.
    expect(
      find.byKey(const ValueKey('swap_status_detail_card')),
      findsOneWidget,
    );
    final statusRow = find.byKey(const ValueKey('swap_status_summary_row'));
    expect(statusRow, findsOneWidget);
    expect(
      find.descendant(of: statusRow, matching: find.text('Status')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: statusRow, matching: find.text('Completed')),
      findsOneWidget,
    );
    final completedIcon = tester.widget<AppIcon>(
      find.descendant(of: statusRow, matching: find.byType(AppIcon)),
    );
    expect(completedIcon.name, AppIcons.checkCircle);
    expect(completedIcon.size, 16);

    // The Status row sits above every detail row, including the Total fees row.
    final statusRowRect = tester.getRect(statusRow);
    final feeRowRect = tester.getRect(find.text('Total fees'));
    expect(statusRowRect.top, lessThan(feeRowRect.top));
    // A hairline divider precedes the trailing Total fees row.
    expect(
      find.byKey(const ValueKey('swap_status_detail_divider')),
      findsOneWidget,
    );

    await tester.pumpWidget(
      _themeHarnessWithOverlay(
        _statusTestPage(
          title: 'Swap failed',
          statusLabel: 'Failed',
          badgeKind: SwapStatusBadgeKind.failed,
          showTabs: false,
          details: const [
            SwapStatusDetailRowData(
              label: 'Refund to',
              kind: SwapStatusDetailKind.refundTo,
              value: '0x123kjhc ... 4x98g20',
            ),
            SwapStatusDetailRowData(
              label: 'Timestamp',
              kind: SwapStatusDetailKind.timestamp,
              value: 'May 20, 2026 13:20',
            ),
            SwapStatusDetailRowData(
              label: 'Total fees',
              kind: SwapStatusDetailKind.totalFees,
              value: '~0.25 USDC',
              help: true,
            ),
          ],
        ),
      ),
    );

    final failedStatusRow = find.byKey(
      const ValueKey('swap_status_summary_row'),
    );
    expect(
      find.descendant(of: failedStatusRow, matching: find.text('Failed')),
      findsOneWidget,
    );
    final failedIcon = tester.widget<AppIcon>(
      find.descendant(of: failedStatusRow, matching: find.byType(AppIcon)),
    );
    expect(failedIcon.name, AppIcons.warning);
    expect(failedIcon.size, 16);

    // The trailing fee row keeps label-left / value-then-help-icon-right order.
    final feeLabelRect = tester.getRect(find.text('Total fees'));
    final feeValueRect = tester.getRect(find.text('~0.25 USDC'));
    final finalDetailsRect = tester.getRect(
      find.byKey(const ValueKey('swap_final_details')),
    );
    final feeHelpIconRect = tester.getRect(
      find
          .descendant(
            of: find.byKey(const ValueKey('swap_final_details')),
            matching: find.byWidgetPredicate(
              (widget) => widget is AppIcon && widget.name == AppIcons.help,
            ),
          )
          .first,
    );
    expect(feeLabelRect.left, lessThan(feeValueRect.left));
    expect(feeValueRect.right, greaterThan(feeLabelRect.right));
    expect(feeValueRect.right, lessThan(feeHelpIconRect.left));
    // The shared ReviewListRow pill carries a 4px right padding (pr 4), so the
    // trailing help icon sits that pill padding (xxs) inside the row edge.
    expect(
      feeHelpIconRect.right,
      closeTo(finalDetailsRect.right - AppSpacing.xxs, 1),
    );
  });

  testWidgets('status progress advances skipped steps one at a time', (
    tester,
  ) async {
    await tester.pumpWidget(
      _themeHarness(
        _statusTestPage(
          progressIndex: 0,
          progressAdvanceInterval: const Duration(milliseconds: 20),
        ),
      ),
    );

    expect(
      find.byKey(const ValueKey('swap_activity_route_step_0_active')),
      findsOneWidget,
    );

    await tester.pumpWidget(
      _themeHarness(
        _statusTestPage(
          progressIndex: 2,
          progressAdvanceInterval: const Duration(milliseconds: 20),
        ),
      ),
    );

    expect(
      find.byKey(const ValueKey('swap_activity_route_step_1_active')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('swap_activity_route_step_2_active')),
      findsNothing,
    );

    await tester.pump(const Duration(milliseconds: 21));
    await tester.pump();

    expect(
      find.byKey(const ValueKey('swap_activity_route_step_2_active')),
      findsOneWidget,
    );

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('status progress text keeps title left and check time right', (
    tester,
  ) async {
    await tester.pumpWidget(_themeHarness(_statusTestPage(progressIndex: 1)));

    expect(
      tester
          .getSize(
            find.byKey(const ValueKey('swap_activity_route_step_1_title_row')),
          )
          .height,
      24,
    );

    final titleRect = tester.getRect(find.text('Deposit confirmation...'));
    final checkedRect = tester.getRect(find.text('Last check: just now'));
    final descriptionRect = tester.getRect(
      find.text('Confirming the deposit.'),
    );

    expect(titleRect.left, lessThan(checkedRect.left));
    expect(checkedRect.right, greaterThan(titleRect.right));
    // The active step's description sits flush with its title column; the
    // Figma block pads vertically, not horizontally.
    expect(descriptionRect.left - titleRect.left, closeTo(0, 1));
  });

  testWidgets('status details tab shows all rows in the detail card', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _themeHarnessWithOverlay(
        _statusTestPage(activeTab: SwapStatusTab.details),
      ),
    );

    // The redesigned details tab renders every row directly in the card —
    // there is no More/Less expansion stage anymore.
    expect(
      find.byKey(const ValueKey('swap_status_detail_card')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('swap_status_detail_rows')),
      findsOneWidget,
    );
    expect(find.text('More details'), findsNothing);
    expect(find.text('Less details'), findsNothing);
    expect(find.text('Slippage tolerance'), findsOneWidget);
    expect(find.text('Guaranteed minimum'), findsOneWidget);
    expect(find.text('Price protection'), findsNothing);
    expect(_tooltipWithMessage(swapFeeTooltip(testL10n)), findsOneWidget);
    expect(
      _tooltipWithMessage(swapGenericMinimumReceiveTooltip(testL10n)),
      findsOneWidget,
    );

    for (final tab in ['Swap progress', 'Transaction details']) {
      expect(
        find.ancestor(
          of: find.text(tab),
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is MouseRegion &&
                widget.cursor == SystemMouseCursors.click,
          ),
        ),
        findsOneWidget,
      );
    }

    final refundLabelRect = tester.getRect(find.text('USDC refund address'));
    final depositLabelRect = tester.getRect(find.text('Deposit USDC to'));
    final feeLabelRect = tester.getRect(find.text('Swap fee'));
    final feeValueRect = tester.getRect(find.text('Included in shown rate'));

    expect(feeLabelRect.left, lessThan(feeValueRect.left));
    expect((refundLabelRect.left - depositLabelRect.left).abs(), lessThan(1));
    expect((feeLabelRect.left - refundLabelRect.left).abs(), lessThan(1));
  });

  testWidgets(
    'pay activity renders the Figma progress status and address overlay',
    (tester) async {
      await _setDesktopViewport(tester);
      final payIntent =
          _persistedIntent(
            id: 'pay-progress',
            txHash: 'zec-shielded-spend-txid',
          ).copyWith(
            sellAmount: '2.45125 ZEC',
            receiveEstimate: '990 USDC',
            nearIntentHash: 'near-intent-hash-123',
            payMode: true,
            createdAt: DateTime(2026, 5, 25, 13, 30),
            fiatValueBasis: SwapFiatValueBasis(
              capturedAt: DateTime(2026, 5, 25, 13, 30),
              sellUsdUnitPrice: 403.93,
              receiveUsdUnitPrice: 990.12 / 990,
            ),
          );

      await tester.pumpWidget(
        _routerHarness(
          GoRouter(
            initialLocation: '/activity/swap/pay-progress?from=activity',
            routes: [_swapRoute(), _swapActivityRoute()],
          ),
          seedSwapActivityFixtures: false,
          sessionStore: _FakeSwapPersistenceStore(initialIntents: [payIntent]),
          swapProvider: _DeferredStatusSwapProvider(
            _statusSnapshot(id: 'pay-progress'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('pay_activity_status_content')),
        findsOneWidget,
      );
      expect(find.text('Pay in progress...'), findsOneWidget);
      expect(find.text('990 USDC'), findsOneWidget);
      expect(find.text(r'$990.12'), findsOneWidget);
      final amountAssetIcon = tester.widget<SwapAssetIcon>(
        find.descendant(
          of: find.byKey(const ValueKey('pay_status_amount_row')),
          matching: find.byType(SwapAssetIcon),
        ),
      );
      expect(amountAssetIcon.showChainBadge, isTrue);
      expect(find.text('New address'), findsOneWidget);
      expect(find.text(truncatedAddress(_reviewDestination)), findsOneWidget);
      expect(find.text('Payment progress'), findsOneWidget);
      expect(find.text('View on NEAR Intents'), findsOneWidget);
      expect(find.text('ZEC spent'), findsOneWidget);
      expect(find.text('Tx ID'), findsNothing);
      await tester.tap(find.text('Transaction details'));
      await tester.pumpAndSettle();
      expect(find.text('In progress'), findsOneWidget);
      expect(find.text('Timestamp'), findsOneWidget);
      expect(find.text('Tx ID'), findsOneWidget);
      expect(find.text('Converted from'), findsOneWidget);
      expect(find.text('2.45125 ZEC'), findsOneWidget);
      expect(find.text('Tx fee'), findsOneWidget);
      expect(find.text('Not reported'), findsOneWidget);
      expect(find.byKey(const ValueKey('swap_status_tabs')), findsOneWidget);
      expect(find.byKey(const ValueKey('swap_review_info')), findsNothing);
      expect(find.byKey(const ValueKey('pay_status_summary')), findsNothing);

      // The test font's full-em glyphs push the full-address action onto its
      // own line here; pay_activity_status_layout_test.dart pins the Figma
      // height with the app's fonts.
      expect(
        tester
            .getSize(find.byKey(const ValueKey('pay_status_review_info')))
            .width,
        396,
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('pay_status_detail_card'))),
        const Size(396, 257),
      );

      final toolbar = find.byType(AppPaneToolbar);
      expect(
        find.descendant(of: toolbar, matching: find.text('Activity')),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const ValueKey('pay_status_show_full_address')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Recipient address'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('verify_address_close_button')),
        findsOneWidget,
      );
    },
  );

  testWidgets('pay activity renders the Figma completed status', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final payIntent =
        _persistedIntent(
          id: 'pay-completed',
          txHash: 'zec-shielded-spend-txid',
          depositAddress: 't1bufatsuYMEZJ8watyV52rsNZ4CvaAzeBo',
          status: SwapIntentStatus.complete,
          nextAction: 'Payment complete',
        ).copyWith(
          sellAmount: '2.45125 ZEC',
          receiveEstimate: '990 USDC',
          nearIntentHash: 'near-intent-hash-123',
          payMode: true,
          createdAt: DateTime(2026, 5, 25, 13, 20),
          completedAt: DateTime(2026, 5, 25, 13, 30),
        );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/activity/swap/pay-completed?from=activity',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        seedSwapActivityFixtures: false,
        sessionStore: _FakeSwapPersistenceStore(initialIntents: [payIntent]),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Paid successfully'), findsOneWidget);
    expect(find.text('Completed'), findsOneWidget);
    expect(find.text('Pay in progress...'), findsNothing);
    expect(find.text('In progress'), findsNothing);
    expect(find.byKey(const ValueKey('swap_status_tabs')), findsNothing);
    final txIdRow = tester.widget<ReviewListRow>(
      find.byWidgetPredicate(
        (widget) => widget is ReviewListRow && widget.label == 'Tx ID',
      ),
    );
    expect(txIdRow.value, 't1bufats...CvaAzeBo');
    expect(txIdRow.onPressed, isNotNull);
  });

  testWidgets(
    'pay activity shows the ZEC deposit fee only after confirmation',
    (tester) async {
      await _setDesktopViewport(tester);
      const depositDisplayOrder =
          'ccdd00112233445566778899aabbccddeeff00112233445566778899aabbeeff';
      final depositWalletOrder = swapChainTxidToWalletTxidHex(
        depositDisplayOrder,
      )!;
      final payIntent = _persistedIntent(
        id: 'pay-confirmed-fee',
        txHash: depositDisplayOrder,
      ).copyWith(payMode: true);

      await tester.pumpWidget(
        _routerHarness(
          GoRouter(
            initialLocation: '/activity/swap/pay-confirmed-fee?from=activity',
            routes: [_swapRoute(), _swapActivityRoute()],
          ),
          seedSwapActivityFixtures: false,
          sessionStore: _FakeSwapPersistenceStore(initialIntents: [payIntent]),
          swapProvider: _DeferredStatusSwapProvider(
            _statusSnapshot(id: 'pay-confirmed-fee'),
          ),
          recentTransactions: [
            _sentZecTx(
              txidHex: depositWalletOrder,
              zatoshi: BigInt.from(245125000),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Transaction details'));
      await tester.pumpAndSettle();
      expect(find.text('0.00015 ZEC'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      final pendingIntent = _persistedIntent(
        id: 'pay-pending-fee',
        txHash: depositDisplayOrder,
      ).copyWith(payMode: true);
      await tester.pumpWidget(
        _routerHarness(
          GoRouter(
            initialLocation: '/activity/swap/pay-pending-fee?from=activity',
            routes: [_swapRoute(), _swapActivityRoute()],
          ),
          seedSwapActivityFixtures: false,
          sessionStore: _FakeSwapPersistenceStore(
            initialIntents: [pendingIntent],
          ),
          swapProvider: _DeferredStatusSwapProvider(
            _statusSnapshot(id: 'pay-pending-fee'),
          ),
          recentTransactions: [
            _sentZecTx(
              txidHex: depositWalletOrder,
              zatoshi: BigInt.from(245125000),
              minedHeight: BigInt.zero,
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Transaction details'));
      await tester.pumpAndSettle();
      expect(find.text('0.00015 ZEC'), findsNothing);
      final txFeeRow = tester.widget<ReviewListRow>(
        find.byWidgetPredicate(
          (widget) => widget is ReviewListRow && widget.label == 'Tx fee',
        ),
      );
      expect(txFeeRow.value, 'Not reported');
    },
  );

  testWidgets('pay activity loads a confirmed deposit fee outside recent 10', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    const depositDisplayOrder =
        'ccdd00112233445566778899aabbccddeeff00112233445566778899aabbeeff';
    final depositWalletOrder = swapChainTxidToWalletTxidHex(
      depositDisplayOrder,
    )!;
    final requests = <({String accountUuid, String walletTxid})>[];
    final payIntent = _persistedIntent(
      id: 'pay-archived-confirmed-fee',
      txHash: null,
      originChainTxHash: depositDisplayOrder,
    ).copyWith(payMode: true);

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation:
              '/activity/swap/pay-archived-confirmed-fee?from=activity',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        seedSwapActivityFixtures: false,
        sessionStore: _FakeSwapPersistenceStore(initialIntents: [payIntent]),
        swapProvider: _DeferredStatusSwapProvider(
          _statusSnapshot(id: 'pay-archived-confirmed-fee'),
        ),
        recentTransactions: [
          for (var i = 0; i < 10; i++)
            _sentZecTx(
              txidHex: i.toRadixString(16).padLeft(64, '0'),
              zatoshi: BigInt.from(100000000 + i),
            ),
        ],
        payDepositTransactionLoader:
            ({required accountUuid, required walletTxid}) async {
              requests.add((accountUuid: accountUuid, walletTxid: walletTxid));
              return _sentZecTx(
                txidHex: walletTxid,
                zatoshi: BigInt.from(245125000),
              );
            },
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Transaction details'));
    await tester.pumpAndSettle();
    expect(find.text('0.00015 ZEC'), findsOneWidget);
    expect(requests, [
      (accountUuid: 'account-1', walletTxid: depositWalletOrder),
    ]);
  });

  testWidgets('refunded Pay activity shows refund once and skips fee lookup', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    const depositDisplayOrder =
        'ccdd00112233445566778899aabbccddeeff00112233445566778899aabbeeff';
    final requests = <({String accountUuid, String walletTxid})>[];
    final payIntent =
        _persistedIntent(
          id: 'pay-failed-no-fee-content',
          txHash: null,
          originChainTxHash: depositDisplayOrder,
          status: SwapIntentStatus.failed,
        ).copyWith(
          payMode: true,
          providerRefundInfo: const SwapProviderRefundInfo(
            depositedAmountText: '1.5000 ZEC',
            refundedAmountText: '1.4999 ZEC',
            recordedRefundFeeText: '0.0001 ZEC',
          ),
        );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation:
              '/activity/swap/pay-failed-no-fee-content?from=activity',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        seedSwapActivityFixtures: false,
        sessionStore: _FakeSwapPersistenceStore(initialIntents: [payIntent]),
        payDepositTransactionLoader:
            ({required accountUuid, required walletTxid}) async {
              requests.add((accountUuid: accountUuid, walletTxid: walletTxid));
              return null;
            },
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('pay_activity_status_content')),
      findsOneWidget,
    );
    expect(find.text('Payment refunded'), findsOneWidget);
    expect(find.text('Refunded'), findsOneWidget);
    expect(find.text('Failed'), findsNothing);
    expect(find.text('Amount'), findsOneWidget);
    expect(find.byKey(const ValueKey('pay_status_amount_row')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('pay_status_recipient_row')),
      findsOneWidget,
    );
    expect(find.text('Recipient gets'), findsNothing);
    expect(find.text('New address'), findsOneWidget);
    expect(find.text('Refunded amount'), findsOneWidget);
    expect(find.text('1.4999 ZEC'), findsOneWidget);
    expect(find.text('Refund fee'), findsOneWidget);
    expect(find.text('Refund to'), findsOneWidget);
    expect(find.text('Rate'), findsNothing);
    expect(requests, isEmpty);
  });

  testWidgets('failed Pay activity keeps the Pay amount and recipient', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final payIntent =
        _persistedIntent(
          id: 'pay-failed-without-refund',
          txHash: null,
          status: SwapIntentStatus.failed,
        ).copyWith(
          payMode: true,
          providerRefundInfo: const SwapProviderRefundInfo(
            depositedAmountText: '1.5000 ZEC',
            refundedAmountText: '0 ZEC',
          ),
        );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation:
              '/activity/swap/pay-failed-without-refund?from=activity',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        seedSwapActivityFixtures: false,
        sessionStore: _FakeSwapPersistenceStore(initialIntents: [payIntent]),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('pay_activity_status_content')),
      findsOneWidget,
    );
    expect(find.text('Payment failed'), findsOneWidget);
    expect(find.text('Failed'), findsOneWidget);
    expect(find.byKey(const ValueKey('pay_status_amount_row')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('pay_status_recipient_row')),
      findsOneWidget,
    );
    expect(find.text('Refund to'), findsOneWidget);
    expect(find.text('Refunded amount'), findsNothing);
  });

  testWidgets('status details render address book labels with addresses', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _themeHarnessWithOverlay(
        _statusTestPage(
          activeTab: SwapStatusTab.details,
          details: const [
            SwapStatusDetailRowData(
              label: 'Account',
              kind: SwapStatusDetailKind.account,
              value: 'John',
            ),
            SwapStatusDetailRowData(
              label: 'USDC recipient',
              kind: SwapStatusDetailKind.recipient,
              value: '0x123kjhc ... 4x98g20',
              copyable: true,
              addressBookLabel: 'Treasury',
              addressNetwork: AddressBookNetwork.ethereum,
            ),
            SwapStatusDetailRowData(
              label: 'Swap fee',
              kind: SwapStatusDetailKind.swapFee,
              value: 'Included in shown rate',
              help: true,
            ),
          ],
        ),
      ),
    );

    expect(find.text('USDC recipient'), findsOneWidget);
    expect(find.text('Treasury'), findsOneWidget);
    expect(find.text('0x123kjhc ... 4x98g20'), findsOneWidget);
    expect(
      tester.widget<Text>(find.text('0x123kjhc ... 4x98g20')).overflow,
      isNull,
    );
    expect(
      find.ancestor(
        of: find.text('0x123kjhc ... 4x98g20'),
        matching: find.byType(FittedBox),
      ),
      findsOneWidget,
    );
    // The matched-contact cell renders the network chip beside the address.
    expect(find.byType(AddressBookNetworkIcon), findsOneWidget);
  });

  testWidgets('status details absorb saved address row overflow', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _themeHarnessWithOverlay(
        _statusTestPage(
          activeTab: SwapStatusTab.details,
          details: const [
            SwapStatusDetailRowData(
              label: 'Account',
              kind: SwapStatusDetailKind.account,
              value: 'John',
            ),
            SwapStatusDetailRowData(
              label: 'USDC recipient',
              kind: SwapStatusDetailKind.recipient,
              value: '0x1234567…89abc',
              copyable: true,
              addressBookLabel: 'eth account',
              addressNetwork: AddressBookNetwork.ethereum,
            ),
            SwapStatusDetailRowData(
              label: 'Deposit ZEC to',
              kind: SwapStatusDetailKind.depositAddress,
              value: 't1V4tMBk8 ... hunXYpe',
            ),
            SwapStatusDetailRowData(
              label: 'Swap fee',
              kind: SwapStatusDetailKind.swapFee,
              value: 'Included in shown rate',
              help: true,
            ),
            SwapStatusDetailRowData(
              label: 'Slippage tolerance',
              kind: SwapStatusDetailKind.slippageTolerance,
              value: '0.01 USDC (1.0%)',
            ),
            SwapStatusDetailRowData(
              label: 'Guaranteed minimum',
              kind: SwapStatusDetailKind.guaranteedMinimum,
              value: '52.00 USDC',
              help: true,
            ),
          ],
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(
      find.byKey(const ValueKey('swap_status_detail_rows')),
      findsOneWidget,
    );
    expect(find.text('eth account'), findsOneWidget);
    expect(find.text('Slippage tolerance'), findsOneWidget);
  });

  testWidgets('status details fit compact copyable rows without re-ellipsis', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    const fullAddress =
        '0x1111111111111111111111111111111111111111111111111111111111111111';
    final compactAddress = truncatedAddress(fullAddress);

    await tester.pumpWidget(
      _themeHarnessWithOverlay(
        _statusTestPage(
          activeTab: SwapStatusTab.details,
          details: [
            const SwapStatusDetailRowData(
              label: 'Account',
              kind: SwapStatusDetailKind.account,
              value: 'John',
            ),
            SwapStatusDetailRowData(
              label: 'Deposit USDC to',
              kind: SwapStatusDetailKind.depositAddress,
              value: compactAddress,
              copyable: true,
              copyText: fullAddress,
            ),
            SwapStatusDetailRowData(
              label: 'Swap fee',
              kind: SwapStatusDetailKind.swapFee,
              value: 'Included in shown rate',
              help: true,
            ),
          ],
        ),
      ),
    );

    final addressText = find.text(compactAddress);
    expect(addressText, findsOneWidget);
    expect(tester.widget<Text>(addressText).overflow, TextOverflow.visible);
    expect(
      find.ancestor(of: addressText, matching: find.byType(FittedBox)),
      findsOneWidget,
    );
  });

  testWidgets('status details fit compact explorer rows without re-ellipsis', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    const fullTxHash =
        '0x2222222222222222222222222222222222222222222222222222222222222222';
    const compactTxHash = '0x2222222 ... 2222222';

    await tester.pumpWidget(
      _themeHarnessWithOverlay(
        _statusTestPage(
          title: 'Swap completed',
          statusLabel: 'Completed',
          badgeKind: SwapStatusBadgeKind.completed,
          showTabs: false,
          details: [
            SwapStatusDetailRowData(
              label: 'USDC deposit tx',
              kind: SwapStatusDetailKind.sourceTx,
              value: compactTxHash,
              copyable: true,
              copyText: fullTxHash,
              linkUri: Uri.parse('https://example.com/tx/$fullTxHash'),
            ),
            const SwapStatusDetailRowData(
              label: 'Total fees',
              kind: SwapStatusDetailKind.totalFees,
              value: 'Included',
              help: true,
            ),
          ],
        ),
      ),
    );

    final txText = find.text(compactTxHash);
    expect(txText, findsOneWidget);
    expect(tester.widget<Text>(txText).overflow, TextOverflow.visible);
    expect(
      find.ancestor(of: txText, matching: find.byType(FittedBox)),
      findsOneWidget,
    );
  });

  testWidgets('swap tab renders composer and privacy check', (tester) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Swap'), findsWidgets);
    expect(find.byKey(const ValueKey('swap_page_title')), findsOneWidget);
    expect(find.byKey(const ValueKey('swap_desktop_monitor')), findsNothing);
    expect(find.text('Wait for shielding confirmation'), findsNothing);
    expect(
      find.byKey(const ValueKey('swap_monitor_open_activity_button')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('swap_monitor_refresh_button')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('swap_compact_ticket')), findsOneWidget);
    expect(find.byKey(const ValueKey('swap_rate_line')), findsOneWidget);
    expect(find.text('Draft'), findsNothing);
    expect(find.text('You pay'), findsOneWidget);
    expect(find.text('You receive'), findsOneWidget);
    expect(find.text('From'), findsNothing);
    expect(find.text('To'), findsNothing);
    expect(
      find.byKey(const ValueKey('swap_external_asset_selector')),
      findsWidgets,
    );
    expect(find.byKey(const ValueKey('swap_address_summary')), findsOneWidget);
    final addressFieldHeight = tester
        .getSize(find.byKey(const ValueKey('swap_address_summary')))
        .height;
    final addressFieldWidth = tester
        .getSize(find.byKey(const ValueKey('swap_address_summary')))
        .width;
    expect(addressFieldHeight, 32);
    // The trigger hugs up to 240 so the full empty label fits in the
    // real font (the square test font maxes the constraint out).
    expect(addressFieldWidth, closeTo(240, 1));
    expect(find.text('Ethereum recipient'), findsNothing);
    expect(find.text('Add recipient address...'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('swap_settlement_path_placeholder')),
      findsNothing,
    );
    expect(find.text('Settlement path'), findsNothing);
    expect(find.text('Enter a trade'), findsNothing);
    expect(find.text('Add recipient address'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('swap_near_intents_attribution')),
      findsOneWidget,
    );
    expect(
      tester.getSize(find.byKey(const ValueKey('swap_review_button'))).width,
      closeTo(232, 1),
    );
    expect(
      find.descendant(
        of: find.byType(SwapScreen),
        matching: find.byType(Tooltip),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('swap_review_button')),
        matching: find.byWidgetPredicate(
          (widget) => widget is AppIcon && widget.name != AppIcons.loader,
        ),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('swap_review_button')),
        matching: find.byType(Icon),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('swap_review_button')),
        matching: find.byType(SvgPicture),
      ),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('swap_fiat_value_mode_icon')),
      findsOneWidget,
    );
    final titleRect = tester.getRect(
      find.byKey(const ValueKey('swap_page_title')),
    );
    final ticketRect = tester.getRect(
      find.byKey(const ValueKey('swap_compact_ticket')),
    );
    final rateLineRect = tester.getRect(
      find.byKey(const ValueKey('swap_rate_line')),
    );
    final settingsRowRect = tester.getRect(
      find.byKey(const ValueKey('swap_settings_row')),
    );
    final reviewButtonRect = tester.getRect(
      find.byKey(const ValueKey('swap_review_button')),
    );
    final attributionRect = tester.getRect(
      find.byKey(const ValueKey('swap_near_intents_attribution')),
    );
    final attributionPoweredRect = tester.getRect(
      find.byKey(const ValueKey('swap_near_intents_powered_by')),
    );
    final attributionWordmarkRect = tester.getRect(
      find.byKey(const ValueKey('swap_near_intents_wordmark')),
    );
    // Pinned layout (pane taller than the design height): the title sits at
    // a fixed offset below the toolbar, the attribution slot + CTA pin to the
    // bottom, and the composer centers in the flexible middle — so the gaps
    // around the panel are the 24dp column gap plus equal centering slack.
    final paneRect = tester.getRect(find.byType(AppDesktopPane));
    expect(
      titleRect.top,
      closeTo(paneRect.top + AppPaneScrollScaffold.toolbarHeight + 16, 1),
    );
    final attributionSlotTop =
        attributionRect.top - (32 - attributionRect.height) / 2;
    final attributionSlotBottom =
        attributionRect.bottom + (32 - attributionRect.height) / 2;
    final slackAbove = ticketRect.top - titleRect.bottom - AppSpacing.md;
    final slackBelow =
        attributionSlotTop - settingsRowRect.bottom - AppSpacing.md;
    expect(slackAbove, greaterThanOrEqualTo(-1));
    expect(slackAbove, closeTo(slackBelow, 1));
    expect(
      reviewButtonRect.top - attributionSlotBottom,
      closeTo(AppSpacing.md, 1),
    );
    expect(ticketRect.height, lessThan(440));
    expect(reviewButtonRect.center.dx, closeTo(ticketRect.center.dx, 1));
    expect(settingsRowRect.height, closeTo(32, 1));
    expect(rateLineRect.center.dy, closeTo(settingsRowRect.center.dy, 1));
    expect(attributionRect.width, closeTo(90, 1));
    expect(attributionRect.height, closeTo(27.52, 1));
    expect(attributionPoweredRect.size.width, closeTo(64.296, 1));
    expect(attributionPoweredRect.size.height, closeTo(10.32, 1));
    expect(attributionWordmarkRect.size.width, closeTo(90, 1));
    expect(attributionWordmarkRect.size.height, closeTo(11, 1));
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('swap_near_intents_attribution')),
        matching: find.byType(SvgPicture),
      ),
      findsNWidgets(2),
    );
    final poweredBySvg = tester.widget<SvgPicture>(
      find.byKey(const ValueKey('swap_near_intents_powered_by')),
    );
    final poweredByLoader = poweredBySvg.bytesLoader;
    expect(poweredByLoader, isA<SvgAssetLoader>());
    expect(
      (poweredByLoader as SvgAssetLoader).assetName,
      'assets/icons/near_intents_powered_by.svg',
    );
    final wordmarkSvg = tester.widget<SvgPicture>(
      find.byKey(const ValueKey('swap_near_intents_wordmark')),
    );
    final wordmarkLoader = wordmarkSvg.bytesLoader;
    expect(wordmarkLoader, isA<SvgAssetLoader>());
    expect(
      (wordmarkLoader as SvgAssetLoader).assetName,
      'assets/icons/near_intents_wordmark.svg',
    );
    expect(
      attributionPoweredRect.center.dx,
      closeTo(attributionWordmarkRect.center.dx, 1),
    );
    expect(
      attributionWordmarkRect.top - attributionPoweredRect.bottom,
      closeTo(6.2, 1),
    );
    expect(attributionRect.center.dx, closeTo(ticketRect.center.dx, 1));
    // The lockup is centered inside its 32dp slot, so the button gap is the
    // 24dp column gap plus half the slot slack.
    expect(
      reviewButtonRect.top - attributionRect.bottom,
      closeTo(AppSpacing.md + (32 - attributionRect.height) / 2, 1),
    );
    expect(find.byKey(const ValueKey('swap_ticket_tabs')), findsNothing);
    expect(
      find.byKey(const ValueKey('swap_activity_open_count')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('swap_page_tab_activity')), findsNothing);
    expect(find.byKey(const ValueKey('swap_page_tab_requests')), findsNothing);
    expect(find.text('Privacy check'), findsNothing);
    expect(
      find.byKey(const ValueKey('swap_privacy_scope_provider')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('swap_privacy_scope_wallet')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('swap_privacy_scope_network')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('swap_queue_title')), findsNothing);
    expect(find.text('Status timeline'), findsNothing);
    expect(find.text('Receipt'), findsNothing);
  });

  testWidgets('swap modal overlay is constrained to the desktop pane', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        seedSwapActivityFixtures: false,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_address_summary')));
    await tester.pumpAndSettle();

    expect(find.text('Ethereum address or account'), findsOneWidget);
    expect(find.text('NEAR or Ethereum address'), findsNothing);

    final modalRect = tester.getRect(
      find.byKey(const ValueKey('swap_address_modal')),
    );
    final sidebarItemRect = tester.getRect(
      find.byKey(const ValueKey('sidebar_swap_button')),
    );

    final paneRect = tester.getRect(find.byType(AppDesktopPane));
    expect((modalRect.center.dx - paneRect.center.dx).abs(), lessThan(1));
    expect((modalRect.center.dy - paneRect.center.dy).abs(), lessThan(1));
    expect(modalRect.left, greaterThan(sidebarItemRect.right));
  });

  testWidgets('address scan modal is constrained to the desktop pane', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        seedSwapActivityFixtures: false,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_address_summary')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_address_scan_button')));
    await tester.pump(const Duration(milliseconds: 100));

    final modalRect = tester.getRect(
      find.byKey(const ValueKey('address_scan_modal')),
    );
    final cameraRect = tester.getRect(
      find.byKey(const ValueKey('address_scan_camera_viewport')),
    );
    final sidebarItemRect = tester.getRect(
      find.byKey(const ValueKey('sidebar_swap_button')),
    );

    expect(find.text('Scan the address QR code'), findsOneWidget);
    expect(find.byKey(const ValueKey('swap_address_modal')), findsNothing);
    final paneRect = tester.getRect(find.byType(AppDesktopPane));
    expect((modalRect.center.dx - paneRect.center.dx).abs(), lessThan(1));
    expect((modalRect.center.dy - paneRect.center.dy).abs(), lessThan(1));
    expect(modalRect.left, greaterThan(sidebarItemRect.right));
    expect(modalRect.size, const Size(312, 440));
    expect(cameraRect.size, const Size(272, 220));
  });

  testWidgets('address scanner checks the selected chain', (tester) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        seedSwapActivityFixtures: false,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_address_summary')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_address_scan_button')));
    await tester.pump(const Duration(milliseconds: 100));

    final scanner = tester.widget<AddressQrScanModal>(
      find.byType(AddressQrScanModal),
    );
    expect(
      (await scanner.resolve('https://example.com/pay')).error,
      testL10n.commonQrNoAddress,
    );
    expect(
      (await scanner.resolve(
        'zcash:t1HsdDMzmJfq4vc7T17XYjEkLMLvbgM1fCi',
      )).error,
      testL10n.addressScanWrongNetworkNamed('Zcash'),
    );
  });

  testWidgets('address scan modal content matches camera state layouts', (
    tester,
  ) async {
    Future<void> pumpStatus(
      AddressQrCameraStatus status, {
      Widget? cameraView,
      bool canChooseCamera = false,
      VoidCallback? onCameraTap,
      VoidCallback? onRetry,
    }) async {
      await tester.pumpWidget(
        LocalizedTestScope(
          child: _themeHarness(
            Center(
              child: AddressQrScanModalContent(
                status: status,
                cameraView: cameraView,
                canChooseCamera: canChooseCamera,
                onCameraTap: onCameraTap,
                onRetry: onRetry,
                onCancel: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    await pumpStatus(AddressQrCameraStatus.requesting);

    expect(
      tester.getSize(find.byKey(const ValueKey('address_scan_modal'))),
      const Size(312, 440),
    );
    expect(
      tester.getSize(find.byKey(const ValueKey('address_scan_camera_modal'))),
      const Size(272, 276),
    );
    expect(
      tester.getSize(
        find.byKey(const ValueKey('address_scan_camera_viewport')),
      ),
      const Size(272, 220),
    );
    expect(find.text('Grant access to your camera'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('address_scan_camera_footer_slot')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('address_scan_camera_border')),
      findsNothing,
    );

    await pumpStatus(AddressQrCameraStatus.denied, onRetry: () {});

    expect(find.text("You've denied Camera access"), findsOneWidget);
    expect(find.text('Request again'), findsOneWidget);
    expect(
      tester
          .getSize(find.byKey(const ValueKey('address_scan_retry_button')))
          .height,
      32,
    );
    expect(
      find.byKey(const ValueKey('address_scan_camera_footer_slot')),
      findsNothing,
    );

    await pumpStatus(
      AddressQrCameraStatus.active,
      cameraView: const ColoredBox(color: Color(0xFF2E3232)),
      canChooseCamera: true,
      onCameraTap: () {},
    );

    expect(
      tester
          .getSize(
            find.byKey(const ValueKey('address_scan_camera_footer_slot')),
          )
          .height,
      40,
    );
    expect(
      tester
          .getSize(find.byKey(const ValueKey('address_scan_camera_footer')))
          .height,
      36,
    );
    expect(
      find.byKey(const ValueKey('address_scan_camera_border')),
      findsOneWidget,
    );
    // The cancel is text-only visually but keeps the spec'd 196px-minimum
    // ghost hit area (it stretches with the modal content column).
    final cancelSize = tester.getSize(
      find.byKey(const ValueKey('address_scan_cancel_button')),
    );
    expect(cancelSize.height, 44);
    expect(cancelSize.width, greaterThanOrEqualTo(196));

    await pumpStatus(
      AddressQrCameraStatus.loading,
      cameraView: const ColoredBox(color: Color(0xFF2E3232)),
    );

    expect(find.byType(BackdropFilter), findsOneWidget);
    expect(
      find.byKey(const ValueKey('address_scan_loading_overlay')),
      findsOneWidget,
    );
    expect(find.text('Loading'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('address_scan_camera_border')),
      findsOneWidget,
    );
    expect(
      tester
          .getSize(
            find.byKey(const ValueKey('address_scan_camera_footer_slot')),
          )
          .height,
      40,
    );
  });

  testWidgets('swap address modal blocks a malformed recipient address', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        seedSwapActivityFixtures: false,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_address_summary')));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('swap_destination_field')),
      '0xnope',
    );
    await tester.pumpAndSettle();

    expect(find.text("Invalid EVM address"), findsOneWidget);
    final blockedButton = tester.widget<AppButton>(
      find.byKey(const ValueKey('swap_address_update_button')),
    );
    expect(blockedButton.onPressed, isNull);

    await tester.enterText(
      find.byKey(const ValueKey('swap_destination_field')),
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();

    expect(find.text("Invalid EVM address"), findsNothing);
    final allowedButton = tester.widget<AppButton>(
      find.byKey(const ValueKey('swap_address_update_button')),
    );
    expect(allowedButton.onPressed, isNotNull);

    await tester.tap(find.byKey(const ValueKey('swap_address_update_button')));
    await tester.pumpAndSettle();

    expect(
      _destinationSummaryText(tester),
      truncatedAddress(_reviewDestination),
    );
  });

  testWidgets('typed contact address shows the match line and names the chip', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    const contactAddress = '0xd1220a0cf47c7b9be7a2e6ba89f429762e7b9adb';

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        seedSwapActivityFixtures: false,
        addressBookRepository: _FakeAddressBookRepository([
          _addressBookContact(
            id: 'usdc',
            label: 'USDC Friend',
            network: AddressBookNetwork.ethereum,
            address: contactAddress,
          ),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_address_summary')));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('swap_destination_field')),
      contactAddress,
    );
    await tester.pumpAndSettle();

    // Live match feedback under the field while typing/pasting.
    expect(
      find.byKey(const ValueKey('swap_destination_contact_match')),
      findsOneWidget,
    );
    expect(find.text('USDC Friend'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('swap_destination_field')),
      '0xnope',
    );
    await tester.pumpAndSettle();
    // Format errors take priority over the match line.
    expect(
      find.byKey(const ValueKey('swap_destination_contact_match')),
      findsNothing,
    );

    await tester.enterText(
      find.byKey(const ValueKey('swap_destination_field')),
      contactAddress,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_address_update_button')));
    await tester.pumpAndSettle();

    // The composer chip shows the contact name instead of the raw address.
    expect(_destinationSummaryText(tester), 'USDC Friend');
  });

  testWidgets('swap address modal ignores keyboard submit of a bad address', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        seedSwapActivityFixtures: false,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_address_summary')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('swap_destination_field')),
      '0xnope',
    );
    await tester.pumpAndSettle();

    // Pressing keyboard "done" must not commit the malformed address.
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('swap_address_modal')), findsOneWidget);
    expect(_destinationSummaryText(tester), isEmpty);
  });

  testWidgets('swap review button surfaces an invalid destination address', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        seedSwapActivityFixtures: false,
      ),
    );
    await tester.pumpAndSettle();

    // Simulate a non-modal path (contact picker / retry) setting a malformed
    // address directly into state.
    final container = ProviderScope.containerOf(
      tester.element(find.byType(SwapScreen)),
      listen: false,
    );
    container.read(swapStateProvider.notifier).updateDestination('0xnope');
    await tester.pumpAndSettle();

    expect(find.text('Invalid EVM address'), findsOneWidget);
    final button = tester.widget<AppButton>(
      find.byKey(const ValueKey('swap_review_button')),
    );
    expect(button.onPressed, isNull);
  });

  testWidgets('swap address modal loads recipient address from contacts', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        seedSwapActivityFixtures: false,
        addressBookRepository: _FakeAddressBookRepository([
          _addressBookContact(
            id: 'usdc',
            label: 'USDC Friend',
            network: AddressBookNetwork.ethereum,
            address: '0xd1220a0cf47c7b9be7a2e6ba89f429762e7b9adb',
          ),
          _addressBookContact(
            id: 'usdc-second',
            label: 'Second USDC Friend',
            network: AddressBookNetwork.ethereum,
            address: '0xd1220a0cf47c7b9be7a2e6ba89f429762e7b9adb',
          ),
          _addressBookContact(
            id: 'zcash',
            label: 'Zcash Friend',
            network: AddressBookNetwork.zcash,
            address: 'u1zcashfriend',
          ),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_address_summary')));
    await tester.pumpAndSettle();
    final semantics = tester.ensureSemantics();
    expect(
      tester.getSemantics(
        find.byKey(const ValueKey('swap_address_scan_button')),
      ),
      isSemantics(label: 'Scan QR code', isButton: true),
    );
    expect(
      tester.getSemantics(
        find.byKey(const ValueKey('swap_address_contacts_button')),
      ),
      isSemantics(label: 'Open contacts', isButton: true),
    );
    semantics.dispose();
    await tester.tap(
      find.byKey(const ValueKey('swap_address_contacts_button')),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('address_book_contact_picker_modal')),
      findsOneWidget,
    );
    expect(find.text('USDC Friend'), findsOneWidget);
    expect(find.text('Second USDC Friend'), findsOneWidget);
    expect(find.text('Zcash Friend'), findsNothing);

    await tester.tap(
      find.byKey(
        const ValueKey('address_book_contact_picker_contact_usdc-second'),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('address_book_contact_picker_modal')),
      findsNothing,
    );
    // The chip shows the matched contact's name instead of the raw address.
    expect(_destinationSummaryText(tester), 'Second USDC Friend');
  });

  testWidgets('swap contact picker cancel returns to address editor', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        seedSwapActivityFixtures: false,
        addressBookRepository: _FakeAddressBookRepository([
          _addressBookContact(
            id: 'usdc',
            label: 'USDC Friend',
            network: AddressBookNetwork.ethereum,
            address: '0xd1220a0cf47c7b9be7a2e6ba89f429762e7b9adb',
          ),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_address_summary')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('swap_address_contacts_button')),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('address_book_contact_picker_modal')),
      findsOneWidget,
    );

    await tester.tap(find.bySemanticsLabel('Close contacts'));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('address_book_contact_picker_modal')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('swap_address_modal')), findsOneWidget);
  });

  testWidgets('swap address modal remembers submitted recipient', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final addressBookRepository = _FakeAddressBookRepository();

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        seedSwapActivityFixtures: false,
        addressBookRepository: addressBookRepository,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_address_summary')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('swap_destination_field')),
      '0xdbf03b407c01e7cd3cbea99509d93f8dddc8c6fb',
    );
    await tester.tap(
      find.byKey(const ValueKey('swap_address_remember_toggle')),
    );
    await tester.pumpAndSettle();

    // Remembered addresses are saved hands-free: no label or avatar form
    // appears, and the valid address alone enables Update.
    expect(
      find.byKey(const ValueKey('swap_address_nickname_field')),
      findsNothing,
    );
    await tester.tap(find.byKey(const ValueKey('swap_address_update_button')));
    await tester.pumpAndSettle();

    expect(addressBookRepository.contacts, hasLength(1));
    final saved = addressBookRepository.contacts.single;
    expect(saved.address, '0xdbf03b407c01e7cd3cbea99509d93f8dddc8c6fb');
    expect(saved.network, AddressBookNetwork.ethereum);
    // The label is auto-generated from the persona pool with an optional
    // numeric suffix, and the avatar is a valid random pick.
    expect(
      kGeneratedContactPersonas.any((p) => saved.label.startsWith(p)),
      isTrue,
      reason: 'generated label was ${saved.label}',
    );
    expect(
      kProfilePictureOptions.map((o) => o.id),
      contains(saved.profilePictureId),
    );
  });

  testWidgets('swap address modal warns when the address is already saved', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    const existing = '0x52908400098527886e0f7030069857d2e4169ee7';
    final addressBookRepository = _FakeAddressBookRepository([
      _addressBookContact(
        id: 'existing',
        label: 'Existing',
        network: AddressBookNetwork.ethereum,
        address: existing,
      ),
    ]);

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        seedSwapActivityFixtures: false,
        addressBookRepository: addressBookRepository,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_address_summary')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('swap_destination_field')),
      existing,
    );
    await tester.tap(
      find.byKey(const ValueKey('swap_address_remember_toggle')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_address_update_button')));
    // Let the async remember-path run and the toast appear; avoid
    // pumpAndSettle here since it would wait out the toast's auto-dismiss.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Already in your contacts'), findsOneWidget);
    // No duplicate created — still just the seeded contact.
    expect(addressBookRepository.contacts, hasLength(1));

    // Drain the toast's auto-dismiss timer so the test ends cleanly.
    await tester.pumpAndSettle(const Duration(seconds: 3));
  });

  testWidgets('swap clears the destination only when the chain changes', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        seedSwapActivityFixtures: false,
      ),
    );
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(SwapScreen)),
      listen: false,
    );
    final notifier = container.read(swapStateProvider.notifier);
    const ethAddress = '0x52908400098527886e0f7030069857d2e4169ee7';
    notifier.updateDestination(ethAddress);
    await tester.pumpAndSettle();

    // Same chain (Ethereum USDC -> Ethereum DAI): the address is kept.
    notifier.selectExternalAsset(SwapAsset.dai);
    await tester.pumpAndSettle();
    expect(container.read(swapStateProvider).destinationText, ethAddress);

    // Different chain (Ethereum -> Solana): the address is cleared.
    notifier.selectExternalAsset(SwapAsset.sol);
    await tester.pumpAndSettle();
    expect(container.read(swapStateProvider).destinationText, isEmpty);
  });

  testWidgets('swap address modal shows EVM contacts across chains', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final baseUsdc = SwapAsset.live(
      assetId: 'nep141:base-usdc.example',
      symbol: 'USDC',
      blockchain: 'base',
      decimals: 6,
    );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: _FakeSwapProvider(supportedAssets: [baseUsdc]),
        seedSwapActivityFixtures: false,
        addressBookRepository: _FakeAddressBookRepository([
          _addressBookContact(
            id: 'base',
            label: 'Base USDC Friend',
            network: AddressBookNetwork.base,
            address: '0xdc2d3454f7baf9f15c98e8f5d6a3cb5a5f1b2c3d',
          ),
          _addressBookContact(
            id: 'polygon',
            label: 'Polygon Friend',
            network: AddressBookNetwork.polygon,
            address: '0x583031d1113ad414f02576bd6afabfb302140225',
          ),
          _addressBookContact(
            id: 'solana',
            label: 'Solana Friend',
            network: AddressBookNetwork.solana,
            address: '7vfCXTUXx5WJV5JADk17DUJ4ksgau7utNKj4b963voxs',
          ),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_address_summary')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('swap_address_contacts_button')),
    );
    await tester.pumpAndSettle();

    // EVM addresses are interchangeable across chains, so a Polygon contact is
    // usable as a Base refund/recipient — both EVM contacts show.
    expect(find.text('Base USDC Friend'), findsOneWidget);
    expect(find.text('Polygon Friend'), findsOneWidget);
    // Non-EVM contacts stay hidden.
    expect(find.text('Solana Friend'), findsNothing);
  });

  testWidgets('swap address modal keeps non-EVM contact filtering exact', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: _FakeSwapProvider(supportedAssets: const [SwapAsset.sol]),
        seedSwapActivityFixtures: false,
        addressBookRepository: _FakeAddressBookRepository([
          _addressBookContact(
            id: 'solana',
            label: 'Solana Friend',
            network: AddressBookNetwork.solana,
            address: '7vfCXTUXx5WJV5JADk17DUJ4ksgau7utNKj4b963voxs',
          ),
          _addressBookContact(
            id: 'ethereum',
            label: 'Ethereum Friend',
            network: AddressBookNetwork.ethereum,
            address: '0x583031d1113ad414f02576bd6afabfb302140225',
          ),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_address_summary')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('swap_address_contacts_button')),
    );
    await tester.pumpAndSettle();

    // Solana addresses are chain-specific, so only the Solana contact shows.
    expect(find.text('Solana Friend'), findsOneWidget);
    expect(find.text('Ethereum Friend'), findsNothing);
  });

  testWidgets('fresh swap screen starts without seeded activity or requests', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        seedSwapActivityFixtures: false,
        sessionStore: _FakeSwapPersistenceStore(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('swap_compact_ticket')), findsOneWidget);
    expect(find.text('Current swap'), findsNothing);

    await _openActivitySurface(tester);

    expect(find.text('No activity yet'), findsOneWidget);
    expect(find.text('Recovery receipt'), findsNothing);

    await _openSwapSurface(tester);

    expect(
      find.byKey(const ValueKey('swap_request_inbox_panel')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('swap_request_list_panel')), findsNothing);
  });

  testWidgets('swap activity ignores sessions from another account', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final sessionStore = _FakeSwapPersistenceStore(
      initialIntents: [
        _persistedIntent(
          id: 't1other-account',
          txHash: 'other-account-txid',
          accountUuid: 'account-2',
        ),
      ],
    );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        seedSwapActivityFixtures: false,
        sessionStore: sessionStore,
      ),
    );
    await tester.pumpAndSettle();

    expect(sessionStore.loadedAccounts, ['account-1']);

    await _openActivitySurface(tester);

    expect(find.text('No activity yet'), findsOneWidget);
    expect(find.text('other-account-txid'), findsNothing);
  });

  testWidgets('account switch ignores stale persisted intent restore', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final sessionStore = _DelayedLoadSwapPersistenceStore(
      delayedAccounts: {'account-1'},
      initialIntents: [
        _persistedIntent(
          id: 'account-one-stale-swap',
          txHash: 'account-one-stale-txid',
          accountUuid: 'account-1',
        ),
        _persistedIntent(
          id: 'account-two-current-swap',
          txHash: 'account-two-current-txid',
          accountUuid: 'account-2',
        ),
      ],
    );
    final accountNotifier = _FakeSwapAccountNotifier(
      _twoAccountBootstrap.initialAccountState,
    );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        bootstrap: _twoAccountBootstrap,
        accountNotifier: () => accountNotifier,
        sessionStore: sessionStore,
        seedSwapActivityFixtures: false,
      ),
    );
    await tester.pump();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(SwapScreen)),
      listen: false,
    );
    await container.read(accountProvider.notifier).switchAccount('account-2');
    await tester.pump();
    await tester.pump();

    expect(
      container.read(swapStateProvider).intents.map((intent) => intent.id),
      ['account-two-current-swap'],
    );

    sessionStore.completeLoad('account-1');
    await tester.pump();
    await tester.pump();

    expect(
      container.read(swapStateProvider).intents.map((intent) => intent.id),
      ['account-two-current-swap'],
    );
  });

  testWidgets('account switch cancels in-flight quote review', (tester) async {
    await _setDesktopViewport(tester);
    final swapProvider = _DelayedQuoteSwapProvider();
    final accountNotifier = _FakeSwapAccountNotifier(
      _twoAccountBootstrap.initialAccountState,
    );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        bootstrap: _twoAccountBootstrap,
        accountNotifier: () => accountNotifier,
        swapProvider: swapProvider,
        seedSwapActivityFixtures: false,
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '1.5',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pump();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(SwapScreen)),
      listen: false,
    );
    await container.read(accountProvider.notifier).switchAccount('account-2');
    await tester.pump();

    swapProvider.completeQuote();
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('swap_review_panel')), findsNothing);
    expect(swapProvider.startedQuotes, isEmpty);
  });

  testWidgets('account switch restores composer preferences for the account', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final sessionStore = _FakeSwapPersistenceStore(
      initialPreferencesByAccount: const {
        'account-1': SwapComposerPreferences(
          direction: SwapDirection.zecToExternal,
          externalAsset: SwapAsset.usdc,
        ),
        'account-2': SwapComposerPreferences(
          direction: SwapDirection.externalToZec,
          externalAsset: SwapAsset.near,
        ),
      },
    );
    final accountNotifier = _FakeSwapAccountNotifier(
      _twoAccountBootstrap.initialAccountState,
    );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        bootstrap: _twoAccountBootstrap,
        accountNotifier: () => accountNotifier,
        sessionStore: sessionStore,
        seedSwapActivityFixtures: false,
      ),
    );
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(SwapScreen)),
      listen: false,
    );
    expect(
      container.read(swapStateProvider).slippageBps,
      defaultSwapSlippageBps,
    );

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '1.5',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();

    await container.read(accountProvider.notifier).switchAccount('account-2');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    final accountTwoState = container.read(swapStateProvider);
    expect(accountTwoState.direction, SwapDirection.externalToZec);
    expect(accountTwoState.externalAsset, SwapAsset.near);
    expect(accountTwoState.slippageBps, 200);
    expect(accountTwoState.amountText, isEmpty);
    expect(accountTwoState.destinationText, isEmpty);
    expect(sessionStore.loadPreferencesCount, 2);
  });

  testWidgets('pay asset selection manages recipient lifetime safely', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final sessionStore = _FakeSwapPersistenceStore(
      initialPreferences: const SwapComposerPreferences(
        direction: SwapDirection.zecToExternal,
        externalAsset: SwapAsset.dai,
      ),
    );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        sessionStore: sessionStore,
        seedSwapActivityFixtures: false,
      ),
    );
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(SwapScreen)),
      listen: false,
    );
    final notifier = container.read(swapStateProvider.notifier);

    expect(container.read(swapStateProvider).externalAsset, SwapAsset.dai);
    final savesBeforePay = sessionStore.savePreferencesCount;

    notifier.preparePayFromShieldedZec();
    notifier.updateDestination('0x52908400098527886e0f7030069857d2e4169ee7');
    notifier.selectPayExternalAsset(SwapAsset.sol);
    await tester.pump();

    expect(container.read(swapStateProvider).payMode, isTrue);
    expect(container.read(swapStateProvider).externalAsset, SwapAsset.sol);
    // Mobile is recipient-first, so its default selection path preserves what
    // the user entered even across chains.
    expect(container.read(swapStateProvider).destinationText, isNotEmpty);
    expect(sessionStore.savePreferencesCount, savesBeforePay);

    notifier.selectPayExternalAsset(
      SwapAsset.usdc,
      clearDestinationOnChainChange: true,
    );
    await tester.pump();

    expect(container.read(swapStateProvider).externalAsset, SwapAsset.usdc);
    expect(container.read(swapStateProvider).destinationText, isEmpty);

    notifier.updateDestination('0x52908400098527886e0f7030069857d2e4169ee7');
    notifier.selectPayExternalAsset(
      SwapAsset.dai,
      clearDestinationOnChainChange: true,
    );
    await tester.pump();

    // USDC and DAI share Ethereum, so a valid recipient remains useful.
    expect(container.read(swapStateProvider).destinationText, isNotEmpty);

    notifier.selectPayExternalAsset(SwapAsset.sol);
    await tester.pump();

    notifier.prepareSwapComposer();
    await tester.pump();

    final restoredSwapState = container.read(swapStateProvider);
    expect(restoredSwapState.payMode, isFalse);
    expect(restoredSwapState.externalAsset, SwapAsset.dai);
    expect(restoredSwapState.slippageBps, defaultSwapSlippageBps);
    expect(sessionStore.savePreferencesCount, savesBeforePay);

    notifier.selectExternalAsset(SwapAsset.eth);
    await tester.pump();

    expect(container.read(swapStateProvider).externalAsset, SwapAsset.eth);

    notifier.preparePayFromShieldedZec();
    await tester.pump();

    expect(container.read(swapStateProvider).payMode, isTrue);
    expect(container.read(swapStateProvider).externalAsset, SwapAsset.sol);
  });

  testWidgets(
    'swap falls back to USDC without preferences and preserves Pay asset',
    (tester) async {
      await _setDesktopViewport(tester);
      final sessionStore = _FakeSwapPersistenceStore();

      await tester.pumpWidget(
        _routerHarness(
          GoRouter(
            initialLocation: '/swap',
            routes: [_swapRoute(), _swapActivityRoute()],
          ),
          sessionStore: sessionStore,
          seedSwapActivityFixtures: false,
        ),
      );
      await tester.pumpAndSettle();

      final container = ProviderScope.containerOf(
        tester.element(find.byType(SwapScreen)),
        listen: false,
      );
      final notifier = container.read(swapStateProvider.notifier);

      notifier.preparePayFromShieldedZec();
      notifier.selectPayExternalAsset(SwapAsset.sol);
      await tester.pump();

      expect(container.read(swapStateProvider).externalAsset, SwapAsset.sol);

      notifier.prepareSwapComposer();

      // The fallback is synchronous, so Pay's asset never flashes in Swap
      // while the optional persisted preferences are loading.
      var swapState = container.read(swapStateProvider);
      expect(swapState.payMode, isFalse);
      expect(swapState.direction, SwapDirection.zecToExternal);
      expect(swapState.externalAsset, SwapAsset.usdc);

      await tester.pump();

      swapState = container.read(swapStateProvider);
      expect(swapState.externalAsset, SwapAsset.usdc);
      expect(sessionStore.savedPreferences, isNull);

      notifier.preparePayFromShieldedZec();
      await tester.pump();

      expect(container.read(swapStateProvider).payMode, isTrue);
      expect(container.read(swapStateProvider).externalAsset, SwapAsset.sol);
    },
  );

  testWidgets('pay persists its asset and keeps its quote settings separate', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final sessionStore = _FakeSwapPersistenceStore(
      initialPreferences: const SwapComposerPreferences(
        direction: SwapDirection.zecToExternal,
        externalAsset: SwapAsset.dai,
      ),
    );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        sessionStore: sessionStore,
        seedSwapActivityFixtures: false,
      ),
    );
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(SwapScreen)),
      listen: false,
    );
    final notifier = container.read(swapStateProvider.notifier);
    final savesBeforePay = sessionStore.savePreferencesCount;

    notifier.updateQuoteSettings(slippageBps: 150, confidential: true);

    notifier.preparePayFromShieldedZec();
    notifier.selectPayExternalAsset(SwapAsset.sol);
    await tester.pump();

    // The payout asset lands in the Pay-scoped store only.
    expect(sessionStore.savedPayAsset, SwapAsset.sol);
    expect(sessionStore.savePreferencesCount, savesBeforePay);

    expect(container.read(swapStateProvider).slippageBps, 200);
    expect(container.read(swapStateProvider).confidential, isFalse);
    notifier.updateQuoteSettings(slippageBps: 125, confidential: false);
    await tester.pump();

    // Pay slippage is session-only and must not rewrite the swap preference.
    expect(sessionStore.savePreferencesCount, savesBeforePay);

    notifier.prepareSwapComposer();
    await tester.pump();

    final restored = container.read(swapStateProvider);
    expect(restored.payMode, isFalse);
    expect(restored.externalAsset, SwapAsset.dai);
    expect(restored.slippageBps, 150);
    expect(restored.confidential, isTrue);

    notifier.preparePayFromShieldedZec();
    expect(container.read(swapStateProvider).slippageBps, 125);
    expect(container.read(swapStateProvider).confidential, isFalse);

    notifier.resetComposerQuoteSettings();
    expect(
      container.read(swapStateProvider).slippageBps,
      defaultSwapSlippageBps,
    );
    notifier.prepareSwapComposer();
    expect(
      container.read(swapStateProvider).slippageBps,
      defaultSwapSlippageBps,
    );
    expect(container.read(swapStateProvider).confidential, isFalse);
  });

  testWidgets('pay restores its saved payout asset on startup', (tester) async {
    await _setDesktopViewport(tester);
    final sessionStore = _FakeSwapPersistenceStore(
      initialPayAsset: SwapAsset.sol,
    );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        sessionStore: sessionStore,
        seedSwapActivityFixtures: false,
      ),
    );
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(SwapScreen)),
      listen: false,
    );
    container.read(swapStateProvider.notifier).preparePayFromShieldedZec();
    await tester.pump();

    final state = container.read(swapStateProvider);
    expect(state.payMode, isTrue);
    expect(state.externalAsset, SwapAsset.sol);
  });

  testWidgets('pay asset restore retries after a transient store failure', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final sessionStore = _FlakyPayAssetLoadSwapPersistenceStore();

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        sessionStore: sessionStore,
        seedSwapActivityFixtures: false,
      ),
    );
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(SwapScreen)),
      listen: false,
    );
    expect(sessionStore.payAssetLoadCount, 1);
    expect(container.read(paySelectedAssetProvider), SwapAsset.usdc);

    final restored = await container
        .read(swapStateProvider.notifier)
        .resolvePaySelectedAssetForEntry(accountUuid: 'account-1');

    expect(restored, SwapAsset.sol);
    expect(sessionStore.payAssetLoadCount, 2);
    expect(container.read(paySelectedAssetProvider), SwapAsset.sol);
  });

  testWidgets('account switch resets pay asset memory when none is saved', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final sessionStore = _FakeSwapPersistenceStore(
      initialPayAsset: SwapAsset.sol,
    );
    final accountNotifier = _FakeSwapAccountNotifier(
      _twoAccountBootstrap.initialAccountState,
    );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        bootstrap: _twoAccountBootstrap,
        accountNotifier: () => accountNotifier,
        sessionStore: sessionStore,
        seedSwapActivityFixtures: false,
      ),
    );
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(SwapScreen)),
      listen: false,
    );
    expect(container.read(paySelectedAssetProvider), SwapAsset.sol);
    container.read(swapStateProvider.notifier).preparePayFromShieldedZec();
    await tester.pump();
    expect(container.read(swapStateProvider).payMode, isTrue);
    expect(container.read(swapStateProvider).externalAsset, SwapAsset.sol);

    // account-2 has no saved pay asset: the memory must reset instead of
    // leaking account-1's selection into the mounted Pay composer.
    await container.read(accountProvider.notifier).switchAccount('account-2');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(container.read(paySelectedAssetProvider), SwapAsset.usdc);
    expect(container.read(swapStateProvider).payMode, isTrue);
    expect(container.read(swapStateProvider).externalAsset, SwapAsset.usdc);

    await container.read(accountProvider.notifier).switchAccount('account-1');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(container.read(paySelectedAssetProvider), SwapAsset.sol);
    expect(container.read(swapStateProvider).payMode, isTrue);
    expect(container.read(swapStateProvider).externalAsset, SwapAsset.sol);
  });

  testWidgets('account switch closes open swap activity detail', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final sessionStore = _FakeSwapPersistenceStore(
      initialIntents: [
        _persistedIntent(
          id: 'account-one-swap',
          txHash: 'account-one-txid',
          accountUuid: 'account-1',
        ),
        _persistedIntent(
          id: 'account-two-swap',
          txHash: 'account-two-txid',
          accountUuid: 'account-2',
        ),
      ],
    );
    final accountNotifier = _FakeSwapAccountNotifier(
      _twoAccountBootstrap.initialAccountState,
    );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        bootstrap: _twoAccountBootstrap,
        accountNotifier: () => accountNotifier,
        sessionStore: sessionStore,
        seedSwapActivityFixtures: false,
      ),
    );
    await tester.pumpAndSettle();

    await _openActivitySurface(tester);
    await _openActivityDetail(tester, 'account-one-swap');
    expect(
      find.byKey(const ValueKey('swap_activity_detail_page')),
      findsOneWidget,
    );

    final container = ProviderScope.containerOf(
      tester.element(find.byType(AppDesktopShell).first),
      listen: false,
    );
    await container.read(accountProvider.notifier).switchAccount('account-2');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(
      find.byKey(const ValueKey('swap_activity_detail_page')),
      findsNothing,
    );
    expect(find.text('Swapping...'), findsWidgets);

    await container.read(accountProvider.notifier).switchAccount('account-1');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('Swapping...'), findsWidgets);
    expect(
      find.byKey(const ValueKey('swap_activity_detail_page')),
      findsNothing,
    );
  });

  testWidgets('ZEC swap composer shows live balance and applies max amount', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final maxEstimator = _FakeSwapMaxAmountEstimator(
      maxZatoshi: BigInt.from(123390000),
    );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        seedSwapActivityFixtures: false,
        sessionStore: _FakeSwapPersistenceStore(),
        spendableBalance: BigInt.from(123450000),
        maxAmountEstimator: maxEstimator,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Max: 1.2345 ZEC'), findsOneWidget);
    expect(find.text('Max: 12.48 ZEC'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('swap_max_amount_button')));
    await tester.pumpAndSettle();

    expect(maxEstimator.requests, ['account-1']);
    expect(_fieldText(tester, 'swap_amount_field'), '1.2339');
  });

  testWidgets('ZEC swap composer masks the max balance in privacy mode', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final maxEstimator = _FakeSwapMaxAmountEstimator(
      maxZatoshi: BigInt.from(123390000),
    );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        bootstrap: _privacyModeBootstrap,
        seedSwapActivityFixtures: false,
        sessionStore: _FakeSwapPersistenceStore(),
        spendableBalance: BigInt.from(123450000),
        maxAmountEstimator: maxEstimator,
      ),
    );
    await tester.pumpAndSettle();

    // Privacy mode masks the available balance amount, not the "Max:" label.
    expect(find.text('Max: •••••• ZEC'), findsOneWidget);
    expect(find.text('Max: 1.2345 ZEC'), findsNothing);

    // The mask is display-only: tapping still applies the real max amount.
    await tester.tap(find.byKey(const ValueKey('swap_max_amount_button')));
    await tester.pumpAndSettle();
    expect(maxEstimator.requests, ['account-1']);
    expect(_fieldText(tester, 'swap_amount_field'), '1.2339');
  });

  testWidgets(
    'mobile ZEC swap composer masks the max balance in privacy mode',
    (tester) async {
      await _setViewport(tester, const Size(390, 844));

      await tester.pumpWidget(
        _routerHarness(
          GoRouter(
            initialLocation: '/swap',
            routes: [
              // The mobile shell supplies the Material ancestor in the app.
              GoRoute(
                path: '/swap',
                builder: (_, _) => const Material(child: MobileSwapScreen()),
              ),
            ],
          ),
          bootstrap: _privacyModeBootstrap,
          seedSwapActivityFixtures: false,
          sessionStore: _FakeSwapPersistenceStore(),
          spendableBalance: BigInt.from(123450000),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Max: •••••• ZEC'), findsOneWidget);
      expect(find.textContaining('1.2345'), findsNothing);
    },
  );

  testWidgets('ZEC max amount request keeps the max label spinner-free', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final maxEstimator = _CompletingSwapMaxAmountEstimator();

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        seedSwapActivityFixtures: false,
        sessionStore: _FakeSwapPersistenceStore(),
        spendableBalance: BigInt.from(123450000),
        maxAmountEstimator: maxEstimator,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_max_amount_button')));
    await tester.pump();

    expect(maxEstimator.requests, ['account-1']);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('swap_max_amount_button')),
        matching: find.byWidgetPredicate(
          (widget) => widget is AppIcon && widget.name == AppIcons.loader,
        ),
      ),
      findsNothing,
    );

    maxEstimator.complete(BigInt.from(123390000));
    await tester.pumpAndSettle();

    expect(_fieldText(tester, 'swap_amount_field'), '1.2339');
  });

  testWidgets('ZEC max amount ignores stale result after account switch', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final maxEstimator = _CompletingSwapMaxAmountEstimator();
    final accountNotifier = _FakeSwapAccountNotifier(
      _twoAccountBootstrap.initialAccountState,
    );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        bootstrap: _twoAccountBootstrap,
        accountNotifier: () => accountNotifier,
        seedSwapActivityFixtures: false,
        sessionStore: _FakeSwapPersistenceStore(),
        spendableBalance: BigInt.from(123450000),
        maxAmountEstimator: maxEstimator,
      ),
    );
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(SwapScreen)),
      listen: false,
    );
    unawaited(container.read(swapStateProvider.notifier).useMaxZecAmount());
    await tester.pump();

    expect(maxEstimator.requests, ['account-1']);

    await container.read(accountProvider.notifier).switchAccount('account-2');
    await tester.pump();

    maxEstimator.complete(BigInt.from(123390000));
    await tester.pumpAndSettle();

    final swapState = container.read(swapStateProvider);
    expect(swapState.amountText, isEmpty);
    expect(swapState.maxAmountLoading, isFalse);
  });

  testWidgets(
    'ZEC review is disabled when the amount reaches available balance',
    (tester) async {
      await _setDesktopViewport(tester);
      final swapProvider = _FakeSwapProvider();

      await tester.pumpWidget(
        _routerHarness(
          GoRouter(
            initialLocation: '/swap',
            routes: [_swapRoute(), _swapActivityRoute()],
          ),
          seedSwapActivityFixtures: false,
          spendableBalance: BigInt.from(100000000),
          swapProvider: swapProvider,
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('swap_amount_field')),
        '1',
      );
      await _enterDestinationText(
        tester,
        '0x52908400098527886e0f7030069857d2e4169ee7',
      );
      await tester.pumpAndSettle();

      expect(find.text('Max: 1 ZEC'), findsOneWidget);
      expect(find.text('Not enough ZEC'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('swap_review_button')));
      await tester.pumpAndSettle();

      expect(swapProvider.requests, isEmpty);
      expect(
        find.byKey(const ValueKey('swap_review_cancel_button')),
        findsNothing,
      );
    },
  );

  testWidgets('swap composer restores only the last attempted pair', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    final sessionStore = _FakeSwapPersistenceStore(
      initialPreferences: const SwapComposerPreferences(
        direction: SwapDirection.externalToZec,
        externalAsset: SwapAsset.near,
      ),
    );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        seedSwapActivityFixtures: false,
        sessionStore: sessionStore,
      ),
    );
    await tester.pumpAndSettle();

    expect(sessionStore.loadPreferencesCount, 1);
    expect(_fieldText(tester, 'swap_amount_field'), isEmpty);
    expect(_destinationSummaryText(tester), isEmpty);
    expect(find.text('Add refund address...'), findsOneWidget);
    expect(find.text('NEAR'), findsWidgets);
    expect(find.text('Wallet staging'), findsNothing);
    expect(find.text('2%'), findsWidgets);
  });

  testWidgets('swap composer preserves the saved live asset chain', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    final baseUsdc = SwapAsset.live(
      assetId: 'nep141:base-usdc.example',
      symbol: 'USDC',
      blockchain: 'base',
      decimals: 6,
    );
    final sessionStore = _FakeSwapPersistenceStore(
      initialPreferences: SwapComposerPreferences(
        direction: SwapDirection.zecToExternal,
        externalAsset: baseUsdc,
      ),
    );
    final swapProvider = _FakeSwapProvider(
      supportedAssets: [SwapAsset.usdc, baseUsdc, SwapAsset.near],
    );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        seedSwapActivityFixtures: false,
        sessionStore: sessionStore,
        swapProvider: swapProvider,
      ),
    );
    await tester.pumpAndSettle();

    expect(sessionStore.loadPreferencesCount, 1);
    expect(find.text('Base'), findsWidgets);
    expect(find.text('Ethereum recipient'), findsNothing);

    await tester.tap(
      find.byKey(const ValueKey('swap_external_asset_selector')).first,
    );
    await tester.pumpAndSettle();

    expect(find.text('USDC networks'), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('swap_asset_row_usdc')),
        matching: find.text('Ethereum'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(
          const ValueKey('swap_asset_row_nep141:base-usdc.example'),
        ),
        matching: find.text('Base'),
      ),
      findsOneWidget,
    );
    expect(find.text('USD Coin'), findsNothing);
    expect(find.text('Ethereum USDC'), findsNothing);
  });

  for (final savedSymbol in ['FUTURE', 'FUTURE_(DEPRECATED)']) {
    testWidgets('deprecated assets stay out of Swap and Pay ($savedSymbol)', (
      tester,
    ) async {
      await _setDesktopViewport(tester);
      final deprecatedAsset = SwapAsset.live(
        assetId: 'future-deprecated-asset',
        symbol: 'FUTURE_(DEPRECATED)',
        blockchain: 'eth',
        decimals: 6,
      );
      // Also cover preferences saved before the provider added the marker.
      final savedAsset = SwapAsset.live(
        assetId: deprecatedAsset.assetId!,
        symbol: savedSymbol,
        blockchain: 'eth',
        decimals: 6,
      );
      final sessionStore = _DelayedComposerPreferencesStore(
        initialPreferences: SwapComposerPreferences(
          direction: SwapDirection.zecToExternal,
          externalAsset: savedAsset,
        ),
        initialPayAsset: savedAsset,
      );
      await tester.pumpWidget(
        _routerHarness(
          GoRouter(
            initialLocation: '/swap',
            routes: [_swapRoute(), _swapActivityRoute()],
          ),
          seedSwapActivityFixtures: false,
          sessionStore: sessionStore,
          swapProvider: _FakeSwapProvider(
            supportedAssets: [SwapAsset.usdc, deprecatedAsset, SwapAsset.eth],
          ),
        ),
      );
      await tester.pumpAndSettle();

      final container = ProviderScope.containerOf(
        tester.element(find.byType(SwapScreen)),
        listen: false,
      );
      sessionStore.completePreferencesLoad();
      await tester.pumpAndSettle();

      final state = container.read(swapStateProvider);
      expect(state.supportedExternalAssets, [SwapAsset.usdc, SwapAsset.eth]);
      expect(state.externalAsset, SwapAsset.usdc);
      await tester.tap(
        find.byKey(const ValueKey('swap_external_asset_selector')).first,
      );
      await tester.pumpAndSettle();
      expect(find.text(deprecatedAsset.symbol), findsNothing);
      expect(find.text('USDC'), findsWidgets);

      container.read(swapStateProvider.notifier).preparePayFromShieldedZec();
      expect(container.read(swapStateProvider).externalAsset, SwapAsset.usdc);
      expect(container.read(paySelectedAssetProvider), SwapAsset.usdc);
    });
  }

  for (final deprecatedPrice in <double?>[0, null]) {
    for (final preferencesFirst in [true, false]) {
      for (final payMode in [false, true]) {
        final priceLabel = deprecatedPrice == null ? 'missing' : 'zero';
        final order = preferencesFirst ? 'preferences first' : 'pricing first';
        final flow = payMode ? 'Pay' : 'Swap';
        testWidgets(
          'unpriced deprecated $flow preference is reconciled ($priceLabel, $order)',
          (tester) async {
            await _setDesktopViewport(tester);
            final deprecatedAsset = SwapAsset.live(
              assetId: 'future-deprecated-asset',
              symbol: 'FUTURE_(DEPRECATED)',
              blockchain: 'eth',
              decimals: 6,
            );
            final savedAsset = SwapAsset.live(
              assetId: deprecatedAsset.assetId!,
              symbol: 'FUTURE',
              blockchain: 'eth',
              decimals: 6,
            );
            late final _FakeSwapPersistenceStore sessionStore;
            late final VoidCallback completePreferences;
            if (payMode) {
              final store = _DelayedPayAssetLoadSwapPersistenceStore(
                initialIntents: const [],
                initialPayAsset: savedAsset,
              );
              sessionStore = store;
              completePreferences = store.completePayAssetLoad;
            } else {
              final store = _DelayedComposerPreferencesStore(
                initialPreferences: SwapComposerPreferences(
                  direction: SwapDirection.zecToExternal,
                  externalAsset: savedAsset,
                ),
                initialPayAsset: savedAsset,
              );
              sessionStore = store;
              completePreferences = store.completePreferencesLoad;
            }
            final swapProvider = _DeferredCatalogPricingSwapProvider(
              supportedAssets: [
                SwapAsset.usdc,
                SwapAsset.eth,
                SwapAsset.sol,
                deprecatedAsset,
              ],
              usdPrices: {
                SwapAsset.zec: 100,
                SwapAsset.usdc: 1,
                SwapAsset.eth: 2500,
                deprecatedAsset: ?deprecatedPrice,
              },
            );
            await tester.pumpWidget(
              _routerHarness(
                GoRouter(
                  initialLocation: payMode ? '/pay' : '/swap',
                  routes: [_swapRoute(), _payRoute()],
                ),
                seedSwapActivityFixtures: false,
                sessionStore: sessionStore,
                swapProvider: swapProvider,
              ),
            );
            await tester.pumpAndSettle();
            final container = ProviderScope.containerOf(
              tester.element(
                payMode ? find.byType(PayScreen) : find.byType(SwapScreen),
              ),
              listen: false,
            );
            if (preferencesFirst) {
              completePreferences();
              await tester.pumpAndSettle();
              expect(
                payMode
                    ? container.read(paySelectedAssetProvider)
                    : container.read(swapStateProvider).externalAsset,
                savedAsset,
              );
              swapProvider.completePricing();
            } else {
              swapProvider.completePricing();
              await tester.pumpAndSettle();
              completePreferences();
            }
            await tester.pumpAndSettle();

            final state = container.read(swapStateProvider);
            // Unpriced ordinary assets must stay outside the priced picker too.
            expect(state.supportedExternalAssets, [
              SwapAsset.usdc,
              SwapAsset.eth,
            ]);
            expect(state.externalAsset, SwapAsset.usdc);
            expect(state.externalAssetIsAvailable, isTrue);
            expect(container.read(paySelectedAssetProvider), SwapAsset.usdc);
            expect(find.text(savedAsset.symbol), findsNothing);
            expect(find.text(deprecatedAsset.symbol), findsNothing);
          },
        );
      }
    }
  }

  for (final (savedForm, savedAsset, deprecatedSymbol) in [
    ('static', SwapAsset.usdc, 'USDC_(DEPRECATED)'),
    ('string', SwapAsset.fromPersistedJson('usdc')!, 'USDC(deprecated)'),
    (
      'map',
      SwapAsset.fromPersistedJson(SwapAsset.usdc.toPersistedJson())!,
      'USDC (Deprecated)',
    ),
  ]) {
    for (final preferencesFirst in [true, false]) {
      for (final payMode in [false, true]) {
        final order = preferencesFirst ? 'preferences first' : 'pricing first';
        final flow = payMode ? 'Pay' : 'Swap';
        testWidgets(
          'ID-less deprecated $flow preference is reconciled ($savedForm, $order)',
          (tester) async {
            await _setDesktopViewport(tester);
            final deprecatedAsset = SwapAsset.live(
              assetId: 'deprecated-usdc-eth',
              symbol: deprecatedSymbol,
              blockchain: 'eth',
              decimals: 6,
            );
            late final _FakeSwapPersistenceStore store;
            late final VoidCallback completePreferences;
            if (payMode) {
              final delayedStore = _DelayedPayAssetLoadSwapPersistenceStore(
                initialIntents: const [],
                initialPayAsset: savedAsset,
              );
              store = delayedStore;
              completePreferences = delayedStore.completePayAssetLoad;
            } else {
              final delayedStore = _DelayedComposerPreferencesStore(
                initialPreferences: SwapComposerPreferences(
                  direction: SwapDirection.zecToExternal,
                  externalAsset: savedAsset,
                ),
                initialPayAsset: savedAsset,
              );
              store = delayedStore;
              completePreferences = delayedStore.completePreferencesLoad;
            }
            final provider = _DeferredCatalogPricingSwapProvider(
              supportedAssets: [deprecatedAsset, SwapAsset.eth],
              usdPrices: {SwapAsset.zec: 100, SwapAsset.eth: 2500},
            );
            await tester.pumpWidget(
              _routerHarness(
                GoRouter(
                  initialLocation: payMode ? '/pay' : '/swap',
                  routes: [_swapRoute(), _payRoute()],
                ),
                seedSwapActivityFixtures: false,
                sessionStore: store,
                swapProvider: provider,
              ),
            );
            await tester.pumpAndSettle();
            final container = ProviderScope.containerOf(
              tester.element(
                payMode ? find.byType(PayScreen) : find.byType(SwapScreen),
              ),
              listen: false,
            );
            if (preferencesFirst) {
              completePreferences();
              await tester.pumpAndSettle();
              provider.completePricing();
            } else {
              provider.completePricing();
              await tester.pumpAndSettle();
              completePreferences();
            }
            await tester.pumpAndSettle();

            final state = container.read(swapStateProvider);
            expect(state.supportedExternalAssets, [SwapAsset.eth]);
            expect(state.externalAsset, SwapAsset.eth);
            expect(state.externalAssetIsAvailable, isTrue);
            expect(container.read(paySelectedAssetProvider), SwapAsset.eth);
            expect(find.text(savedAsset.symbol), findsNothing);
            expect(find.text(deprecatedAsset.symbol), findsNothing);
          },
        );
      }
    }
  }

  for (final (difference, symbol, chain, decimals, savedAsset) in [
    ('chain', 'ETH_(DEPRECATED)', 'base', 18, SwapAsset.eth),
    ('decimals', 'ETH_(DEPRECATED)', 'eth', 8, SwapAsset.eth),
    ('symbol', 'E_TH_(DEPRECATED)', 'eth', 18, SwapAsset.eth),
    ('active contract', 'ETH_(DEPRECATED)', 'eth', 18, SwapAsset.eth),
    (
      'provider ID',
      'ETH_(DEPRECATED)',
      'eth',
      18,
      SwapAsset.live(
        assetId: 'active-eth',
        symbol: 'ETH',
        blockchain: 'eth',
        decimals: 18,
      ),
    ),
  ]) {
    testWidgets('deprecated matching preserves a different $difference', (
      tester,
    ) async {
      await _setDesktopViewport(tester);
      final supportsSavedMarket = difference == 'active contract';
      final activeEth = SwapAsset.live(
        assetId: 'active-eth',
        symbol: 'ETH',
        blockchain: 'eth',
        decimals: 18,
      );
      final deprecatedAsset = SwapAsset.live(
        assetId: 'deprecated-eth',
        symbol: symbol,
        blockchain: chain,
        decimals: decimals,
      );
      final store = _DelayedComposerPreferencesStore(
        initialPreferences: SwapComposerPreferences(
          direction: SwapDirection.zecToExternal,
          externalAsset: savedAsset,
        ),
      );
      await tester.pumpWidget(
        _routerHarness(
          GoRouter(initialLocation: '/swap', routes: [_swapRoute()]),
          seedSwapActivityFixtures: false,
          sessionStore: store,
          swapProvider: _FakeSwapProvider(
            supportedAssets: [
              SwapAsset.usdc,
              if (supportsSavedMarket) activeEth,
              deprecatedAsset,
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      store.completePreferencesLoad();
      await tester.pumpAndSettle();

      final container = ProviderScope.containerOf(
        tester.element(find.byType(SwapScreen)),
        listen: false,
      );
      final state = container.read(swapStateProvider);
      expect(state.supportedExternalAssets, [
        SwapAsset.usdc,
        if (supportsSavedMarket) activeEth,
      ]);
      // Ordinary unsupported preferences must not be mistaken for deprecated
      // selections just because another market or provider ID was deprecated.
      expect(state.externalAsset, supportsSavedMarket ? activeEth : savedAsset);
      expect(state.externalAssetIsAvailable, supportsSavedMarket);
    });
  }

  testWidgets('a fully deprecated catalog leaves no selectable assets', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final deprecatedAsset = SwapAsset.live(
      assetId: 'future-deprecated-asset',
      symbol: 'FUTURE(DEPRECATED)',
      blockchain: 'eth',
      decimals: 6,
    );
    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        seedSwapActivityFixtures: false,
        swapProvider: _FakeSwapProvider(supportedAssets: [deprecatedAsset]),
      ),
    );
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(SwapScreen)),
      listen: false,
    );
    final state = container.read(swapStateProvider);
    expect(state.supportedExternalAssets, isEmpty);
    expect(state.externalAssetIsAvailable, isFalse);
    expect(state.canReviewQuote, isFalse);
    expect(find.text(deprecatedAsset.symbol), findsNothing);
  });

  testWidgets('swap composer explains an unsupported restored asset', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final baseUsdc = SwapAsset.live(
      assetId: 'removed-base-usdc',
      symbol: 'USDC',
      blockchain: 'base',
      decimals: 6,
    );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        seedSwapActivityFixtures: false,
        sessionStore: _FakeSwapPersistenceStore(
          initialPreferences: SwapComposerPreferences(
            direction: SwapDirection.zecToExternal,
            externalAsset: baseUsdc,
          ),
        ),
        swapProvider: _FakeSwapProvider(supportedAssets: const []),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '1',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();

    expect(
      find.text('USDC on Base is not currently supported.'),
      findsOneWidget,
    );
    final reviewButton = tester.widget<AppButton>(
      find.byKey(const ValueKey('swap_review_button')),
    );
    expect(reviewButton.onPressed, isNull);
  });

  testWidgets('swap asset selector exposes multi-chain external assets', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('swap_external_asset_selector')).first,
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('swap_external_asset_menu')),
      findsOneWidget,
    );
    expect(find.text('ETH'), findsOneWidget);
    expect(find.text('Ethereum'), findsWidgets);
    expect(find.text('Ethereum ETH'), findsNothing);

    await tester.enterText(
      find.byKey(const ValueKey('swap_asset_search_field')),
      'btc',
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('swap_asset_row_btc')), findsOneWidget);
    expect(find.text('BTC'), findsWidgets);
    expect(find.text('Bitcoin BTC'), findsNothing);
    expect(find.byKey(const ValueKey('swap_asset_row_sol')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('swap_asset_row_btc')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('swap_compact_ticket')), findsOneWidget);
    expect(find.text('You receive'), findsOneWidget);
    expect(find.text('BTC'), findsWidgets);
  });

  testWidgets('swap asset selector follows the live provider token list', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _FakeSwapProvider(
      supportedAssets: const [SwapAsset.usdc, SwapAsset.near],
    );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('swap_external_asset_selector')).first,
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('swap_asset_row_usdc')), findsOneWidget);
    expect(find.byKey(const ValueKey('swap_asset_row_near')), findsOneWidget);
    expect(find.byKey(const ValueKey('swap_asset_row_eth')), findsNothing);

    await tester.enterText(
      find.byKey(const ValueKey('swap_asset_search_field')),
      'sol',
    );
    await tester.pumpAndSettle();

    expect(find.text('No tokens or chains found'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('swap_asset_search_clear_button')),
      findsOneWidget,
    );
    final semantics = tester.ensureSemantics();
    expect(
      tester.getSemantics(
        find.byKey(const ValueKey('swap_asset_search_clear_button')),
      ),
      isSemantics(label: 'Clear search', isButton: true),
    );
    semantics.dispose();

    await tester.tap(
      find.byKey(const ValueKey('swap_asset_search_clear_button')),
    );
    await tester.pumpAndSettle();

    expect(find.text('No tokens or chains found'), findsNothing);
    expect(find.byKey(const ValueKey('swap_asset_row_usdc')), findsOneWidget);
    expect(find.byKey(const ValueKey('swap_asset_row_near')), findsOneWidget);
  });

  testWidgets('swap asset selector has a click cursor and closes outside', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
      ),
    );
    await tester.pumpAndSettle();

    final selectorCursor = tester.widget<MouseRegion>(
      find
          .ancestor(
            of: find
                .byKey(const ValueKey('swap_external_asset_selector'))
                .first,
            matching: find.byType(MouseRegion),
          )
          .first,
    );
    expect(selectorCursor.cursor, SystemMouseCursors.click);

    await tester.tap(
      find.byKey(const ValueKey('swap_external_asset_selector')).first,
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('swap_external_asset_menu')),
      findsOneWidget,
    );
    final assetModal = tester.widget<Container>(
      find.byKey(const ValueKey('swap_external_asset_menu')),
    );
    final assetDecoration = assetModal.decoration as BoxDecoration;
    expect(assetModal.clipBehavior, Clip.antiAlias);
    expect(assetDecoration.color, AppThemeData.light.colors.background.base);
    expect(assetDecoration.borderRadius, BorderRadius.circular(AppRadii.large));
    expect(assetDecoration.boxShadow, _figmaModalSurfaceShadows);
    expect(
      find.byKey(const ValueKey('swap_asset_chain_badge_usdc')),
      findsWidgets,
    );
    final assetScrollbar = tester.widget<RawScrollbar>(
      find.byKey(const ValueKey('swap_asset_selector_scrollbar')),
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('swap_external_asset_menu')),
        matching: find.byType(RawScrollbar),
      ),
      findsOneWidget,
    );
    expect(assetScrollbar.thickness, 6);
    expect(assetScrollbar.mainAxisMargin, 3);
    expect(assetScrollbar.crossAxisMargin, 3);
    final assetListGutter = tester.widget<Padding>(
      find.byKey(const ValueKey('swap_asset_selector_list_gutter')),
    );
    expect(
      assetListGutter.padding,
      const EdgeInsets.only(right: AppSpacing.sm),
    );
    final assetMenuWidth = tester
        .getSize(find.byKey(const ValueKey('swap_external_asset_menu')))
        .width;
    final usdcRowWidth = tester
        .getSize(find.byKey(const ValueKey('swap_asset_row_usdc')))
        .width;
    expect(usdcRowWidth, assetMenuWidth - 48);

    await tester.tapAt(const Offset(1200, 64));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('swap_external_asset_menu')),
      findsNothing,
    );
  });

  testWidgets(
    'quote settings keep Escape before editing and after selecting a preset',
    (tester) async {
      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _routerHarness(
          GoRouter(
            initialLocation: '/swap',
            routes: [_swapRoute(), _swapActivityRoute()],
          ),
          swapProvider: _FakeSwapProvider(),
          seedSwapActivityFixtures: false,
          sessionStore: _FakeSwapPersistenceStore(),
        ),
      );
      await tester.pumpAndSettle();
      final modal = find.byKey(const ValueKey('swap_slippage_modal'));
      await tester.tap(find.byKey(const ValueKey('swap_settings_button')));
      await tester.pumpAndSettle();
      expect(modal, findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(modal, findsNothing);

      await tester.tap(find.byKey(const ValueKey('swap_settings_button')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('swap_slippage_custom_input')),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('swap_slippage_100bps')));
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(modal, findsNothing);
    },
  );

  testWidgets('slippage settings are sent with the next quote request', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _FakeSwapProvider();
    final sessionStore = _FakeSwapPersistenceStore();

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
        seedSwapActivityFixtures: false,
        sessionStore: sessionStore,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_settings_button')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('swap_slippage_modal')), findsOneWidget);
    expect(find.text('Slippage'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('swap_slippage_200bps')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('swap_slippage_modal')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('swap_slippage_update_button')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('swap_slippage_modal')), findsNothing);
    expect(find.text('2%'), findsWidgets);
    expect(sessionStore.savedPreferences, isNull);

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '1.5',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();

    expect(swapProvider.requests.single.slippageBps, 200);
  });

  testWidgets(
    'turning confidential off in settings plays; other paths stay quiet',
    (tester) async {
      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _routerHarness(
          GoRouter(
            initialLocation: '/swap',
            routes: [_swapRoute(), _swapActivityRoute()],
          ),
          swapProvider: _FakeSwapProvider(),
          seedSwapActivityFixtures: false,
          sessionStore: _FakeSwapPersistenceStore(),
        ),
      );
      await tester.pumpAndSettle();
      final settings = find.byKey(const ValueKey('swap_settings_button'));
      final mark = find.descendant(
        of: settings,
        matching: find.byType(SwapConfidentialIcon),
      );
      // This harness runs with Reduce Motion, so the turn off is the colour
      // fade alone.
      Color? markColor() => tester
          .widget<AppIcon>(
            find.descendant(of: mark, matching: find.byType(AppIcon)),
          )
          .color;
      Future<void> flip() async {
        await tester.tap(settings);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('swap_confidential_switch')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('swap_slippage_update_button')),
        );
        await tester.pump();
      }

      await flip();
      await tester.pumpAndSettle();
      expect(tester.widget<SwapConfidentialIcon>(mark).on, isTrue);

      final crimson = markColor();
      await flip();
      await tester.pump(kSwapConfidentialConcealDuration * 0.4);
      expect(tester.widget<SwapConfidentialIcon>(mark).on, isFalse);
      final fading = markColor();
      await tester.pumpAndSettle();
      final muted = markColor();
      expect(fading, isNot(anyOf(crimson, muted)));

      // Leaving the surface resets the route without a play.
      await flip();
      await tester.pumpAndSettle();
      ProviderScope.containerOf(
        tester.element(settings),
      ).read(swapStateProvider.notifier).resetComposerQuoteSettings();
      await tester.pump();
      await tester.pump(kSwapConfidentialConcealDuration * 0.4);
      expect(tester.widget<SwapConfidentialIcon>(mark).on, isFalse);
      expect(markColor(), muted);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('the confidential setting sends the confidential route', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _FakeSwapProvider();

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
        seedSwapActivityFixtures: false,
        sessionStore: _FakeSwapPersistenceStore(),
      ),
    );
    await tester.pumpAndSettle();

    // The muted mark shows the setting exists; it turns crimson when on.
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('swap_settings_button')),
        matching: find.byType(SwapConfidentialIcon),
      ),
      findsOneWidget,
    );
    final mark = find.descendant(
      of: find.byKey(const ValueKey('swap_settings_button')),
      matching: find.byWidgetPredicate(
        (widget) => widget is SwapConfidentialIcon && widget.on,
      ),
    );
    expect(mark, findsNothing);
    await tester.tap(find.byKey(const ValueKey('swap_settings_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_confidential_switch')));
    await tester.pumpAndSettle();
    // Nothing applies until Update, and Cancel drops the choice.
    expect(mark, findsNothing);
    await tester.tap(find.byKey(const ValueKey('swap_slippage_cancel_button')));
    await tester.pumpAndSettle();
    expect(mark, findsNothing);
    await tester.tap(find.byKey(const ValueKey('swap_settings_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_confidential_switch')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_slippage_update_button')));
    await tester.pumpAndSettle();
    expect(mark, findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '1.5',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();

    expect(swapProvider.requests.single.confidential, isTrue);
    expect(find.byType(SwapReviewScreen), findsOneWidget);
    expect(
      find.byKey(const ValueKey('swap_confidential_route')),
      findsOneWidget,
    );
  });

  testWidgets('a missing standard quote offers the confidential route', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _FakeSwapProvider(standardLiquidityUnavailable: true);

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
        seedSwapActivityFixtures: false,
        sessionStore: _FakeSwapPersistenceStore(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '1.5',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();

    expect(swapProvider.requests.single.confidential, isFalse);
    expect(find.text('No quote for this amount'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('swap_review_button')),
        matching: find.text('Get confidential quote'),
      ),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('swap_confidential_route')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();

    expect(swapProvider.requests, hasLength(2));
    expect(swapProvider.requests.last.confidential, isTrue);
    expect(find.byType(SwapReviewScreen), findsOneWidget);
    expect(
      find.byKey(const ValueKey('swap_confidential_route')),
      findsOneWidget,
    );
  });

  testWidgets('custom slippage settings are sent with the next quote request', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _FakeSwapProvider();
    final sessionStore = _FakeSwapPersistenceStore();

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
        seedSwapActivityFixtures: false,
        sessionStore: sessionStore,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_settings_button')));
    await tester.pumpAndSettle();

    final description = find.byKey(const ValueKey('swap_slippage_description'));
    final explainerTop = tester.getBottomLeft(description).dy;
    final customCardTop = tester
        .getTopLeft(find.byKey(const ValueKey('swap_slippage_custom_card')))
        .dy;
    // Below the confidential setting, the Slippage heading carries its
    // explanation 4dp under it, then a 16dp gap before the presets.
    expect(
      tester.getTopLeft(description).dy -
          tester.getBottomLeft(find.text('Slippage')).dy,
      4,
    );
    expect(customCardTop - explainerTop, 160);
    expect(
      tester.getSize(find.byKey(const ValueKey('swap_slippage_50bps'))).height,
      40,
    );
    final customInputFinder = find.byKey(
      const ValueKey('swap_slippage_custom_input'),
    );
    final percentFinder = find.byKey(
      const ValueKey('swap_slippage_custom_percent'),
    );
    final placeholderInputWidth = tester.getSize(customInputFinder).width;
    expect(placeholderInputWidth, greaterThan(31));
    expect(
      tester.widget<TextField>(customInputFinder).textAlign,
      TextAlign.right,
    );
    expect(
      tester.getTopLeft(percentFinder).dx -
          tester.getTopRight(customInputFinder).dx,
      closeTo(4, 0.1),
    );

    await tester.enterText(
      find.byKey(const ValueKey('swap_slippage_custom_input')),
      '1.25',
    );
    await tester.pumpAndSettle();

    expect(tester.getSize(customInputFinder).width, placeholderInputWidth);
    expect(
      tester.getTopLeft(percentFinder).dx -
          tester.getTopRight(customInputFinder).dx,
      closeTo(4, 0.1),
    );

    await tester.tap(find.byKey(const ValueKey('swap_slippage_update_button')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('swap_slippage_modal')), findsNothing);
    expect(find.text('1.25%'), findsWidgets);
    expect(sessionStore.savedPreferences, isNull);

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '1.5',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();

    expect(swapProvider.requests.single.slippageBps, 125);
  });

  testWidgets(
    'custom slippage normalizes leading decimals without relaxing limits',
    (tester) async {
      await _setDesktopViewport(tester);
      final sessionStore = _FakeSwapPersistenceStore();
      await tester.pumpWidget(
        _routerHarness(
          GoRouter(
            initialLocation: '/swap',
            routes: [_swapRoute(), _swapActivityRoute()],
          ),
          swapProvider: _FakeSwapProvider(),
          seedSwapActivityFixtures: false,
          sessionStore: sessionStore,
        ),
      );
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(SwapScreen)),
        listen: false,
      );
      await tester.tap(find.byKey(const ValueKey('swap_settings_button')));
      await tester.pumpAndSettle();
      final field = find.byKey(const ValueKey('swap_slippage_custom_input'));
      await expectLeadingDecimalInput(
        tester,
        field,
        onIncompleteAmount: () {
          expect(
            tester
                .widget<AppButton>(
                  find.byKey(const ValueKey('swap_slippage_update_button')),
                )
                .onPressed,
            isNull,
          );
        },
      );
      final controller = tester.widget<TextField>(field).controller!;
      for (final invalid in ['0.555', '1234']) {
        await tester.enterText(field, invalid);
        await tester.pump();
        expect(controller.text, '0.5');
      }
      await tester.enterText(field, '5.01');
      await tester.pump();
      expect(
        tester
            .widget<AppButton>(
              find.byKey(const ValueKey('swap_slippage_update_button')),
            )
            .onPressed,
        isNull,
      );
      await tester.enterText(field, ',5');
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('swap_slippage_update_button')),
      );
      await tester.pumpAndSettle();
      expect(container.read(swapStateProvider).slippageBps, 50);
      expect(sessionStore.savedPreferences, isNull);
    },
  );

  testWidgets('custom slippage outside range disables update', (tester) async {
    await _setDesktopViewport(tester);
    final sessionStore = _FakeSwapPersistenceStore();

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        seedSwapActivityFixtures: false,
        sessionStore: sessionStore,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_settings_button')));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('swap_slippage_custom_input')),
      '15',
    );
    await tester.pumpAndSettle();

    expect(find.text('Slippage must be 0.1 - 5%'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('swap_slippage_update_button')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('swap_slippage_modal')), findsOneWidget);
    expect(sessionStore.savedPreferences, isNull);
  });

  testWidgets('slippage modal cancel keeps the existing setting', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final sessionStore = _FakeSwapPersistenceStore();

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        seedSwapActivityFixtures: false,
        sessionStore: sessionStore,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_settings_button')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_slippage_200bps')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_slippage_cancel_button')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('swap_slippage_modal')), findsNothing);
    expect(sessionStore.savedPreferences, isNull);
    expect(find.text('2%'), findsOneWidget);
  });

  testWidgets('draft conversion uses refreshed 1Click token prices', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _PricingSwapProvider(const [540.62]);

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
        seedSwapActivityFixtures: false,
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '0.01',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();

    expect(swapProvider.pricingRequests, 1);
    expect(_fieldText(tester, 'swap_receive_amount_field'), '5.40');
    expect(find.text('1 ZEC = 540.62 USDC'), findsOneWidget);
    expect(find.byKey(const ValueKey('swap_rate_line')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('swap_quote_details_strip')),
      findsNothing,
    );
  });

  testWidgets('Tor-blocked token list explains Tor instead of asset support', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: _TorBlockedPricingSwapProvider(),
        networkPrivacyState: const NetworkPrivacyState(
          torEnabled: true,
          status: NetworkPrivacyConnectionStatus.connected,
        ),
        seedSwapActivityFixtures: false,
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.text(
        'Swap is unavailable over Tor because the service blocked this '
        'connection.\nTurn off Tor in Settings to use swap.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('is not currently supported'), findsNothing);
  });

  testWidgets('Tor-blocked token list closes the Pay recipient step', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(initialLocation: '/pay', routes: [_payRoute()]),
        swapProvider: _PricingThenTorBlockedSwapProvider(),
        seedSwapActivityFixtures: false,
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('pay_amount_input')),
      '25',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('pay_amount_continue_button')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('pay_recipient_search_field')),
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();

    expect(
      tester
          .widget<AppButton>(
            find.byKey(const ValueKey('pay_select_recipient_button')),
          )
          .onPressed,
      isNotNull,
    );

    final container = ProviderScope.containerOf(
      tester.element(find.byType(PayScreen)),
      listen: false,
    );
    (container.read(networkPrivacyProvider.notifier)
            as _FakeNetworkPrivacyNotifier)
        .setStateForTest(
          const NetworkPrivacyState(
            torEnabled: true,
            status: NetworkPrivacyConnectionStatus.connected,
          ),
        );
    await tester.pumpAndSettle();

    expect(
      find.text(
        'Pay is unavailable over Tor because the service blocked this '
        'connection.\nTurn off Tor in Settings to pay.',
      ),
      findsOneWidget,
    );
    expect(
      tester
          .widget<AppButton>(
            find.byKey(const ValueKey('pay_select_recipient_button')),
          )
          .onPressed,
      isNull,
    );
  });

  testWidgets(
    'initial ordinary token-list failure keeps static assets usable',
    (tester) async {
      await _setDesktopViewport(tester);

      await tester.pumpWidget(
        _routerHarness(
          GoRouter(
            initialLocation: '/swap',
            routes: [_swapRoute(), _swapActivityRoute()],
          ),
          swapProvider: _InitialPricingFailureSwapProvider(),
          seedSwapActivityFixtures: false,
        ),
      );
      await tester.pumpAndSettle();

      final container = ProviderScope.containerOf(
        tester.element(find.byKey(const ValueKey('swap_amount_field'))),
      );
      final state = container.read(swapStateProvider);
      expect(state.supportedAssetsError, isNull);
      expect(state.supportedExternalAssets, isNotEmpty);
      expect(
        find.textContaining('Swap tokens could not be loaded'),
        findsNothing,
      );
    },
  );

  testWidgets('the first price load shows skeletons only for unknown values', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _PendingPricesSwapProvider();
    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
        seedSwapActivityFixtures: false,
        priceRefreshInterval: const Duration(seconds: 1),
      ),
    );
    await tester.pump();
    await tester.pump();

    // Nothing typed yet: only the rate is unknown.
    expect(find.byType(SwapSkeletonBar), findsOneWidget);
    expect(find.byKey(const ValueKey('swap_rate_skeleton')), findsOneWidget);
    expect(find.text(r'$0'), findsNWidgets(2));

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '1',
    );
    await tester.pump();
    // Rate, receive amount and both dollar values.
    expect(find.byType(SwapSkeletonBar), findsNWidgets(4));
    expect(find.textContaining('--'), findsNothing);
    expect(find.text('Retry'), findsNothing);

    // Automatic refreshes leave a slow load alone, so its reply still counts.
    await tester.pump(const Duration(seconds: 3));
    expect(swapProvider.pricingRequests, 1);
    swapProvider.prices.complete(
      SwapPricingSnapshot(usdPrices: {SwapAsset.zec: 800, SwapAsset.usdc: 1}),
    );
    await tester.pump();
    await tester.pump();
    expect(find.byType(SwapSkeletonBar), findsNothing);
    expect(find.text('1 ZEC = 800.00 USDC'), findsOneWidget);
    expect(_fieldText(tester, 'swap_receive_amount_field'), '800.00');
  });

  testWidgets('a failed first price load shows no rate until Retry works', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _InitialPricingFailureSwapProvider();
    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
        seedSwapActivityFixtures: false,
      ),
    );
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byKey(const ValueKey('swap_amount_field'))),
    );
    final notifier = container.read(swapStateProvider.notifier);
    notifier.selectExternalAsset(SwapAsset.usdt);

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '1',
    );
    await tester.pumpAndSettle();

    expect(_fieldText(tester, 'swap_receive_amount_field'), isEmpty);
    expect(find.text('--'), findsNWidgets(2));
    expect(find.text(r'$--'), findsNWidgets(2));
    expect(find.textContaining('1 ZEC ='), findsNothing);
    expect(find.textContaining('Prices could not be loaded'), findsOneWidget);

    // The unknown USDT amount is not carried over as "1".
    notifier.toggleDirection();
    expect(container.read(swapStateProvider).amountText, isEmpty);
    notifier.toggleDirection();
    notifier.updateAmount('1');

    await tester.pumpAndSettle();
    final retry = find.descendant(
      of: find.byKey(const ValueKey('swap_review_button')),
      matching: find.text('Retry'),
    );
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(find.textContaining('Prices could not be loaded'), findsOneWidget);

    swapProvider.failing = false;
    await tester.tap(retry);
    await tester.pumpAndSettle();

    expect(find.textContaining('Prices could not be loaded'), findsNothing);
    expect(find.text('Retry'), findsNothing);
    expect(find.text('Add recipient address'), findsOneWidget);
    expect(find.text('1 ZEC = 800.00 USDT'), findsOneWidget);
    expect(_fieldText(tester, 'swap_receive_amount_field'), '800.00');
  });

  testWidgets('turning Tor off retries after the direct route is ready', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _TorThenPricingSwapProvider();

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
        networkPrivacyState: const NetworkPrivacyState(
          torEnabled: true,
          status: NetworkPrivacyConnectionStatus.connected,
        ),
        seedSwapActivityFixtures: false,
      ),
    );
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byKey(const ValueKey('swap_amount_field'))),
    );
    final privacyNotifier =
        container.read(networkPrivacyProvider.notifier)
            as _FakeNetworkPrivacyNotifier;
    privacyNotifier.setStateForTest(
      const NetworkPrivacyState(
        torEnabled: false,
        status: NetworkPrivacyConnectionStatus.connecting,
      ),
    );
    await tester.pumpAndSettle();

    expect(swapProvider.pricingRequests, 1);
    expect(find.textContaining('unavailable over Tor'), findsOneWidget);

    privacyNotifier.setStateForTest(const NetworkPrivacyState.off());
    await tester.pumpAndSettle();

    expect(swapProvider.pricingRequests, 2);
    expect(find.textContaining('unavailable over Tor'), findsNothing);
  });

  testWidgets('a transient refresh failure keeps resolved swap assets usable', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _PricingThenFailureSwapProvider();

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
        seedSwapActivityFixtures: false,
        priceRefreshInterval: const Duration(seconds: 1),
      ),
    );
    await tester.pumpAndSettle();

    await tester.pump(const Duration(seconds: 1));
    await tester.pump();

    expect(swapProvider.pricingRequests, greaterThanOrEqualTo(2));
    expect(
      find.textContaining('Swap tokens could not be loaded'),
      findsNothing,
    );
  });

  testWidgets('direction toggle moves the output amount into the input', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _PricingSwapProvider(const [100]);

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
        seedSwapActivityFixtures: false,
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '1',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();

    expect(_fieldText(tester, 'swap_receive_amount_field'), '100.00');

    await tester.tap(
      find.byKey(const ValueKey('swap_direction_externalToZec')),
    );
    await tester.pumpAndSettle();

    expect(_fieldText(tester, 'swap_amount_field'), '100.00');
    expect(_fieldText(tester, 'swap_receive_amount_field'), '1.0000');
    expect(find.text('1 ZEC = 100.00 USDC'), findsOneWidget);
  });

  testWidgets('draft conversion refreshes token prices automatically', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _PricingSwapProvider(const [100, 200]);

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
        seedSwapActivityFixtures: false,
        priceRefreshInterval: const Duration(seconds: 1),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '1',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();

    expect(_fieldText(tester, 'swap_receive_amount_field'), '100.00');
    expect(find.text('1 ZEC = 100.00 USDC'), findsOneWidget);

    await tester.pump(const Duration(seconds: 1));
    await tester.pump();

    expect(swapProvider.pricingRequests, greaterThanOrEqualTo(2));
    expect(swapProvider.sawForcedRefresh, isTrue);
    expect(_fieldText(tester, 'swap_receive_amount_field'), '200.00');
    expect(find.text('1 ZEC = 200.00 USDC'), findsOneWidget);
  });

  testWidgets('price refresh keeps the review page open and warns on drift', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _PricingSwapProvider(const [100, 200]);

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
        seedSwapActivityFixtures: false,
        priceRefreshInterval: const Duration(seconds: 1),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '1',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('swap_review_panel')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('swap_review_amount_warning')),
      findsOneWidget,
    );

    await tester.pump(const Duration(seconds: 1));
    await tester.pump();

    expect(swapProvider.sawForcedRefresh, isTrue);
    expect(find.byKey(const ValueKey('swap_review_panel')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('swap_review_amount_warning')),
      findsOneWidget,
    );
  });

  testWidgets('activity tab renders status, recent swaps, and receipt', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
      ),
    );
    await tester.pumpAndSettle();

    await _openActivitySurface(tester);

    expect(find.text('Swapping...'), findsWidgets);
    expect(
      find.byKey(const ValueKey('swap_active_summary_panel')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('swap_activity_detail_page')),
      findsNothing,
    );
    expect(find.text('You pay'), findsNothing);
    expect(find.text('Privacy check'), findsNothing);

    await _openActivityDetail(tester, 'swap-8f29');

    expect(
      find.byKey(const ValueKey('swap_activity_detail_page')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('swap_status_title')), findsOneWidget);
    expect(find.text('Swap in progress...'), findsOneWidget);
    expect(find.text('Swap progress'), findsOneWidget);
    expect(find.text('Transaction details'), findsOneWidget);
    expect(find.text('Activity detail'), findsNothing);
    expect(find.byKey(const ValueKey('swap_review_info')), findsOneWidget);
    expect(find.text('Current swap'), findsNothing);
    _expectReviewInfoAmountFits(
      tester,
      sideKey: const ValueKey('swap_review_info_pay'),
      amountText: '2.4000 ZEC',
    );
    _expectReviewInfoAmountFits(
      tester,
      sideKey: const ValueKey('swap_review_info_receive'),
      amountText: '168.42 USDC',
    );
    expect(
      find.byKey(const ValueKey('swap_activity_route_step_2_active')),
      findsOneWidget,
    );
    // The detail surface scrolls through the shared pane scaffold: a 6px
    // overlay thumb pinned at the pane edge, with no reserved gutter. Scope
    // to the detail surface — the hosting screen has its own scaffold.
    final activityDetailScrollbar = tester.widget<RawScrollbar>(
      find.descendant(
        of: find.byKey(const ValueKey('swap_activity_detail_surface')),
        matching: find.byKey(AppPaneScrollScaffold.scrollbarKey),
      ),
    );
    expect(activityDetailScrollbar.thickness, 6);
    expect(activityDetailScrollbar.crossAxisMargin, 6);
    expect(find.text('Swap...'), findsOneWidget);
    expect(find.text('Technical details'), findsNothing);
    expect(find.text('Status timeline'), findsNothing);
    expect(find.text('Receipt'), findsNothing);
    expect(
      find.byKey(const ValueKey('swap_activity_copy_receipt_button')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('swap_status_refresh_button')),
      findsNothing,
    );
    expect(find.text('Copy redacted receipt'), findsNothing);

    await _closeActivityDetail(tester);

    expect(
      find.byKey(const ValueKey('swap_activity_detail_page')),
      findsNothing,
    );
  });

  testWidgets(
    'activity tab absorbs the matched ZEC receive into the swap group',
    (tester) async {
      await _setDesktopViewport(tester);

      // The provider hands back the destination hash in display order; the
      // wallet's transaction history stores the byte-reversed internal order.
      const destinationDisplayOrder =
          'aabbccddeeff00112233445566778899aabbccddeeff00112233445566778899';
      const receiveWalletOrder =
          '99887766554433221100ffeeddccbbaa99887766554433221100ffeeddccbbaa';
      // Sanity: the screen derives the same wallet-order hash the fake tx uses.
      expect(
        swapChainTxidToWalletTxidHex(destinationDisplayOrder),
        receiveWalletOrder,
      );

      final sessionStore = _FakeSwapPersistenceStore(
        initialIntents: [
          _persistedExternalToZecCompleteIntent(
            id: 'swap-receive-absorb',
            destinationChainTxHash: destinationDisplayOrder,
          ),
        ],
      );

      // 12.13 ZEC inbound payout (12.13 * 1e8 zatoshi).
      final receiveTx = _receivedZecTx(
        txidHex: receiveWalletOrder,
        zatoshi: BigInt.from(1213000000),
      );

      // The tap-through pushes a tx-status route whose builder first resolves
      // the wallet DB path (path_provider + secure storage). Stub both platform
      // interfaces so the path future completes; the FFI history/detail lookups
      // then fail fast and the screen renders from the initialTransaction extra.
      final previousPathProvider = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _FakePathProviderPlatform();
      addTearDown(() {
        PathProviderPlatform.instance = previousPathProvider;
      });
      final previousSecureStorage = FlutterSecureStoragePlatform.instance;
      FlutterSecureStoragePlatform.instance = _FakeSecureStoragePlatform(const {
        'zcash_wallet_db_name': 'zcash_wallet_test.db',
      });
      addTearDown(() {
        FlutterSecureStoragePlatform.instance = previousSecureStorage;
      });

      await tester.pumpWidget(
        _routerHarness(
          GoRouter(
            initialLocation: '/activity',
            routes: [
              _swapRoute(),
              _swapActivityRoute(),
              _activityTransactionRoute(),
            ],
          ),
          seedSwapActivityFixtures: false,
          sessionStore: sessionStore,
          recentTransactions: [receiveTx],
        ),
      );
      await _pumpUntilPresent(
        tester,
        find.byKey(const ValueKey('activity_screen_title_row')),
      );
      await tester.pump(const Duration(milliseconds: 250));

      // The completed swap group renders with its absorbed receive child,
      // carrying the real on-chain settled amount (not the quote estimate).
      expect(find.text('Swapped'), findsOneWidget);
      expect(find.text('Received ZEC'), findsOneWidget);
      expect(find.text('+12.13 ZEC'), findsOneWidget);
      expect(find.text('+4.12 ZEC'), findsNothing);
      // The standalone on-chain 'Received' row is suppressed (absorbed). The
      // only inbound surface is the swap group's child.
      expect(find.text('Received'), findsNothing);

      // The absorbed child is tappable: the screen wired onReceivedLegTap to
      // the matched payout, so the child row opts into the click cursor (the
      // standalone-row deduper fed it the real tx).
      expect(
        find.ancestor(
          of: find.text('Received ZEC'),
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is MouseRegion &&
                widget.cursor == SystemMouseCursors.click,
          ),
        ),
        findsWidgets,
      );

      // Tapping the absorbed child opens the underlying tx-status route. The
      // push awaits a real wallet-DB-path resolution (path_provider + secure
      // storage) plus an FFI detail lookup that fails fast (no Rust under
      // test); run those real async hops inside runAsync, then pump frames.
      await tester.tap(find.text('Received ZEC'));
      await tester.runAsync(() async {
        for (var i = 0; i < 40; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          if (find
              .byType(ActivityTransactionStatusScreen)
              .evaluate()
              .isNotEmpty) {
            break;
          }
        }
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byType(ActivityTransactionStatusScreen), findsOneWidget);
      final context = tester.element(
        find.byType(ActivityTransactionStatusScreen).first,
      );
      expect(
        GoRouterState.of(context).uri.path,
        '/activity/tx/$receiveWalletOrder',
      );
      // The detail screen's button row can overflow this fixed test pane by a
      // few px; that layout artifact is orthogonal to the navigation contract
      // under test, so drain overflow FlutterErrors instead of failing the
      // absorption assertion. Re-throw anything that is not an overflow.
      Object? pending;
      while ((pending = tester.takeException()) != null) {
        final isOverflow =
            pending is FlutterError && pending.message.contains('overflowed');
        if (!isOverflow) throw pending!;
      }
    },
  );

  testWidgets('activity tab folds a swap\'s returned ZEC into its row', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/activity',
          routes: [
            _swapRoute(),
            _swapActivityRoute(),
            _activityTransactionRoute(),
          ],
        ),
        seedSwapActivityFixtures: false,
        sessionStore: _FakeSwapPersistenceStore(
          initialIntents: [_completedSwapWithUnusedZec()],
        ),
        recentTransactions: _unusedZecWalletTransactions(),
      ),
    );
    await _pumpUntilPresent(
      tester,
      find.byKey(const ValueKey('activity_screen_title_row')),
    );
    await tester.pump(const Duration(milliseconds: 250));

    // The returned ZEC has no row of its own; the record shows it.
    expect(find.text('Swapped'), findsOneWidget);
    expect(find.text('-1.00 ZEC'), findsOneWidget);
    expect(find.text('Unused ZEC'), findsNothing);
    expect(find.text('Received'), findsNothing);
    expect(find.text('Sent'), findsNothing);
  });

  testWidgets('a completed swap record opens its unused ZEC receipt', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final refundWalletOrder = swapChainTxidToWalletTxidHex(
      _unusedZecRefundDisplayOrder,
    )!;
    final previousPathProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _FakePathProviderPlatform();
    addTearDown(() {
      PathProviderPlatform.instance = previousPathProvider;
    });
    final previousSecureStorage = FlutterSecureStoragePlatform.instance;
    FlutterSecureStoragePlatform.instance = _FakeSecureStoragePlatform(const {
      'zcash_wallet_db_name': 'zcash_wallet_test.db',
    });
    addTearDown(() {
      FlutterSecureStoragePlatform.instance = previousSecureStorage;
    });

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/activity/swap/swap-unused-zec?from=activity',
          routes: [
            _swapRoute(),
            _swapActivityRoute(),
            _activityTransactionRoute(),
          ],
        ),
        seedSwapActivityFixtures: false,
        sessionStore: _FakeSwapPersistenceStore(
          initialIntents: [_completedSwapWithUnusedZec()],
        ),
        recentTransactions: _unusedZecWalletTransactions(),
      ),
    );
    await _pumpUntilPresent(
      tester,
      find.byKey(const ValueKey('swap_unused_zec_card')),
    );

    // The unused ZEC sits under the details, not among them.
    final card = find.byKey(const ValueKey('swap_unused_zec_card'));
    expect(
      find.descendant(of: card, matching: find.text('0.0199 ZEC')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('swap_final_details')),
        matching: find.text('Unused ZEC'),
      ),
      findsNothing,
    );

    await tester.tap(card);
    await tester.runAsync(() async {
      for (var i = 0; i < 40; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        if (find
            .byType(ActivityTransactionStatusScreen)
            .evaluate()
            .isNotEmpty) {
          break;
        }
      }
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    final context = tester.element(
      find.byType(ActivityTransactionStatusScreen).first,
    );
    expect(
      GoRouterState.of(context).uri.path,
      '/activity/tx/$refundWalletOrder',
    );
    Object? pending;
    while ((pending = tester.takeException()) != null) {
      final isOverflow =
          pending is FlutterError && pending.message.contains('overflowed');
      if (!isOverflow) throw pending!;
    }
  });

  testWidgets('opening a completed swap asks once for its unused ZEC', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    Future<_FakeSwapProvider> open(SwapIntent saved) async {
      final provider = _FakeSwapProvider()
        ..statusSnapshots['t1unused-zec'] = _unusedZecRefundSnapshot();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
        _routerHarness(
          GoRouter(
            initialLocation: '/activity/swap/swap-unused-zec?from=activity',
            routes: [_swapRoute(), _swapActivityRoute()],
          ),
          seedSwapActivityFixtures: false,
          swapProvider: provider,
          sessionStore: _FakeSwapPersistenceStore(initialIntents: [saved]),
          recentTransactions: _unusedZecWalletTransactions(),
        ),
      );
      await _pumpUntilPresent(
        tester,
        find.byKey(const ValueKey('swap_final_details')),
      );
      await tester.pumpAndSettle();
      return provider;
    }

    Iterable<String> asked(_FakeSwapProvider provider) =>
        provider.statusRequests.map((r) => r.depositAddress);
    final card = find.byKey(const ValueKey('swap_unused_zec_card'));

    // Long past the follow-up window, with the refund not reported yet.
    var provider = await open(
      _completedSwapWithUnusedZec(refundReported: false),
    );
    expect(asked(provider), ['t1unused-zec']);
    expect(
      find.descendant(of: card, matching: find.text('0.0199 ZEC')),
      findsOneWidget,
    );

    // Asked a minute ago.
    provider = await open(
      _completedSwapWithUnusedZec(
        refundReported: false,
        lastStatusCheckedAt: DateTime.now().toUtc().subtract(
          const Duration(minutes: 1),
        ),
      ),
    );
    expect(asked(provider), isEmpty);
    expect(card, findsNothing);

    // The wallet already holds the refund.
    provider = await open(_completedSwapWithUnusedZec());
    expect(asked(provider), isEmpty);
    expect(card, findsOneWidget);
  });

  testWidgets('refunded swap keeps the standalone Sent deposit row visible', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    const depositDisplayOrder =
        'ccdd00112233445566778899aabbccddeeff00112233445566778899aabbeeff';
    final depositWalletOrder = swapChainTxidToWalletTxidHex(
      depositDisplayOrder,
    )!;

    final sessionStore = _FakeSwapPersistenceStore(
      initialIntents: [
        _persistedIntent(
          id: 'swap-refunded-deposit',
          txHash: depositDisplayOrder,
          status: SwapIntentStatus.refunded,
        ),
      ],
    );
    final sentTx = _sentZecTx(
      txidHex: depositWalletOrder,
      zatoshi: BigInt.from(150000000),
    );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/activity',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        seedSwapActivityFixtures: false,
        sessionStore: sessionStore,
        recentTransactions: [sentTx],
      ),
    );
    await _pumpUntilPresent(
      tester,
      find.byKey(const ValueKey('activity_screen_title_row')),
    );
    await tester.pump(const Duration(milliseconds: 250));

    // The refunded swap row renders its amount unsigned (no outgoing
    // sign), so the real ZEC deposit keeps its standalone Sent row —
    // otherwise the feed would show the refund credit with no debit.
    expect(find.text('Swap refunded'), findsOneWidget);
    expect(find.text('Sent'), findsOneWidget);
  });

  testWidgets('in-flight swap suppresses the duplicate Sent deposit row', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    const depositDisplayOrder =
        'ccdd00112233445566778899aabbccddeeff00112233445566778899aabbeeff';
    final depositWalletOrder = swapChainTxidToWalletTxidHex(
      depositDisplayOrder,
    )!;

    final sessionStore = _FakeSwapPersistenceStore(
      initialIntents: [
        _persistedIntent(
          id: 'swap-processing-deposit',
          txHash: depositDisplayOrder,
          status: SwapIntentStatus.processing,
        ),
      ],
    );
    final sentTx = _sentZecTx(
      txidHex: depositWalletOrder,
      zatoshi: BigInt.from(150000000),
    );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/activity',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        seedSwapActivityFixtures: false,
        sessionStore: sessionStore,
        recentTransactions: [sentTx],
      ),
    );
    await _pumpUntilPresent(
      tester,
      find.byKey(const ValueKey('activity_screen_title_row')),
    );
    await tester.pump(const Duration(milliseconds: 250));

    // The in-flight swap row carries the signed outgoing amount, so the
    // standalone Sent broadcast row is absorbed as a duplicate.
    expect(find.text('Swapping...'), findsOneWidget);
    expect(find.text('Sent'), findsNothing);
  });

  testWidgets(
    'activity detail uses status page without manual refresh control',
    (tester) async {
      await _setDesktopViewport(tester);
      final swapProvider = _FakeSwapProvider();

      await tester.pumpWidget(
        _routerHarness(
          GoRouter(
            initialLocation: '/swap',
            routes: [_swapRoute(), _swapActivityRoute()],
          ),
          swapProvider: swapProvider,
        ),
      );
      await tester.pumpAndSettle();

      await _openActivitySurface(tester);

      expect(find.byType(ActivityScreen), findsOneWidget);
      expect(find.text('Privacy check'), findsNothing);

      await _openActivityDetail(tester, 'swap-8f29');

      expect(swapProvider.statusRequests, isEmpty);
      expect(
        find.byKey(const ValueKey('swap_status_refresh_button')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('swap_activity_detail_page')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'activity detail moves broadcast ZEC deposits to confirmation step',
    (tester) async {
      await _setDesktopViewport(tester);
      final sessionStore = _FakeSwapPersistenceStore(
        initialIntents: [
          _persistedIntent(
            id: 'confirming-deposit',
            txHash: 'zec-auto-txid',
            status: SwapIntentStatus.awaitingDeposit,
            nextAction: 'Waiting for deposit confirmation',
          ),
        ],
      );
      final swapProvider = _FixedStatusSwapProvider(
        const SwapIntentSnapshot(
          id: 'confirming-deposit',
          providerLabel: 'NEAR Intents',
          pairText: 'ZEC -> USDC',
          sellAmountText: '1.5000 ZEC',
          receiveEstimateText: '105.25 USDC',
          status: SwapIntentStatus.awaitingDeposit,
          nextAction: 'Waiting for deposit confirmation',
          depositInstruction: SwapDepositInstruction(
            asset: SwapAsset.zec,
            address: 'confirming-deposit',
            expiresInLabel: '07:12',
            reuseWarning: 'Do not reuse this address',
            memo: 'memo-7',
          ),
        ),
      );

      await tester.pumpWidget(
        _routerHarness(
          GoRouter(
            initialLocation: '/swap',
            routes: [_swapRoute(), _swapActivityRoute()],
          ),
          seedSwapActivityFixtures: false,
          swapProvider: swapProvider,
          sessionStore: sessionStore,
        ),
      );
      await tester.pumpAndSettle();

      await _openActivitySurface(tester);
      expect(find.text('Swapping...'), findsOneWidget);
      expect(find.text('-1.5000 ZEC'), findsOneWidget);

      await _openActivityDetail(tester, 'confirming-deposit');

      expect(
        find.byKey(const ValueKey('swap_activity_route_step_0_complete')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('swap_activity_route_step_1_active')),
        findsOneWidget,
      );
      expect(find.text('Deposit confirmation...'), findsOneWidget);
      expect(find.text('Sending ZEC...'), findsNothing);
    },
  );

  testWidgets('activity route tracker stages skipped status transitions', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _DeferredStatusSwapProvider(
      const SwapIntentSnapshot(
        id: 'jump-deposit',
        providerLabel: 'NEAR Intents',
        pairText: 'ZEC -> USDC',
        sellAmountText: '1.0000 ZEC',
        receiveEstimateText: '70.170000 USDC',
        status: SwapIntentStatus.processing,
        nextAction: 'Swap is processing',
        depositInstruction: SwapDepositInstruction(
          asset: SwapAsset.zec,
          address: 'jump-deposit',
          expiresInLabel: '07:12',
          reuseWarning: 'Do not reuse this address',
          memo: 'memo-7',
        ),
      ),
    );
    final sessionStore = _FakeSwapPersistenceStore(
      initialIntents: [
        _persistedIntent(
          id: 'jump-deposit',
          txHash: '',
          status: SwapIntentStatus.awaitingDeposit,
          nextAction: 'Waiting for deposit',
        ),
      ],
    );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        seedSwapActivityFixtures: false,
        swapProvider: swapProvider,
        sessionStore: sessionStore,
      ),
    );
    await tester.pumpAndSettle();

    await _openActivitySurface(tester);
    await _openActivityDetail(tester, 'jump-deposit');

    expect(
      find.byKey(const ValueKey('swap_activity_route_step_0_active')),
      findsOneWidget,
    );

    expect(swapProvider.statusRequests, isEmpty);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(AppDesktopShell).first),
      listen: false,
    );
    unawaited(
      container.read(swapStateProvider.notifier).refreshSelectedIntentStatus(),
    );
    await tester.pump();
    expect(swapProvider.statusRequests, isNotEmpty);

    swapProvider.completeStatus();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));

    expect(
      find.byKey(const ValueKey('swap_activity_route_step_2_active')),
      findsOneWidget,
    );
  });

  testWidgets('activity detail does not expose manual removal controls', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final sessionStore = _FakeSwapPersistenceStore(
      initialIntents: [
        _persistedExternalToZecIntent(
          id: 'oversized-pending',
          stagingAddress: 't1oversized-staging',
        ),
        _persistedExternalToZecIntent(
          id: 'keep-pending',
          stagingAddress: 't1keep-staging',
        ),
      ],
    );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        seedSwapActivityFixtures: false,
        sessionStore: sessionStore,
      ),
    );
    await tester.pumpAndSettle();

    await _openActivitySurface(tester);

    expect(find.text('Swapping...'), findsNWidgets(2));

    await _openActivityDetail(tester, 'oversized-pending');

    expect(
      find.byKey(const ValueKey('swap_activity_remove_button')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('swap_remove_intent_modal')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('swap_activity_detail_page')),
      findsOneWidget,
    );
    expect(sessionStore.savedIntents.map((intent) => intent.id), [
      'oversized-pending',
      'keep-pending',
    ]);
  });

  testWidgets('activity detail hides support bundle and opens explorer link', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final clipboardWrites = <String>[];
    Future<Object?> handlePlatformCall(MethodCall call) async {
      if (call.method == 'Clipboard.setData') {
        final args = call.arguments as Map<Object?, Object?>;
        clipboardWrites.add(args['text']! as String);
      }
      return null;
    }

    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      handlePlatformCall,
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
    });

    // The redesigned terminal deposit-tx row opens the explorer through
    // url_launcher directly; capture the launched URL instead of a clipboard
    // write.
    final launchedUrls = <String>[];
    const urlLauncherChannel = MethodChannel('plugins.flutter.io/url_launcher');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      urlLauncherChannel,
      (call) async {
        if (call.method == 'launch') {
          final args = call.arguments as Map<Object?, Object?>;
          launchedUrls.add(args['url'] as String);
          return true;
        }
        if (call.method == 'canLaunch') return true;
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        urlLauncherChannel,
        null,
      );
    });

    final sessionStore = _FakeSwapPersistenceStore(
      initialIntents: [
        _persistedIntent(
          id: 'swap-explorer',
          txHash: '',
          status: SwapIntentStatus.complete,
          nextAction: 'Swap complete',
        ).copyWith(originChainTxHash: '0xdeadbeefdeadbeefdeadbeef'),
      ],
    );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        seedSwapActivityFixtures: false,
        sessionStore: sessionStore,
      ),
    );
    await tester.pumpAndSettle();

    await _openActivitySurface(tester);

    expect(
      find.byKey(const ValueKey('swap_receipt_scope_panel')),
      findsNothing,
    );

    await _openActivityDetail(tester, 'swap-explorer');

    // Support-bundle / receipt affordances are gone.
    expect(
      find.byKey(const ValueKey('swap_support_details_section')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('swap_support_details_toggle')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('swap_support_bundle_panel')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('swap_copy_support_details_button')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('swap_receipt_scope_panel')),
      findsNothing,
    );
    // The standalone explorer button has been removed.
    expect(
      find.byKey(
        const ValueKey('swap_activity_copy_near_intents_explorer_button'),
      ),
      findsNothing,
    );

    // Tapping the Tx ID row (which carries the explorer linkUri and the
    // external-link arrow) opens url_launcher, not the clipboard.
    final txIdRow = find.byWidgetPredicate(
      (widget) => widget is ReviewListRow && widget.label == 'Tx ID',
    );
    await tester.ensureVisible(txIdRow);
    await tester.pumpAndSettle();
    await tester.tap(txIdRow);
    await tester.pumpAndSettle();

    expect(launchedUrls, hasLength(1));
    expect(launchedUrls.single, contains('near-intents.org'));
    expect(clipboardWrites, isEmpty);
    expect(find.text('Explorer Link Copied'), findsNothing);
  });

  testWidgets('desktop shortcuts open swap activity and refresh status', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _FakeSwapProvider();

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
      ),
    );
    await tester.pumpAndSettle();

    await _sendShortcut(
      tester,
      LogicalKeyboardKey.metaLeft,
      LogicalKeyboardKey.keyR,
    );

    expect(swapProvider.statusRequests, hasLength(1));
    expect(find.byKey(const ValueKey('swap_queue_title')), findsNothing);

    await _sendShortcut(
      tester,
      LogicalKeyboardKey.metaLeft,
      LogicalKeyboardKey.digit2,
    );

    expect(find.byType(ActivityScreen), findsOneWidget);
    expect(find.text('Swapping...'), findsWidgets);
    expect(find.text('Privacy check'), findsNothing);

    await _openSwapSurface(tester);
    expect(find.text('You pay'), findsOneWidget);
  });

  testWidgets('activity queue groups swaps and selection updates detail', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
      ),
    );
    await tester.pumpAndSettle();

    await _openActivitySurface(tester);

    expect(find.text('Swapping...'), findsWidgets);
    expect(find.text('Swapped'), findsWidgets);
    expect(find.text('ZEC deposit'), findsNothing);

    await _openActivityDetail(tester, 'swap-2a11');

    expect(find.text('Status timeline'), findsNothing);
    expect(
      find.byKey(const ValueKey('swap_activity_details_toggle')),
      findsNothing,
    );
    expect(find.text('Technical details'), findsNothing);
    expect(find.text('Swap completed'), findsOneWidget);
    expect(find.text('Complete'), findsWidgets);
    expect(find.byKey(const ValueKey('swap_final_details')), findsOneWidget);
    // The standalone explorer button is gone; this completed swap has no
    // deposit-tx row, so no explorer affordance is rendered at all.
    expect(
      find.byKey(
        const ValueKey('swap_activity_copy_near_intents_explorer_button'),
      ),
      findsNothing,
    );
    _expectReviewInfoAmountFits(
      tester,
      sideKey: const ValueKey('swap_review_info_pay'),
      amountText: '0.7500 ZEC',
    );
    _expectReviewInfoAmountFits(
      tester,
      sideKey: const ValueKey('swap_review_info_receive'),
      amountText: '37.8 NEAR',
    );
    expect(
      find.byKey(const ValueKey('swap_support_details_section')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('swap_copy_support_details_button')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('swap_copy_near_intents_explorer_button')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('swap_deposit_tx_hash_field')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('swap_deposit_submit_button')),
      findsNothing,
    );
  });

  testWidgets('activity page scrolls when swap rows exceed the viewport', (
    tester,
  ) async {
    await _setViewport(tester, const Size(940, 560));
    final baseIntent = swapActivityFixtureIntents.firstWhere(
      (intent) => intent.id == 'swap-2a11',
    );
    final now = DateTime.utc(2026, 5, 27, 12);
    final overflowIntents = [
      for (var i = 0; i < 12; i++)
        baseIntent.copyWith(
          id: 'swap-scroll-$i',
          accountUuid: 'account-1',
          updatedAt: now.subtract(Duration(minutes: i)),
        ),
    ];

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/activity',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        seedSwapActivityFixtures: false,
        sessionStore: _FakeSwapPersistenceStore(
          initialIntents: overflowIntents,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    final scrollView = tester.widget<CustomScrollView>(
      find.byKey(AppPaneScrollScaffold.scrollViewKey),
    );
    final controller = scrollView.controller!;
    expect(controller.position.maxScrollExtent, greaterThan(0));
    final pane = tester.widget<AppDesktopPane>(find.byType(AppDesktopPane));
    expect(pane.backgroundColor, isNull);

    // The overlay scrollbar spans the FULL pane height (toolbar band
    // included), pinned at the right pane edge.
    final scrollbarFinder = find.byKey(AppPaneScrollScaffold.scrollbarKey);
    final scrollbarRect = tester.getRect(scrollbarFinder);
    final paneRect = tester.getRect(find.byType(AppDesktopPane));
    expect((scrollbarRect.right - paneRect.right).abs(), lessThan(1));
    expect((scrollbarRect.top - paneRect.top).abs(), lessThan(1));
    expect((scrollbarRect.bottom - paneRect.bottom).abs(), lessThan(1));

    // Figma Scrollbar spec: 6px capsule thumb centered in the 18px
    // transparent track (6px insets), 12px end margins, solid theme thumb.
    final scrollbar = tester.widget<RawScrollbar>(scrollbarFinder);
    expect(scrollbar.thickness, 6);
    expect(scrollbar.crossAxisMargin, 6);
    expect(scrollbar.mainAxisMargin, 12);
    expect(scrollbar.radius, const Radius.circular(AppRadii.full));
    expect(
      scrollbar.thumbColor,
      AppThemeData.light.colors.surface.scrollbarThumb,
    );
    expect(scrollbar.thumbVisibility, isFalse);

    // Hovering the pane reveals the thumb while the content overflows.
    final hover = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await hover.addPointer(location: Offset.zero);
    addTearDown(hover.removePointer);
    await hover.moveTo(paneRect.center);
    await tester.pumpAndSettle();
    expect(
      tester.widget<RawScrollbar>(scrollbarFinder).thumbVisibility,
      isTrue,
    );

    final backLinkTopBeforeScroll = tester
        .getTopLeft(find.byType(AppRouteBackLink))
        .dy;
    await tester.drag(
      find.byKey(AppPaneScrollScaffold.scrollViewKey),
      const Offset(0, -180),
    );
    await tester.pumpAndSettle();

    expect(controller.offset, greaterThan(0));
    // The toolbar band stays pinned while the feed scrolls underneath it.
    expect(
      tester.getTopLeft(find.byType(AppRouteBackLink)).dy,
      backLinkTopBeforeScroll,
    );
  });

  testWidgets('activity page renders all rows in the scroll feed', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final baseIntent = swapActivityFixtureIntents.firstWhere(
      (intent) => intent.id == 'swap-2a11',
    );
    final now = DateTime.utc(2026, 5, 27, 12);
    final intents = [
      for (var i = 0; i < 7; i++)
        baseIntent.copyWith(
          id: 'swap-page-$i',
          accountUuid: 'account-1',
          updatedAt: now.subtract(Duration(minutes: i)),
        ),
    ];

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/activity',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        seedSwapActivityFixtures: false,
        sessionStore: _FakeSwapPersistenceStore(initialIntents: intents),
      ),
    );
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('swap:swap-page-6')),
      160,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('swap:swap-page-5')), findsOneWidget);
    expect(find.byKey(const ValueKey('swap:swap-page-6')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('activity_screen_filter_button')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('activity_screen_filter_label')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('activity_screen_filter_icon')),
      findsNothing,
    );
  });

  testWidgets('activity progress detail fits without scrollbar chrome', (
    tester,
  ) async {
    await _setViewport(tester, const Size(1080, 720));
    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/activity/swap/swap-8f29',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
      ),
    );
    await _pumpUntilPresent(
      tester,
      find.byKey(const ValueKey('swap_activity_detail_page')),
    );
    await tester.pumpAndSettle();

    expect(find.text('Swap in progress...'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('swap_status_page_content')),
      findsOneWidget,
    );
    // The redesigned detail pages drop the NEAR Intents attribution and
    // scroll through the shared pane scaffold.
    expect(
      find.byKey(const ValueKey('swap_near_intents_attribution')),
      findsNothing,
    );
    expect(find.byKey(AppPaneScrollScaffold.scrollbarKey), findsOneWidget);

    final statusRect = tester.getRect(
      find.byKey(const ValueKey('swap_status_page_content')),
    );
    final titleRect = tester.getRect(
      find.byKey(const ValueKey('swap_status_title')),
    );
    final paneRect = tester.getRect(find.byType(AppDesktopPane));
    // Content starts below the pinned 48px toolbar band plus the 16px
    // scroll-content inset.
    expect(
      statusRect.top - paneRect.top,
      closeTo(AppPaneScrollScaffold.toolbarHeight + AppSpacing.sm, 1),
    );
    // The title is the first child of the status content column.
    expect(titleRect.top - statusRect.top, closeTo(0, 1));

    // The content fits, so the overlay scrollbar stays hidden — and the page
    // genuinely must not scroll at the 1080x720 reference window: the design
    // hides the Scrollbar instance on every status frame.
    final scrollbar = tester.widget<RawScrollbar>(
      find.byKey(AppPaneScrollScaffold.scrollbarKey),
    );
    expect(scrollbar.thumbVisibility, isFalse);
    final scrollView = tester.widget<SingleChildScrollView>(
      find.byKey(AppPaneScrollScaffold.scrollViewKey),
    );
    expect(scrollView.controller!.position.maxScrollExtent, 0);

    // The redesigned details tab renders all rows directly (no More details
    // expansion, no Account row).
    await tester.tap(find.text('Transaction details'));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('swap_status_detail_rows')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('swap_status_page_content')),
        matching: find.text('Account'),
      ),
      findsNothing,
    );
    expect(find.text('More details'), findsNothing);
    expect(find.text('Less details'), findsNothing);
    expect(find.text('Swap fee'), findsOneWidget);
  });

  testWidgets('activity exposes incomplete, refunded, and failed scenarios', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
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

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
      ),
    );
    await tester.pumpAndSettle();

    await _openActivitySurface(tester);

    expect(find.text('Action needed'), findsNothing);
    expect(find.text('Incomplete deposit'), findsWidgets);
    expect(find.text('Refunded'), findsWidgets);
    expect(find.text('Failed'), findsWidgets);

    await _openActivityDetail(tester, 'swap-underpaid');

    expect(
      find.byKey(const ValueKey('swap_status_page_content')),
      findsOneWidget,
    );
    expect(find.text('Incomplete deposit'), findsWidgets);
    // An incomplete deposit is non-terminal, so it keeps the Swap progress /
    // Transaction details tabs rather than a terminal status badge.
    expect(find.byKey(const ValueKey('swap_status_tabs')), findsOneWidget);

    await _openSwapStatusDetails(tester, expand: true);

    expect(find.text('Incomplete deposit'), findsWidgets);
    expect(find.text('Required deposit'), findsOneWidget);
    expect(find.text('Detected deposit'), findsOneWidget);
    expect(find.text('Missing deposit'), findsOneWidget);
    expect(find.text('Deposit USDC to'), findsOneWidget);
    expect(find.text('Memo'), findsOneWidget);
    expect(find.text('memo-underpaid'), findsOneWidget);
    expect(find.text('Refund fee'), findsOneWidget);
    expect(find.text('Guaranteed minimum'), findsNothing);
    expect(find.text('Resolve incomplete deposit'), findsNothing);
    expect(find.text('Copy top-up details'), findsNothing);
    expect(
      find.byKey(const ValueKey('swap_resolution_copy_deposit_button')),
      findsNothing,
    );

    await _openActivityDetail(tester, 'swap-refund');

    expect(find.byKey(const ValueKey('swap_final_details')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('swap_status_page_content')),
        matching: find.text('Swap refunded'),
      ),
      findsOneWidget,
    );
    expect(find.text('Funds refunded'), findsNothing);
    expect(find.text('Refund complete'), findsNothing);
    expect(
      find.byKey(const ValueKey('swap_resolution_review_again_button')),
      findsNothing,
    );
    // swap-refund carries no deposit tx, so there is no explorer affordance at
    // all (the old standalone explorer button is gone in the redesign).
    expect(
      find.byKey(
        const ValueKey('swap_activity_copy_near_intents_explorer_button'),
      ),
      findsNothing,
    );
    expect(clipboardWrites, isEmpty);
    expect(find.text('Explorer Link Copied'), findsNothing);
    expect(
      find.byKey(const ValueKey('swap_support_bundle_panel')),
      findsNothing,
    );

    await _openActivityDetail(tester, 'swap-failed');

    expect(find.byKey(const ValueKey('swap_final_details')), findsOneWidget);
    expect(find.text('Swap failed'), findsWidgets);
    expect(find.text('Start a fresh quote when ready.'), findsNothing);
    expect(find.text('Route failed'), findsNothing);
    expect(
      find.byKey(const ValueKey('swap_resolution_review_again_button')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('swap_support_bundle_panel')),
      findsNothing,
    );
  });

  testWidgets('activity restores persisted swap sessions', (tester) async {
    await _setDesktopViewport(tester);
    final swapProvider = _FakeSwapProvider();
    final sessionStore = _FakeSwapPersistenceStore(
      initialIntents: [
        _persistedIntent(
          id: 'persisted-deposit',
          txHash: 'persisted-txid',
          status: SwapIntentStatus.awaitingDeposit,
          nextAction: 'Waiting for a stored deposit',
        ),
      ],
    );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
        sessionStore: sessionStore,
      ),
    );
    await tester.pumpAndSettle();

    await _openActivitySurface(tester);

    expect(sessionStore.loadCount, greaterThanOrEqualTo(3));
    expect(swapProvider.statusRequests, hasLength(1));
    expect(
      swapProvider.statusRequests.single.depositAddress,
      'persisted-deposit',
    );
    expect(swapProvider.statusRequests.single.depositMemo, 'memo-7');
    expect(
      sessionStore.savedIntents.single.status,
      SwapIntentStatus.processing,
    );

    await _openActivityDetail(tester, 'persisted-deposit');

    await _openSwapStatusDetails(tester, expand: true);
    expect(find.text('persisted-deposit'), findsWidgets);
    expect(find.text('persisted-txid'), findsWidgets);
    expect(
      find.byKey(const ValueKey('swap_status_page_content')),
      findsOneWidget,
    );
  });

  testWidgets(
    'restored external-to-ZEC swap keeps wallet UA after status refresh',
    (tester) async {
      await _setDesktopViewport(tester);
      final swapProvider = _LongExternalStatusSwapProvider();
      final sessionStore = _FakeSwapPersistenceStore(
        initialIntents: [
          _persistedExternalToZecIntent(
            id: '0xpersisted-usdc-deposit',
            stagingAddress: 'u1persistedrecipient',
          ),
        ],
      );

      await tester.pumpWidget(
        _routerHarness(
          GoRouter(
            initialLocation: '/swap',
            routes: [_swapRoute(), _swapActivityRoute()],
          ),
          swapProvider: swapProvider,
          sessionStore: sessionStore,
        ),
      );
      await tester.pumpAndSettle();

      await _openActivitySurface(tester);

      expect(sessionStore.loadCount, greaterThanOrEqualTo(3));
      expect(swapProvider.statusRequests, hasLength(1));
      expect(
        swapProvider.statusRequests.single.depositAddress,
        '0xpersisted-usdc-deposit',
      );
      expect(
        sessionStore.savedIntents.single.oneClickRecipient,
        'u1persistedrecipient',
      );
      expect(
        sessionStore.savedIntents.single.oneClickRefundTo,
        '0xpersisted-refund',
      );

      await _openActivityDetail(tester, '0xpersisted-usdc-deposit');

      expect(find.text('u1persistedrecipient'), findsNothing);
      expect(
        find.byKey(const ValueKey('swap_deposit_tokens_panel')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('swap_activity_deposit_qr_panel')),
        findsOneWidget,
      );
      final detailRect = tester.getRect(
        find.byKey(const ValueKey('swap_activity_detail_page')),
      );
      final depositRect = tester.getRect(
        find.byKey(const ValueKey('swap_deposit_tokens_panel')),
      );
      expect(depositRect.center.dy, closeTo(detailRect.center.dy, 1));
    },
  );

  testWidgets(
    'external-to-ZEC provider success completes without wallet shielding',
    (tester) async {
      await _setDesktopViewport(tester);
      final swapProvider = _CompletingExternalStatusSwapProvider();
      final sessionStore = _FakeSwapPersistenceStore(
        initialIntents: [
          _persistedExternalToZecIntent(
            id: '0xcomplete',
            stagingAddress: 'u1shieldeddirectrecipient',
          ),
        ],
      );

      await tester.pumpWidget(
        _routerHarness(
          GoRouter(
            initialLocation: '/swap',
            routes: [_swapRoute(), _swapActivityRoute()],
          ),
          swapProvider: swapProvider,
          sessionStore: sessionStore,
        ),
      );
      await tester.pumpAndSettle();

      await _openActivitySurface(tester);

      expect(swapProvider.statusRequests, hasLength(1));
      expect(
        sessionStore.savedIntents.single.status,
        SwapIntentStatus.complete,
      );
      expect(
        sessionStore.savedIntents.single.nextAction,
        'Provider reports destination settlement complete',
      );
      expect(find.text('Swapped'), findsOneWidget);
      await _openActivityDetail(tester, '0xcomplete');

      expect(find.text('Swap completed'), findsOneWidget);
      expect(find.byKey(const ValueKey('swap_final_details')), findsOneWidget);
      expect(find.text('Make spendable'), findsNothing);
      expect(find.text('Technical details'), findsNothing);
    },
  );

  testWidgets('completed swap detail keeps final status details compact', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final sessionStore = _FakeSwapPersistenceStore(
      initialIntents: [
        _persistedIntent(
          id: 'completed-deposit',
          txHash: 'completed-deposit-txid',
          status: SwapIntentStatus.complete,
          nextAction: 'Complete',
        ).copyWith(
          depositAddress: 't1completed-deposit',
          destinationChainTxHash: 'usdc-delivery-txid',
          swapFeeText: '~0.25 USDC',
          totalFeesText: '0.0000134 ZEC',
          realisedSlippageText: '0.000758 USDC (0.07%)',
          completedAt: DateTime.utc(2026, 5, 20, 13, 20),
        ),
      ],
    );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        sessionStore: sessionStore,
      ),
    );
    await tester.pumpAndSettle();

    await _openActivityDetail(tester, 'completed-deposit');

    expect(find.text('Swap completed'), findsOneWidget);
    final finalDetails = find.byKey(const ValueKey('swap_final_details'));
    expect(finalDetails, findsOneWidget);

    // The recipient identity now lives in the summary's To: line, not the
    // terminal detail card.
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('swap_review_info_receive')),
        matching: findAddressLineContaining('To: '),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: finalDetails, matching: find.text('USDC recipient')),
      findsNothing,
    );
    expect(
      find.descendant(of: finalDetails, matching: find.text('ZEC deposit to')),
      findsNothing,
    );
    expect(
      find.descendant(of: finalDetails, matching: find.text('Account')),
      findsNothing,
    );

    // Terminal detail rows: Realized slippage, Timestamp, deposit tx (linkable),
    // then Total fees last.
    expect(find.text('Realized slippage'), findsOneWidget);
    expect(find.text('0.000758 USDC (0.07%)'), findsOneWidget);
    expect(find.text('Timestamp'), findsOneWidget);
    expect(find.text('ZEC deposit tx'), findsOneWidget);
    expect(find.text('Total fees'), findsOneWidget);
    expect(find.text('0.0000134 ZEC'), findsOneWidget);

    // Non-terminal-only rows are excluded.
    expect(find.text('USDC delivery tx'), findsNothing);
    expect(find.text('usdc-delivery-txid'), findsNothing);
    expect(find.text('Slippage tolerance'), findsNothing);
    expect(find.text('Guaranteed minimum'), findsNothing);

    // Total fees is the last detail row.
    final fees = tester.getRect(find.text('Total fees'));
    final txRow = tester.getRect(find.text('ZEC deposit tx'));
    expect(fees.top, greaterThan(txRow.top));
  });

  testWidgets('failed swap detail keeps final status details compact', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final sessionStore = _FakeSwapPersistenceStore(
      initialIntents: [
        _persistedExternalToZecIntent(
          id: 'failed-usdc-deposit',
          stagingAddress: 'u1failed-recipient',
        ).copyWith(
          status: SwapIntentStatus.failed,
          nextAction: 'Failed',
          oneClickRefundTo: '0xusdc-refund-address',
          depositTxHash: 'failed-deposit-txid',
          destinationChainTxHash: 'failed-delivery-txid',
          swapFeeText: '~0.25 USDC',
          totalFeesText: '0.19 USDC',
          completedAt: DateTime.utc(2026, 5, 20, 13, 20),
        ),
      ],
    );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        sessionStore: sessionStore,
      ),
    );
    await tester.pumpAndSettle();

    await _openActivityDetail(tester, 'failed-usdc-deposit');

    expect(find.text('Swap failed'), findsWidgets);
    final finalDetails = find.byKey(const ValueKey('swap_final_details'));
    expect(finalDetails, findsOneWidget);

    // Failed terminal rows omit quote fees, which are not a charged amount.
    expect(find.text('Timestamp'), findsOneWidget);
    expect(find.text('USDC deposit tx'), findsOneWidget);
    expect(find.text('Refund to'), findsOneWidget);
    expect(find.text('Total fees'), findsNothing);
    expect(find.text('0.19 USDC'), findsNothing);
    expect(find.byKey(const ValueKey('swap_support_prompt')), findsOneWidget);
    expect(find.text('Copy deposit details'), findsNothing);
    expect(find.text('No refund yet?'), findsOneWidget);
    final refundAddressRow = tester.widget<ReviewListRow>(
      find.byWidgetPredicate(
        (widget) => widget is ReviewListRow && widget.label == 'Refund to',
      ),
    );
    expect(refundAddressRow.copyText, '0xusdc-refund-address');

    // The deposit-instruction address and delivery tx are not in terminal
    // details, and slippage rows are excluded on failure.
    expect(find.text('USDC deposit to'), findsNothing);
    expect(find.text('ZEC delivery tx'), findsNothing);
    expect(find.text('failed-delivery-txid'), findsNothing);
    expect(find.text('Realized slippage'), findsNothing);
    expect(find.text('Slippage tolerance'), findsNothing);
    expect(find.text('Guaranteed minimum'), findsNothing);
  });

  testWidgets('failed provider status with a refund displays as refunded', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final sessionStore = _FakeSwapPersistenceStore(
      initialIntents: [
        _persistedExternalToZecIntent(
          id: 'failed-refunded-deposit',
          stagingAddress: 'u1failed-recipient',
        ).copyWith(
          status: SwapIntentStatus.failed,
          providerStatusRaw: 'FAILED',
          oneClickRefundTo: '0xusdc-refund-address',
          totalFeesText: '0.01794 USDC',
          providerRefundInfo: const SwapProviderRefundInfo(
            depositedAmountText: '2.3 USDC',
            refundedAmountText: '2.2976 USDC',
            refundFeeText: '0.0024 USDC',
            recordedRefundFeeText: '0.0024 USDC',
          ),
        ),
      ],
    );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        sessionStore: sessionStore,
      ),
    );
    await tester.pumpAndSettle();
    await _openActivityDetail(tester, 'failed-refunded-deposit');

    expect(find.text('Swap refunded'), findsOneWidget);
    expect(find.text('Refunded'), findsOneWidget);
    expect(find.text('Failed'), findsNothing);
    expect(find.text('Deposit amount'), findsOneWidget);
    expect(find.text('Expected to receive'), findsOneWidget);
    expect(findAddressLineContaining('Refund to:'), findsOneWidget);
    expect(find.text('Refund to'), findsNothing);
    expect(find.text('Refunded amount'), findsOneWidget);
    expect(find.text('2.2976 USDC'), findsOneWidget);
    expect(find.text('Refund fee'), findsOneWidget);
    expect(find.text('0.0024 USDC'), findsOneWidget);
    expect(find.text('Total fees'), findsNothing);
    expect(find.text('No refund yet?'), findsNothing);
  });

  testWidgets('open swap sessions poll status after the configured interval', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _FakeSwapProvider();
    final sessionStore = _FakeSwapPersistenceStore(
      initialIntents: [
        _persistedIntent(
          id: 'polling-deposit',
          txHash: 'polling-txid',
          status: SwapIntentStatus.awaitingDeposit,
          nextAction: 'Waiting for a stored deposit',
        ),
      ],
    );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
        sessionStore: sessionStore,
        statusPollInterval: const Duration(milliseconds: 20),
      ),
    );
    await tester.pump();
    await tester.pump();

    final requestCountAfterRestore = swapProvider.statusRequests.length;
    expect(requestCountAfterRestore, greaterThanOrEqualTo(1));

    await tester.pump(const Duration(milliseconds: 25));
    await tester.pump();

    expect(
      swapProvider.statusRequests.length,
      greaterThan(requestCountAfterRestore),
    );
    expect(swapProvider.statusRequests.last.depositAddress, 'polling-deposit');
    expect(swapProvider.statusRequests.last.depositMemo, 'memo-7');
  });

  testWidgets('deposit page detects an external deposit without a button tap', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _PendingExternalDepositSwapProvider();
    final sessionStore = _FakeSwapPersistenceStore();
    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
        sessionStore: sessionStore,
        statusPollInterval: const Duration(seconds: 20),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('swap_direction_externalToZec')),
    );
    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '140.35',
    );
    await _enterDestinationText(
      tester,
      '0x8617e340b3d01fa5f11f306f4090fd50e238070d',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('swap_start_button')));
    await tester.tap(find.byKey(const ValueKey('swap_start_button')));
    await tester.pumpAndSettle();

    expect(find.text('Deposit tokens'), findsOneWidget);
    expect(sessionStore.savedIntents.single.depositClaimedAt, isNull);
    final initialRequestCount = swapProvider.statusRequests.length;
    await tester.pump(const Duration(seconds: 21));
    await tester.pumpAndSettle();
    expect(
      swapProvider.statusRequests.length,
      greaterThan(initialRequestCount),
    );
    expect(
      find.byKey(const ValueKey('swap_deposit_confirm_button')),
      findsOneWidget,
    );

    swapProvider.nextStatus = SwapIntentStatus.depositObserved;
    await tester.pump(const Duration(seconds: 21));
    await tester.pumpAndSettle();
    expect(
      sessionStore.savedIntents.single.status,
      SwapIntentStatus.depositObserved,
    );
    expect(sessionStore.savedIntents.single.depositClaimedAt, isNull);
    expect(
      find.byKey(const ValueKey('swap_deposit_confirm_button')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('swap_status_page_content')),
      findsOneWidget,
    );
  });

  testWidgets('restored swap status uses the stored deposit address', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _FakeSwapProvider();
    final sessionStore = _FakeSwapPersistenceStore(
      initialIntents: [
        _persistedIntent(
          id: 'swap-session-1',
          txHash: 'restored-txid',
          depositAddress: 't1restored-deposit',
          status: SwapIntentStatus.awaitingDeposit,
          nextAction: 'Waiting for a stored deposit',
        ),
      ],
    );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
        sessionStore: sessionStore,
      ),
    );
    await tester.pumpAndSettle();

    expect(swapProvider.statusRequests, hasLength(1));
    expect(
      swapProvider.statusRequests.single.depositAddress,
      't1restored-deposit',
    );
    expect(sessionStore.savedIntents.single.id, 'swap-session-1');
    expect(
      sessionStore.savedIntents.single.depositAddress,
      't1restored-deposit',
    );
  });

  testWidgets('delayed status refresh does not resurrect removed intent', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _DeferredStatusSwapProvider(
      _statusSnapshot(id: 'hardware-cancelled-swap'),
    );
    final sessionStore = _FakeSwapPersistenceStore(
      initialIntents: [
        _persistedIntent(
          id: 'hardware-cancelled-swap',
          txHash: 'submitted-hardware-deposit',
          status: SwapIntentStatus.awaitingDeposit,
          nextAction: 'Waiting for hardware deposit',
        ),
      ],
    );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
        sessionStore: sessionStore,
        seedSwapActivityFixtures: false,
      ),
    );
    await tester.pump();
    await tester.pump();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(SwapScreen)),
      listen: false,
    );
    expect(
      container.read(swapStateProvider).intents.map((intent) => intent.id),
      ['hardware-cancelled-swap'],
    );
    expect(swapProvider.statusRequests, hasLength(1));

    await container
        .read(swapStateProvider.notifier)
        .removeIntent('hardware-cancelled-swap');
    await tester.pump();

    expect(container.read(swapStateProvider).intents, isEmpty);
    expect(sessionStore.savedIntents, isEmpty);

    swapProvider.completeStatus();
    await tester.pump();
    await tester.pump();

    expect(container.read(swapStateProvider).intents, isEmpty);
    expect(sessionStore.savedIntents, isEmpty);
  });

  testWidgets('deposit transaction submit uses the stored deposit address', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _FakeSwapProvider();
    final sessionStore = _FakeSwapPersistenceStore(
      initialIntents: [
        _persistedIntent(
          id: 'swap-session-2',
          txHash: '',
          depositAddress: '0xstored-deposit',
          status: SwapIntentStatus.processing,
          nextAction: 'Waiting for deposit confirmation',
        ),
      ],
    );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
        sessionStore: sessionStore,
      ),
    );
    await tester.pumpAndSettle();

    await _openActivitySurface(tester);
    await _openActivityDetail(tester, 'swap-session-2');

    expect(
      find.byKey(const ValueKey('swap_support_details_section')),
      findsNothing,
    );

    await _openSwapStatusDetails(tester);

    expect(swapProvider.submittedDeposits, isEmpty);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is ReviewListRow &&
            widget.label == 'Tx ID' &&
            widget.value == '0xstored-deposit',
      ),
      findsOneWidget,
    );
    expect(sessionStore.savedIntents.single.depositAddress, '0xstored-deposit');
  });

  testWidgets('swap screen does not overflow on compact desktop sizes', (
    tester,
  ) async {
    await _setViewport(tester, const Size(1180, 720));

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('swap_compact_ticket')), findsOneWidget);
    expect(find.text('Privacy check'), findsNothing);
    expect(
      tester
          .widget<SingleChildScrollView>(find.byType(SingleChildScrollView))
          .controller!
          .position
          .maxScrollExtent,
      0,
    );

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '1',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('swap_rate_line')), findsOneWidget);
    expect(
      tester
          .widget<SingleChildScrollView>(find.byType(SingleChildScrollView))
          .controller!
          .position
          .maxScrollExtent,
      0,
    );

    await _openActivitySurface(tester);

    expect(tester.takeException(), isNull);
    expect(find.text('Technical details'), findsNothing);
    expect(find.text('Status timeline'), findsNothing);
  });

  testWidgets('activity layout holds long provider fields on narrow desktop', (
    tester,
  ) async {
    await _setViewport(tester, const Size(940, 720));

    final longIntent =
        _persistedIntent(
          id: 'swap-long-provider-data',
          txHash:
              '0xdeposit-transaction-hash-with-a-very-long-source-chain-suffix-9876543210',
          depositAddress:
              '0xone-time-usdc-deposit-address-with-a-long-provider-suffix-abcdef1234567890',
          status: SwapIntentStatus.awaitingExternalDeposit,
          nextAction:
              'Send the external deposit, then submit the source-chain transaction hash after confirmation.',
        ).copyWith(
          pair: 'USDC -> ZEC',
          sellAmount: '12345.678901 USDC',
          receiveEstimate: '175.9421 ZEC',
          direction: SwapDirection.externalToZec,
          externalAsset: SwapAsset.usdc,
          depositMemo:
              'memo-with-a-long-routing-tag-and-provider-reference-9876543210',
          oneClickRefundTo: '0xfb6916095ca1df60bb79ce92ce3ea74c37c5d359',
        );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: _LongExternalStatusSwapProvider(),
        sessionStore: _FakeSwapPersistenceStore(initialIntents: [longIntent]),
      ),
    );
    await tester.pumpAndSettle();

    await _openActivitySurface(tester);
    await _openActivityDetail(tester, 'swap-long-provider-data');

    expect(tester.takeException(), isNull);
    expect(find.text('Deposit tokens'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('swap_activity_deposit_qr_panel')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('swap_deposit_tx_hash_disclosure')),
      findsNothing,
    );
  });

  testWidgets('review panel holds long quote values on narrow desktop', (
    tester,
  ) async {
    await _setViewport(tester, const Size(940, 720));

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: _LongQuoteSwapProvider(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('swap_direction_externalToZec')),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '12345.678901',
    );
    await _enterDestinationText(
      tester,
      '0xfb6916095ca1df60bb79ce92ce3ea74c37c5d359',
    );
    await tester.pumpAndSettle();

    await tester.ensureVisible(
      find.byKey(const ValueKey('swap_review_button')),
    );
    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('swap_review_panel')), findsOneWidget);
    expect(find.byKey(const ValueKey('swap_review_info')), findsOneWidget);
    expect(find.text('Slippage tolerance'), findsOneWidget);
  });

  testWidgets('review panel formats tiny slippage and omits price protection', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _FakeSwapProvider();

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_settings_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_slippage_50bps')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_slippage_update_button')));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '0.002',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('swap_review_panel')), findsOneWidget);
    expect(find.text('Slippage tolerance'), findsOneWidget);
    expect(find.text('0.00001 ZEC (0.5%)'), findsOneWidget);
    expect(find.text('Price protection'), findsNothing);
    expect(
      _tooltipWithMessage(
        "Covers our fee and the route providers' costs to process this swap. "
        'Already included in the rate above.',
      ),
      findsOneWidget,
    );
    expect(
      _tooltipWithMessage(
        "The lowest amount of USDC you'll get after slippage. "
        'You may get more, never less.',
      ),
      findsOneWidget,
    );
    expect(swapProvider.requests.single.slippageBps, 50);
  });

  testWidgets('swap composer estimates, reviews, and starts an intent', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();
    expect(find.text('Minimum receive'), findsNothing);

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '1.5',
    );
    await _enterDestinationText(
      tester,
      '0xde709f2102306220921060314715629080e2fb77',
    );
    await tester.pumpAndSettle();

    expect(_fieldText(tester, 'swap_receive_amount_field'), '105.26');
    expect(find.text('1 ZEC = 70.17 USDC'), findsOneWidget);
    expect(find.byKey(const ValueKey('swap_rate_line')), findsOneWidget);
    expect(find.byKey(const ValueKey('swap_address_summary')), findsOneWidget);
    expect(find.text('Ethereum recipient'), findsNothing);
    expect(
      find.text(truncatedAddress('0xde709f2102306220921060314715629080e2fb77')),
      findsWidgets,
    );
    expect(find.text('Settlement path'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('swap_review_panel')), findsOneWidget);
    expect(find.byKey(const ValueKey('swap_review_actions')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('swap_start_button')),
        matching: find.byWidgetPredicate(
          (widget) => widget is AppIcon && widget.name == AppIcons.swapArrows,
        ),
      ),
      findsOneWidget,
    );
    final reviewPanelRect = tester.getRect(
      find.byKey(const ValueKey('swap_review_panel')),
    );
    final reviewActionsRect = tester.getRect(
      find.byKey(const ValueKey('swap_review_actions')),
    );
    expect(
      reviewActionsRect.top - reviewPanelRect.bottom,
      closeTo(AppSpacing.base, 0.1),
    );
    // The review page scrolls through the shared pane scaffold: a 6px
    // overlay thumb spanning the full pane, with no reserved gutter.
    final reviewScrollbar = tester.widget<RawScrollbar>(
      find.byKey(AppPaneScrollScaffold.scrollbarKey),
    );
    expect(reviewScrollbar.thickness, 6);
    expect(reviewScrollbar.crossAxisMargin, 6);
    final scrollAreaSize = tester.getSize(
      find.byKey(AppPaneScrollScaffold.scrollbarKey),
    );
    final panelSize = tester.getSize(
      find.byKey(const ValueKey('swap_review_panel')),
    );
    expect(scrollAreaSize.width, greaterThan(panelSize.width));
    expect(scrollAreaSize.height, greaterThan(800));
    final reviewTitle = tester.widget<Text>(
      find.byKey(const ValueKey('swap_review_title')),
    );
    // The redesigned review title is 16 SemiBold.
    expect(reviewTitle.style!.fontSize, 16);
    expect(reviewTitle.style!.fontWeight, FontWeight.w600);
    expect(
      tester.getSize(find.byKey(const ValueKey('swap_start_button'))).height,
      greaterThanOrEqualTo(44),
    );
    expect(
      tester
          .getSize(find.byKey(const ValueKey('swap_review_cancel_button')))
          .height,
      greaterThanOrEqualTo(44),
    );
    final startButtonWidth = tester
        .getSize(find.byKey(const ValueKey('swap_start_button')))
        .width;
    final cancelButtonWidth = tester
        .getSize(find.byKey(const ValueKey('swap_review_cancel_button')))
        .width;
    expect(startButtonWidth, greaterThanOrEqualTo(148));
    expect(cancelButtonWidth, greaterThanOrEqualTo(148));
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('swap_compact_ticket')),
        matching: find.byKey(const ValueKey('swap_review_panel')),
      ),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('swap_review_deposit_qr_panel')),
      findsNothing,
    );
    expect(find.text('Review swap'), findsOneWidget);
    final reviewSummary = find.byKey(const ValueKey('swap_review_info'));
    expect(
      find.descendant(
        of: reviewSummary,
        matching: find.byKey(const ValueKey('swap_asset_chain_badge_zec')),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: reviewSummary,
        matching: find.byKey(const ValueKey('swap_asset_chain_badge_usdc')),
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('swap_review_consent_panel')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('swap_review_details_toggle')),
      findsNothing,
    );
    _expectReviewInfoAmountFits(
      tester,
      sideKey: const ValueKey('swap_review_info_pay'),
      amountText: '1.5000 ZEC',
    );
    expect(find.text('Slippage tolerance'), findsOneWidget);
    expect(find.text('Guaranteed minimum'), findsOneWidget);
    expect(find.text('Swap fee'), findsOneWidget);
    expect(find.text('Third-party data'), findsNothing);
    expect(find.text('Network disclosure'), findsNothing);
    expect(find.text('Confirm swap'), findsOneWidget);

    await tester.ensureVisible(find.byKey(const ValueKey('swap_start_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_start_button')));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('swap_activity_detail_page')),
      findsOneWidget,
    );
    expect(find.text('Technical details'), findsNothing);
    await _closeActivityDetail(tester);
    await _openSwapSurface(tester);
    expect(_fieldText(tester, 'swap_amount_field'), isEmpty);
    expect(_destinationSummaryText(tester), isEmpty);
  });

  testWidgets(
    'review quote uses live request semantics and renders provider deposit details',
    (tester) async {
      await _setDesktopViewport(tester);
      final swapProvider = _FakeSwapProvider();

      await tester.pumpWidget(
        _routerHarness(
          GoRouter(
            initialLocation: '/swap',
            routes: [_swapRoute(), _swapActivityRoute()],
          ),
          swapProvider: swapProvider,
          seedSwapActivityFixtures: false,
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('swap_amount_field')),
        '1.5',
      );
      await _enterDestinationText(
        tester,
        '0x52908400098527886e0f7030069857d2e4169ee7',
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('swap_review_button')));
      await tester.pumpAndSettle();

      expect(swapProvider.requests, hasLength(1));
      final request = swapProvider.requests.single;
      expect(request.dryRun, isFalse);
      expect(request.direction, SwapDirection.zecToExternal);
      expect(request.externalAsset, SwapAsset.usdc);
      expect(request.sellAmount, 1.5);
      expect(request.sellAmountText, '1.5');
      expect(request.destination, '0x52908400098527886e0f7030069857d2e4169ee7');
      expect(request.refundAddress, 'u1actualshieldedrecipient');

      expect(find.byKey(const ValueKey('swap_review_panel')), findsOneWidget);
      expect(find.text('Review swap'), findsOneWidget);

      // The recipient identity now lives on the summary's To: line, not in the
      // detail card (which no longer renders To/From address rows).
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('swap_review_info_receive')),
          matching: findAddressLine(
            'To: ${truncatedAddress(_reviewDestination)} on Ethereum',
          ),
        ),
        findsOneWidget,
      );
      final reviewDetails = find.byKey(const ValueKey('swap_review_details'));
      expect(
        find.descendant(of: reviewDetails, matching: find.text('To')),
        findsNothing,
      );
      expect(
        find.descendant(of: reviewDetails, matching: find.text('From')),
        findsNothing,
      );
      expect(
        find.descendant(
          of: reviewDetails,
          matching: find.text(truncatedAddress(_reviewDestination)),
        ),
        findsNothing,
      );
      expect(find.text('Guaranteed minimum'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('swap_review_details_toggle')),
        findsNothing,
      );
      expect(find.text('Expires in'), findsNothing);

      // The fee row keeps value-then-help-icon ordering, right-aligned to the
      // detail card content edge.
      final reviewDetailsRect = tester.getRect(reviewDetails);
      final feeValueRect = tester.getRect(
        find.descendant(
          of: reviewDetails,
          matching: find.text('Included in shown rate'),
        ),
      );
      final feeHelpIconRect = tester.getRect(
        find
            .descendant(
              of: reviewDetails,
              matching: find.byWidgetPredicate(
                (widget) => widget is AppIcon && widget.name == AppIcons.help,
              ),
            )
            .last,
      );
      expect(feeValueRect.right, lessThan(feeHelpIconRect.left));
      // The shared ReviewListRow pill carries a 4px right padding (pr 4), so the
      // trailing help icon now sits the card's content inset (sm) plus that pill
      // padding (xxs) inside the card edge.
      expect(
        feeHelpIconRect.right,
        closeTo(reviewDetailsRect.right - AppSpacing.sm - AppSpacing.xxs, 1),
      );
    },
  );

  testWidgets('fiat pay input converts to a token exact-input quote', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _PricingSwapProvider(const [70]);

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
        seedSwapActivityFixtures: false,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_fiat_value_mode_icon')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '105',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();

    expect(_fieldText(tester, 'swap_amount_field'), '105');
    expect(_fieldText(tester, 'swap_receive_amount_field'), '105');
    expect(find.text('1.5000'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();

    expect(swapProvider.requests, hasLength(1));
    final liveRequest = swapProvider.requests.single;
    expect(liveRequest.dryRun, isFalse);
    expect(liveRequest.mode, SwapQuoteMode.exactInput);
    expect(liveRequest.amount, 1.5);
    expect(liveRequest.amountText, '1.5000');
    expect(liveRequest.amountAsset, SwapAsset.zec);
    expect(
      liveRequest.destination,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
  });

  testWidgets('token amount fields cap fractional digits by asset decimals', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        seedSwapActivityFixtures: false,
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '1.12345678',
    );
    await tester.pump();
    expect(_fieldText(tester, 'swap_amount_field'), '1.12345678');

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '1.123456789',
    );
    await tester.pump();
    expect(_fieldText(tester, 'swap_amount_field'), '1.12345678');

    await tester.enterText(
      find.byKey(const ValueKey('swap_receive_amount_field')),
      '105.123456',
    );
    await tester.pump();
    expect(_fieldText(tester, 'swap_receive_amount_field'), '105.123456');

    await tester.enterText(
      find.byKey(const ValueKey('swap_receive_amount_field')),
      '105.1234567',
    );
    await tester.pump();
    expect(_fieldText(tester, 'swap_receive_amount_field'), '105.123456');
  });

  testWidgets('fiat receive input estimates exact-output locally', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _PricingSwapProvider(const [70.1733333333]);

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
        seedSwapActivityFixtures: false,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_receive_amount_field')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_fiat_value_mode_icon')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('swap_receive_amount_field')),
      '105.26',
    );
    await tester.enterText(
      find.byKey(const ValueKey('swap_receive_amount_field')),
      '105.267',
    );
    await tester.pump();
    expect(_fieldText(tester, 'swap_receive_amount_field'), '105.26');
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();

    expect(_fieldText(tester, 'swap_receive_amount_field'), '105.26');
    expect(_fieldText(tester, 'swap_amount_field'), '105');
    expect(find.text('1.5000'), findsOneWidget);
    expect(swapProvider.requests, isEmpty);
  });

  testWidgets(
    'editing receive amount estimates locally and reviews exact-output quote',
    (tester) async {
      await _setDesktopViewport(tester);
      final swapProvider = _FakeSwapProvider();

      await tester.pumpWidget(
        _routerHarness(
          GoRouter(
            initialLocation: '/swap',
            routes: [_swapRoute(), _swapActivityRoute()],
          ),
          swapProvider: swapProvider,
          seedSwapActivityFixtures: false,
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('swap_receive_amount_field')),
        '105.27',
      );
      await _enterDestinationText(
        tester,
        '0x52908400098527886e0f7030069857d2e4169ee7',
      );
      await tester.pumpAndSettle();

      expect(_fieldText(tester, 'swap_receive_amount_field'), '105.27');
      expect(_fieldText(tester, 'swap_amount_field'), '1.5002');
      expect(swapProvider.requests, isEmpty);

      await tester.tap(find.byKey(const ValueKey('swap_review_button')));
      await tester.pumpAndSettle();

      expect(swapProvider.requests, hasLength(1));
      final liveRequest = swapProvider.requests.single;
      expect(liveRequest.dryRun, isFalse);
      expect(liveRequest.mode, SwapQuoteMode.exactOutput);
      expect(liveRequest.amount, 105.27);
      expect(liveRequest.amountText, '105.27');
      expect(
        liveRequest.destination,
        '0x52908400098527886e0f7030069857d2e4169ee7',
      );
      expect(liveRequest.refundAddress, 'u1actualshieldedrecipient');
      expect(find.text('Review swap'), findsOneWidget);
      expect(find.text('Slippage tolerance'), findsOneWidget);
      expect(find.text('Guaranteed minimum'), findsOneWidget);
    },
  );

  testWidgets(
    'exact-output review blocks start when live required pay exceeds balance',
    (tester) async {
      await _setDesktopViewport(tester);
      final swapProvider = _DriftingExactOutputSwapProvider();

      await tester.pumpWidget(
        _routerHarness(
          GoRouter(
            initialLocation: '/swap',
            routes: [_swapRoute(), _swapActivityRoute()],
          ),
          swapProvider: swapProvider,
          spendableBalance: BigInt.from(155000000),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('swap_receive_amount_field')),
        '105.26',
      );
      await _enterDestinationText(
        tester,
        '0x52908400098527886e0f7030069857d2e4169ee7',
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('swap_review_button')));
      await tester.pumpAndSettle();

      // The ZEC pay side shows the live required-pay amount and its captured
      // fiat ($112.28 = 1.6 ZEC); the external receive side carries the To:
      // recipient line, not a fiat figure.
      _expectReviewInfoAmountFits(
        tester,
        sideKey: const ValueKey('swap_review_info_pay'),
        amountText: '1.6000 ZEC',
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('swap_review_info_pay')),
          matching: find.text(r'$112.28'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('swap_review_info_receive')),
          matching: findAddressLineContaining('To: '),
        ),
        findsOneWidget,
      );
      expect(
        find.text(
          "You don't have enough ZEC for this swap. Try a smaller amount.",
        ),
        findsOneWidget,
      );
      expect(find.text('Not enough ZEC'), findsOneWidget);
      expect(swapProvider.startedQuotes, isEmpty);
    },
  );

  testWidgets('review summary fiat values use the live exact-input quote', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _DriftingExactInputSwapProvider();

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
        seedSwapActivityFixtures: false,
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '1.5',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();

    // The receive side shows the live exact-input receive amount as a single
    // serif 'amount + symbol' string; the ZEC pay side shows the captured fiat
    // ($105.26 = 1.5 ZEC). The receive side carries the To: recipient line, not
    // a fiat figure.
    final reviewSummary = find.byKey(const ValueKey('swap_review_info'));
    expect(
      find.descendant(of: reviewSummary, matching: find.text('123.45 USDC')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('swap_review_info_pay')),
        matching: find.text(r'$105.26'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('swap_review_info_receive')),
        matching: findAddressLineContaining('To: '),
      ),
      findsOneWidget,
    );
  });

  testWidgets('review quote can be cancelled without clearing the draft', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '1.5',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();

    expect(find.text('Review swap'), findsOneWidget);

    await tester.ensureVisible(
      find.byKey(const ValueKey('swap_review_cancel_button')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_review_cancel_button')));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('swap_review_cancel_button')),
      findsNothing,
    );
    expect(_fieldText(tester, 'swap_amount_field'), '1.5');
    expect(
      _destinationSummaryText(tester),
      truncatedAddress(_reviewDestination),
    );
  });

  testWidgets('quote loading separates draft estimate from live review', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _DelayedQuoteSwapProvider();

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '1.5',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('swap_rate_line')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pump();

    expect(find.text('Getting live quote'), findsNothing);
    expect(find.text('Getting quote'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('swap_rate_line')),
        matching: find.byWidgetPredicate(
          (widget) => widget is AppIcon && widget.name == AppIcons.loader,
        ),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('swap_review_button')),
        matching: find.byWidgetPredicate(
          (widget) => widget is AppIcon && widget.name == AppIcons.loader,
        ),
      ),
      findsOneWidget,
    );
    final gettingQuoteRect = tester.getRect(
      find.descendant(
        of: find.byKey(const ValueKey('swap_review_button')),
        matching: find.text('Getting quote'),
      ),
    );
    final buttonLoaderRect = tester.getRect(
      find.descendant(
        of: find.byKey(const ValueKey('swap_review_button')),
        matching: find.byWidgetPredicate(
          (widget) => widget is AppIcon && widget.name == AppIcons.loader,
        ),
      ),
    );
    expect(gettingQuoteRect.left - buttonLoaderRect.right, closeTo(4, 1));
    expect(
      tester
          .widget<GestureDetector>(
            find.byKey(const ValueKey('swap_settings_button')),
          )
          .onTap,
      isNull,
    );
    await tester.tap(find.byKey(const ValueKey('swap_settings_button')));
    await tester.pump();
    expect(find.byKey(const ValueKey('swap_slippage_modal')), findsNothing);

    swapProvider.completeQuote();
    await tester.pumpAndSettle();

    expect(find.text('Getting live quote'), findsNothing);
    expect(find.byKey(const ValueKey('swap_review_panel')), findsOneWidget);
  });

  testWidgets('expired review quote blocks start until reviewed again', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _FakeSwapProvider();

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '1.5',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();
    expect(swapProvider.requests, hasLength(1));

    final container = ProviderScope.containerOf(
      tester.element(find.byType(SwapReviewScreen)),
    );
    container.read(swapStateProvider.notifier).expireReviewQuote();
    await tester.pumpAndSettle();

    expect(
      find.text('Quote expired. Review again for an updated rate.'),
      findsOneWidget,
    );
    expect(find.text('Review again required'), findsNothing);

    expect(find.byKey(const ValueKey('swap_start_button')), findsNothing);
    expect(swapProvider.startedQuotes, isEmpty);

    await tester.tap(find.byKey(const ValueKey('swap_review_again_button')));
    await tester.pumpAndSettle();

    expect(swapProvider.requests, hasLength(2));
    expect(
      find.text('Quote expired. Review again for an updated rate.'),
      findsNothing,
    );
    expect(find.text('Confirm swap'), findsOneWidget);
  });

  testWidgets('review stays visible while a replacement quote is pending', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _DelayedRefreshQuoteSwapProvider();

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '1.5',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(SwapReviewScreen)),
    );
    final notifier = container.read(swapStateProvider.notifier);
    notifier.expireReviewQuote();
    await tester.pumpAndSettle();
    final originalQuote = container.read(swapStateProvider).reviewQuote;

    await tester.tap(find.byKey(const ValueKey('swap_review_again_button')));
    await tester.pump();

    var state = container.read(swapStateProvider);
    expect(state.quoteLoading, isTrue);
    expect(state.reviewVisible, isTrue);
    expect(state.reviewQuote, same(originalQuote));
    expect(find.byType(SwapReviewScreen), findsOneWidget);

    swapProvider.completeRefresh();
    await tester.pumpAndSettle();

    state = container.read(swapStateProvider);
    expect(state.quoteLoading, isFalse);
    expect(state.reviewVisible, isTrue);
    expect(state.reviewQuote, isNot(same(originalQuote)));
    expect(swapProvider.requests, hasLength(2));
    expect(find.text('Confirm swap'), findsOneWidget);
  });

  testWidgets('startIntent blocks a quote whose deadline has already passed', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _FakeSwapProvider(
      quoteExpiresAt: DateTime.utc(2020, 1, 1),
    );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '1.5',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();
    expect(swapProvider.requests, hasLength(1));

    final notifier = ProviderScope.containerOf(
      tester.element(find.byType(SwapReviewScreen)),
    ).read(swapStateProvider.notifier);

    final started = await notifier.startIntent();
    await tester.pumpAndSettle();

    expect(started, isNull);
    expect(swapProvider.startedQuotes, isEmpty);
    expect(
      find.text('Quote expired. Review again for an updated rate.'),
      findsOneWidget,
    );
    expect(find.byType(SwapActivityDetailScreen), findsNothing);
  });

  testWidgets('startIntent blocks a quote inside the expiry safety buffer', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    // Within the 5s pre-deadline buffer in SwapNotifier.startIntent.
    final swapProvider = _FakeSwapProvider(
      quoteExpiresAt: DateTime.now().toUtc().add(const Duration(seconds: 2)),
    );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '1.5',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();

    final notifier = ProviderScope.containerOf(
      tester.element(find.byType(SwapReviewScreen)),
    ).read(swapStateProvider.notifier);

    final started = await notifier.startIntent();
    await tester.pumpAndSettle();

    expect(started, isNull);
    expect(swapProvider.startedQuotes, isEmpty);
  });

  testWidgets('startIntent allows a quote whose deadline is in the future', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _FakeSwapProvider(
      quoteExpiresAt: DateTime.now().toUtc().add(const Duration(hours: 1)),
    );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '1.5',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();

    final notifier = ProviderScope.containerOf(
      tester.element(find.byType(SwapReviewScreen)),
    ).read(swapStateProvider.notifier);

    final started = await notifier.startIntent();
    await tester.pumpAndSettle();

    expect(started, isA<SwapStartedActivity>());
    expect(swapProvider.startedQuotes, hasLength(1));
  });

  testWidgets('quote failure shows an inline error and preserves the draft', (
    tester,
  ) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: _FailingQuoteSwapProvider(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '1.5',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('swap_review_cancel_button')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('swap_quote_error_message')),
      findsOneWidget,
    );
    expect(find.text('Quote unavailable'), findsNothing);
    expect(
      find.textContaining('Quote is unavailable right now.'),
      findsOneWidget,
    );
    expect(_fieldText(tester, 'swap_amount_field'), '1.5');
    expect(
      _destinationSummaryText(tester),
      truncatedAddress(_reviewDestination),
    );
  });

  for (final direction in SwapDirection.values) {
    testWidgets(
      'rejected POC ${direction.name} quotes retire only a refund key',
      (tester) async {
        final provider = _LowAmountQuoteSwapProvider();
        final reservations = _CountingReservations('u1poc', resumesDraft: true);
        final container = await _pumpSwapScreen(
          tester,
          swapProvider: provider,
          reserveSwapAddress: reservations.reserve,
        );
        container.read(swapStateProvider.notifier).selectDirection(direction);
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('swap_amount_field')),
          '0.001',
        );
        await _enterDestinationText(
          tester,
          '0x52908400098527886e0f7030069857d2e4169ee7',
        );
        await tester.pumpAndSettle();
        for (final amount in ['0.001', '0.002', '0.003']) {
          await tester.enterText(
            find.byKey(const ValueKey('swap_amount_field')),
            amount,
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('swap_review_button')));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('swap_quote_error_message')),
            findsOneWidget,
          );
        }
        expect(provider.requests, hasLength(3));
        // NEAR saw each refused refund address, so each quote takes a new
        // one. The wallet resumes an incoming draft until its deadline.
        final keys = direction.sendsZec
            ? ['u1poc1', 'u1poc2', 'u1poc3']
            : ['u1poc1', 'u1poc1', 'u1poc1'];
        expect(reservations.count, 3);
        expect(
          provider.requests.map(
            (r) => direction.sendsZec ? r.refundAddress : r.destination,
          ),
          keys,
        );
      },
    );
  }

  testWidgets('a quoted swap address is never quoted again', (tester) async {
    final reservations = _CountingReservations('u1swap');
    final container = await _pumpSwapScreen(
      tester,
      swapProvider: _FakeSwapProvider(zecDepositMemo: null),
      reserveSwapAddress: reservations.reserve,
    );
    final notifier = container.read(swapStateProvider.notifier);
    notifier.selectDirection(SwapDirection.zecToExternal);
    notifier.updateDestination('0x52908400098527886e0f7030069857d2e4169ee7');
    Future<String?> reviewedRefundAddress(String amount) async {
      notifier.updateAmount(amount);
      await notifier.showReview();
      await tester.pumpAndSettle();
      return container
          .read(swapStateProvider)
          .reviewAddressPlan
          ?.oneClickRefundTo;
    }

    // NEAR quoted the first review's refund address, so it is in NEAR's seen set and
    // the next review gets another.
    expect(await reviewedRefundAddress('0.5'), 'u1swap1');
    expect(await reviewedRefundAddress('0.6'), 'u1swap2');
    expect(reservations.count, 2);
  });

  testWidgets('refreshing a refund quote reserves another refund key', (
    tester,
  ) async {
    final reservations = _CountingReservations('u1swap');
    final store = _BindingReceiveReservationStore();
    final container = await _pumpSwapScreen(
      tester,
      swapProvider: _NewDepositPerQuoteSwapProvider(),
      reservationStore: store,
      reserveSwapAddress: reservations.reserve,
    );
    final notifier = container.read(swapStateProvider.notifier);
    notifier.selectDirection(SwapDirection.zecToExternal);
    notifier.updateAmount('0.5');
    notifier.updateDestination('0x52908400098527886e0f7030069857d2e4169ee7');
    await notifier.showReview();
    await tester.pumpAndSettle();
    notifier.expireReviewQuote();
    await notifier.showReview(preserveCurrentReview: true);
    await tester.pumpAndSettle();

    final state = container.read(swapStateProvider);
    expect(state.quoteError, isNull);
    expect(state.reviewVisible, isTrue);
    expect(state.reviewQuote?.depositInstruction.address, 't1deposit2');
    expect(state.reviewAddressPlan?.oneClickRefundTo, 'u1swap2');
    expect(store.bindings, {
      BigInt.one: 't1deposit1',
      BigInt.two: 't1deposit2',
    });
  });

  testWidgets('an amount edit during a refund quote reserves another refund '
      'key', (tester) async {
    final reservations = _CountingReservations('u1swap');
    final provider = _HeldFirstQuoteSwapProvider();
    final store = _BindingReceiveReservationStore();
    final container = await _pumpSwapScreen(
      tester,
      swapProvider: provider,
      reservationStore: store,
      reserveSwapAddress: reservations.reserve,
    );
    final notifier = container.read(swapStateProvider.notifier);
    notifier.selectDirection(SwapDirection.zecToExternal);
    notifier.updateDestination('0x52908400098527886e0f7030069857d2e4169ee7');
    notifier.updateAmount('0.5');
    final first = notifier.showReview();
    await tester.pumpAndSettle();
    expect(provider.requests, hasLength(1), reason: 'the first quote is sent');

    // The edit quotes again before the first response arrives.
    notifier.updateAmount('0.6');
    final second = notifier.showReview();
    await tester.pumpAndSettle();
    provider.releaseFirst();
    await tester.pumpAndSettle();
    await Future.wait([first, second]);

    expect(reservations.count, 2);
    expect(provider.requests.map((r) => r.refundAddress), [
      'u1swap1',
      'u1swap2',
    ]);
    final state = container.read(swapStateProvider);
    expect(state.quoteError, isNull);
    expect(state.reviewAddressPlan?.oneClickRefundTo, 'u1swap2');
    expect(store.bindings, {
      BigInt.one: 't1deposit1',
      BigInt.two: 't1deposit2',
    });
  });

  for (final sent in [true, false]) {
    testWidgets(
      sent
          ? 'a refund quote whose response is lost retires its refund key'
          : 'a refund quote that never left the device keeps its refund key',
      (tester) async {
        final reservations = _CountingReservations('u1swap');
        final provider = sent
            ? _LostResponseSwapProvider()
            : _UnsentQuoteSwapProvider();
        final container = await _pumpSwapScreen(
          tester,
          swapProvider: provider,
          reserveSwapAddress: reservations.reserve,
        );
        final notifier = container.read(swapStateProvider.notifier);
        notifier.selectDirection(SwapDirection.zecToExternal);
        notifier.updateDestination(
          '0x52908400098527886e0f7030069857d2e4169ee7',
        );
        for (final amount in ['0.5', '0.6']) {
          notifier.updateAmount(amount);
          await notifier.showReview();
          await tester.pumpAndSettle();
          expect(container.read(swapStateProvider).quoteError, isNotNull);
        }

        final attempts = switch (provider) {
          final _UnsentQuoteSwapProvider unsent => unsent.unsent,
          _ => provider.requests,
        };
        expect(attempts.map((r) => r.refundAddress), [
          'u1swap1',
          sent ? 'u1swap2' : 'u1swap1',
        ]);
        expect(reservations.count, sent ? 2 : 1);
      },
    );
  }

  testWidgets('a refund quote whose send hook fails keeps its refund key', (
    tester,
  ) async {
    // Production gives a refund key no send hook, so this address carries an
    // incoming reservation too, whose hook the store refuses before sending.
    final store = _StaleFirstReservationStore(ReceiveErrorKind.other);
    final provider = _FakeSwapProvider();
    var reservations = 0;
    final container = await _pumpSwapScreen(
      tester,
      swapProvider: provider,
      reservationStore: store,
      reserveSwapAddress: ({required accountUuid, required direction}) async {
        reservations++;
        return SwapZecStagingAddress(
          address: 'u1swap$reservations',
          refundIndex: BigInt.from(reservations),
          reservationIndex: BigInt.from(reservations),
        );
      },
    );
    final notifier = container.read(swapStateProvider.notifier);
    notifier.selectDirection(SwapDirection.zecToExternal);
    notifier.updateDestination('0x52908400098527886e0f7030069857d2e4169ee7');
    for (final amount in ['0.5', '0.6']) {
      notifier.updateAmount(amount);
      await notifier.showReview();
      await tester.pumpAndSettle();
      expect(container.read(swapStateProvider).quoteError, isNotNull);
    }

    expect(provider.requests, isEmpty);
    expect(store.begun, [BigInt.one, BigInt.one]);
    expect(reservations, 1);
  });

  testWidgets('POC amount edits share an in-flight address reservation', (
    tester,
  ) async {
    final provider = _LowAmountQuoteSwapProvider();
    final pending = Completer<SwapZecStagingAddress>();
    var reservations = 0;
    final container = await _pumpSwapScreen(
      tester,
      swapProvider: provider,
      reserveSwapAddress: ({required accountUuid, required direction}) {
        reservations++;
        return pending.future;
      },
    );
    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '0.001',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();
    final notifier = container.read(swapStateProvider.notifier);
    final first = notifier.showReview();
    await tester.pump();
    notifier.updateAmount('0.002');
    final second = notifier.showReview();
    await tester.pump();
    expect(reservations, 1);
    pending.complete(
      SwapZecStagingAddress(address: 'u1poc', refundIndex: BigInt.zero),
    );
    await tester.pumpAndSettle();
    await Future.wait([first, second]);
    expect(provider.requests, hasLength(1));
    expect(provider.requests.single.refundAddress, 'u1poc');
  });

  testWidgets('ordinary amount edits each prepare an address and send a '
      'quote', (tester) async {
    final provider = _FakeSwapProvider(zecDepositMemo: null);
    final held = Completer<void>();
    var prepared = 0;
    final container = await _pumpSwapScreen(
      tester,
      swapProvider: provider,
      loadShieldedAddress: ({required accountUuid}) async {
        final index = ++prepared;
        await held.future;
        return 'u1ordinary$index';
      },
    );
    final notifier = container.read(swapStateProvider.notifier);
    notifier.selectDirection(SwapDirection.zecToExternal);
    notifier.updateDestination('0x52908400098527886e0f7030069857d2e4169ee7');
    notifier.updateAmount('0.5');
    final first = notifier.showReview();
    await tester.pump();
    // The edit quotes again while the first address is still being prepared,
    // and starts preparing its own without waiting for the first.
    notifier.updateAmount('0.6');
    final second = notifier.showReview();
    await tester.pump();
    expect(prepared, 2);
    held.complete();
    await tester.pumpAndSettle();
    await Future.wait([first, second]);

    expect(prepared, 2);
    expect(provider.requests.map((r) => r.refundAddress), [
      'u1ordinary1',
      'u1ordinary2',
    ]);
    expect(
      container.read(swapStateProvider).reviewAddressPlan?.oneClickRefundTo,
      'u1ordinary2',
    );
  });

  testWidgets('starting a POC swap consumes the cached receiving key', (
    tester,
  ) async {
    var reservations = 0;
    final purposes = <SwapDirection>[];
    final container = await _pumpSwapScreen(
      tester,
      swapProvider: _FakeSwapProvider(zecDepositMemo: null),
      reserveSwapAddress: ({required accountUuid, required direction}) async {
        purposes.add(direction);
        reservations++;
        // Only an address that refunds ZEC has a refund key index.
        return SwapZecStagingAddress(
          address: 'u1poc$reservations',
          refundIndex: direction.sendsZec ? BigInt.from(reservations) : null,
        );
      },
    );
    final notifier = container.read(swapStateProvider.notifier);
    notifier.selectDirection(SwapDirection.externalToZec);
    notifier.updateAmount('25');
    notifier.updateDestination('0x52908400098527886e0f7030069857d2e4169ee7');
    await tester.pumpAndSettle();
    await notifier.showReview();
    await tester.pumpAndSettle();
    expect(
      container.read(swapStateProvider).reviewAddressPlan?.oneClickRecipient,
      'u1poc1',
    );
    expect(await notifier.startIntent(), isA<SwapStartedActivity>());
    await tester.pumpAndSettle();
    notifier.updateAmount('30');
    notifier.updateDestination('0x52908400098527886e0f7030069857d2e4169ee7');
    await notifier.showReview();
    await tester.pumpAndSettle();
    expect(reservations, 2);
    expect(
      container.read(swapStateProvider).reviewAddressPlan?.oneClickRecipient,
      'u1poc2',
    );
    notifier.selectDirection(SwapDirection.zecToExternal);
    notifier.updateAmount('0.1');
    await notifier.showReview();
    await tester.pumpAndSettle();
    expect(reservations, 3);
    expect(purposes.last, SwapDirection.zecToExternal);
    expect(
      container.read(swapStateProvider).reviewAddressPlan?.oneClickRefundTo,
      'u1poc3',
    );
  });

  testWidgets('an incoming swap address survives cancels and direction '
      'switches', (tester) async {
    final purposes = <SwapDirection>[];
    final container = await _pumpSwapScreen(
      tester,
      swapProvider: _FakeSwapProvider(zecDepositMemo: null),
      reserveSwapAddress: ({required accountUuid, required direction}) async {
        purposes.add(direction);
        // The wallet resumes the incoming draft for each quote.
        final n = direction.sendsZec ? purposes.length : 1;
        final index = BigInt.from(n);
        return SwapZecStagingAddress(
          address: 'u1${direction.name}$n',
          refundIndex: direction.sendsZec ? index : null,
          reservationIndex: direction.sendsZec ? null : index,
        );
      },
    );
    final notifier = container.read(swapStateProvider.notifier);
    Future<String?> reviewedRecipient(String amount) async {
      notifier.updateAmount(amount);
      notifier.updateDestination('0x52908400098527886e0f7030069857d2e4169ee7');
      await notifier.showReview();
      await tester.pumpAndSettle();
      return container
          .read(swapStateProvider)
          .reviewAddressPlan
          ?.oneClickRecipient;
    }

    notifier.selectDirection(SwapDirection.externalToZec);
    expect(await reviewedRecipient('25'), 'u1externalToZec1');
    // An amount edit clears the review; quoting again keeps the address.
    expect(await reviewedRecipient('30'), 'u1externalToZec1');
    // A refund quote in the other direction leaves the incoming one cached.
    notifier.selectDirection(SwapDirection.zecToExternal);
    notifier.updateAmount('0.1');
    await notifier.showReview();
    await tester.pumpAndSettle();
    notifier.selectDirection(SwapDirection.externalToZec);
    expect(await reviewedRecipient('35'), 'u1externalToZec1');
    expect(purposes, [
      SwapDirection.externalToZec,
      SwapDirection.externalToZec,
      SwapDirection.zecToExternal,
      SwapDirection.externalToZec,
    ]);
  });

  testWidgets('a cached incoming address is quoted again only while the '
      "wallet's filters are fresh", (tester) async {
    // The wallet resumes one draft while its filter marker is within 10 blocks
    // of the tip, and refuses it otherwise. A recovery round moves the marker
    // to the tip.
    var tip = 100;
    var marker = tip;
    var reserved = 0;
    late final _FakeSwapSyncNotifier sync;
    var rounds = 0;
    final container = await _pumpSwapScreen(
      tester,
      swapProvider: _FakeSwapProvider(zecDepositMemo: null),
      reservationStore: _FakeReceiveReservationStore(),
      reserveSwapAddress: ({required accountUuid, required direction}) async {
        reserved++;
        if (sync.swapRecoveryRounds > rounds) marker = tip;
        if (tip - marker > 10) {
          throw const ReceiveError(
            message: 'Waiting on filters',
            kind: ReceiveErrorKind.receiveHistory,
          );
        }
        return SwapZecStagingAddress(
          address: 'u1draft',
          reservationIndex: BigInt.one,
        );
      },
    );
    sync = container.read(syncProvider.notifier) as _FakeSwapSyncNotifier;
    rounds = sync.swapRecoveryRounds;
    final notifier = container.read(swapStateProvider.notifier);
    Future<SwapState> quote(String amount) async {
      notifier.updateAmount(amount);
      notifier.updateDestination('0x52908400098527886e0f7030069857d2e4169ee7');
      await notifier.showReview();
      await tester.pumpAndSettle();
      return container.read(swapStateProvider);
    }

    notifier.selectDirection(SwapDirection.externalToZec);
    expect((await quote('25')).reviewAddressPlan?.oneClickRecipient, 'u1draft');
    expect(reserved, 1);

    tip += 11;
    final state = await quote('30');
    expect(state.quoteError, isNull);
    expect(state.reviewAddressPlan?.oneClickRecipient, 'u1draft');
    expect(reserved, 3, reason: 'refused while stale, then allowed');
    expect(sync.swapRecoveryRounds, rounds + 1);
  });

  for (final (kind, name) in [
    (
      ReceiveErrorKind.stale,
      'a stale incoming reservation is replaced and quoted again',
    ),
    (
      ReceiveErrorKind.receiveHistory,
      'a quote refused while its address is rechecked uses a new one',
    ),
  ]) {
    testWidgets(name, (tester) async {
      final reservations = _CountingReservations('u1incoming');
      final store = _StaleFirstReservationStore(kind);
      final container = await _pumpSwapScreen(
        tester,
        swapProvider: _FakeSwapProvider(zecDepositMemo: null),
        reservationStore: store,
        reserveSwapAddress: reservations.reserve,
      );
      final sync =
          container.read(syncProvider.notifier) as _FakeSwapSyncNotifier;
      final rounds = sync.swapRecoveryRounds;
      final notifier = container.read(swapStateProvider.notifier);
      notifier.selectDirection(SwapDirection.externalToZec);
      notifier.updateAmount('25');
      notifier.updateDestination('0x52908400098527886e0f7030069857d2e4169ee7');
      await notifier.showReview();
      await tester.pumpAndSettle();

      final state = container.read(swapStateProvider);
      expect(state.quoteError, isNull);
      // The refused address is dropped and the wallet prepares another. A
      // rechecked one waits for a recovery round first.
      expect(state.reviewAddressPlan?.oneClickRecipient, 'u1incoming2');
      expect(store.begun, [BigInt.one, BigInt.two]);
      expect(reservations.count, 2);
      if (kind == ReceiveErrorKind.receiveHistory) {
        expect(sync.swapRecoveryRounds, rounds + 1);
      }
    });
  }

  testWidgets('expired private quotes holding every receive slot are freed', (
    tester,
  ) async {
    final wallet = _ReceiveSlots({'stale-1', 'stale-2', 'stale-3', 'stale-4'});
    final swapProvider = _FailingStatusSwapProvider({'stale-1'});
    final deadline = DateTime.now().toUtc().subtract(const Duration(days: 2));
    final container = await _pumpSwapScreen(
      tester,
      sessionStore: _FakeSwapPersistenceStore(
        initialIntents: [
          for (final id in wallet.held.toList())
            _persistedExternalToZecIntent(
              id: id,
              stagingAddress: 'u1$id',
            ).copyWith(depositDeadline: deadline, privateAddress: true),
        ],
      ),
      swapProvider: swapProvider,
      reservationStore: _FakeReceiveReservationStore(),
      reserveSwapAddress: wallet.reserve,
      onProviderSnapshot: wallet.observe,
    );
    final notifier = container.read(swapStateProvider.notifier);
    // Expired private quotes the wallet may still hold stay polled, so the
    // first poll already frees the three whose status request succeeds.
    expect(wallet.held, {'stale-1'});
    notifier.selectDirection(SwapDirection.externalToZec);
    notifier.updateAmount('25');
    notifier.updateDestination('0x52908400098527886e0f7030069857d2e4169ee7');
    await notifier.showReview();
    await tester.pumpAndSettle();

    // The provider failed for one stale quote, and the other three were still
    // refreshed and freed, so the new quote reserved an address.
    final state = container.read(swapStateProvider);
    expect(state.quoteError, isNull);
    expect(state.reviewAddressPlan?.oneClickRecipient, 'u1incoming');
    expect(swapProvider.statusRequests.map((r) => r.depositAddress).toSet(), {
      'stale-1',
      'stale-2',
      'stale-3',
      'stale-4',
    });
    expect(wallet.held, {'stale-1', 'incoming'});
  });

  for (final kind in [
    ReceiveErrorKind.receiveHistory,
    ReceiveErrorKind.limit,
  ]) {
    testWidgets('a reservation waiting on ${kind.name} is retried once', (
      tester,
    ) async {
      final reservation = _WaitingFirstReservation(kind);
      final swapProvider = _FakeSwapProvider(zecDepositMemo: null);
      final store = _StaleFirstReservationStore();
      final container = await _pumpSwapScreen(
        tester,
        sessionStore: _FakeSwapPersistenceStore(
          initialIntents: [
            _persistedExternalToZecIntent(
              id: 'held-incoming-quote',
              stagingAddress: 'u1held',
            ).copyWith(privateAddress: true),
          ],
        ),
        swapProvider: swapProvider,
        reservationStore: store,
        reserveSwapAddress: reservation.reserve,
      );
      final sync =
          container.read(syncProvider.notifier) as _FakeSwapSyncNotifier;
      final rounds = sync.swapRecoveryRounds;
      final statuses = swapProvider.statusRequests.length;
      final notifier = container.read(swapStateProvider.notifier);
      notifier.selectDirection(SwapDirection.externalToZec);
      notifier.updateAmount('25');
      notifier.updateDestination('0x52908400098527886e0f7030069857d2e4169ee7');
      await notifier.showReview();
      await tester.pumpAndSettle();

      final state = container.read(swapStateProvider);
      expect(state.quoteError, isNull);
      expect(state.reviewAddressPlan?.oneClickRecipient, 'u1incoming2');
      expect(reservation.calls, 2);
      // A recovery round checks the next address's history, or recovers
      // payouts of paid swaps still holding their addresses.
      expect(sync.swapRecoveryRounds, rounds + 1);
      if (kind == ReceiveErrorKind.limit) {
        // Fresh statuses let the wallet release expired quotes it holds.
        expect(swapProvider.statusRequests.length, greaterThan(statuses));
      }
    });
  }

  testWidgets('a prepared address is quoted without waiting on recovery', (
    tester,
  ) async {
    final reservations = _CountingReservations('u1incoming');
    final container = await _pumpSwapScreen(
      tester,
      swapProvider: _FakeSwapProvider(zecDepositMemo: null),
      reservationStore: _FakeReceiveReservationStore(),
      reserveSwapAddress: reservations.reserve,
    );
    final sync = container.read(syncProvider.notifier) as _FakeSwapSyncNotifier;
    final rounds = sync.swapRecoveryRounds;
    final notifier = container.read(swapStateProvider.notifier);
    notifier.selectDirection(SwapDirection.externalToZec);
    notifier.updateAmount('25');
    notifier.updateDestination('0x52908400098527886e0f7030069857d2e4169ee7');
    await notifier.showReview();
    await tester.pumpAndSettle();

    expect(container.read(swapStateProvider).quoteError, isNull);
    expect(reservations.count, 1);
    expect(sync.swapRecoveryRounds, rounds, reason: 'nothing to wait for');
  });

  testWidgets('a Limit retry refreshes only private incoming swaps', (
    tester,
  ) async {
    final expired = DateTime.now().toUtc().subtract(const Duration(hours: 1));
    final swapProvider = _FakeSwapProvider(zecDepositMemo: null);
    final container = await _pumpSwapScreen(
      tester,
      sessionStore: _FakeSwapPersistenceStore(
        initialIntents: [
          _persistedExternalToZecIntent(
            id: 'expired-ordinary',
            stagingAddress: 'u1ordinary',
          ).copyWith(
            status: SwapIntentStatus.expired,
            depositDeadline: expired,
          ),
          _persistedExternalToZecIntent(
            id: 'expired-private',
            stagingAddress: 'u1private',
          ).copyWith(
            status: SwapIntentStatus.expired,
            depositDeadline: expired,
            privateAddress: true,
          ),
        ],
      ),
      swapProvider: swapProvider,
      reservationStore: _StaleFirstReservationStore(),
      reserveSwapAddress: _WaitingFirstReservation(
        ReceiveErrorKind.limit,
      ).reserve,
    );
    final statuses = swapProvider.statusRequests.length;
    final notifier = container.read(swapStateProvider.notifier);
    notifier.selectDirection(SwapDirection.externalToZec);
    notifier.updateAmount('25');
    notifier.updateDestination('0x52908400098527886e0f7030069857d2e4169ee7');
    await notifier.showReview();
    await tester.pumpAndSettle();

    expect(
      swapProvider.statusRequests.skip(statuses).map((r) => r.depositAddress),
      ['expired-private'],
    );
  });

  for (final (failure, message, name) in <(Object?, String, String)>[
    (
      null,
      testL10n.swapNoticePrivateReceiveAddressPreparing,
      'a round that leaves the check running asks to try again soon',
    ),
    (
      const ReceiveError(
        message: 'Swap history check has not started.',
        kind: ReceiveErrorKind.waitingForSync,
      ),
      testL10n.swapNoticePrivateReceiveAddressPreparing,
      'a round waiting for wallet sync asks to try again soon',
    ),
    (
      const ReceiveError(
        message:
            "The swap recovery service hasn't caught up with this "
            'wallet yet. Try again in a few minutes.',
        kind: ReceiveErrorKind.waitingForService,
      ),
      testL10n.swapNoticePrivateReceiveAddressPreparing,
      'a round waiting for the receiver service asks to try again soon',
    ),
    (
      const ReceiveError(message: 'HTTP 503', kind: ReceiveErrorKind.other),
      testL10n.swapNoticePrivateReceiveAddressUnavailable,
      'a failed round says private swap addresses are unavailable',
    ),
    (
      const ReceiveError(
        message:
            'Update Vizor to keep checking private swap addresses. '
            'Your saved progress is kept.',
        kind: ReceiveErrorKind.upgradeRequired,
      ),
      testL10n.swapRecoveryUpdateRequired,
      'a round that needs a newer app asks for an update',
    ),
  ]) {
    testWidgets('an address history still unchecked after its retry: $name', (
      tester,
    ) async {
      var reservations = 0;
      final container = await _pumpSwapScreen(
        tester,
        swapProvider: _FakeSwapProvider(zecDepositMemo: null),
        reservationStore: _StaleFirstReservationStore(),
        reserveSwapAddress: ({required accountUuid, required direction}) async {
          reservations++;
          throw const ReceiveError(
            message: 'Preparing a private swap address. Try again in a moment.',
            kind: ReceiveErrorKind.receiveHistory,
          );
        },
      );
      final sync =
          container.read(syncProvider.notifier) as _FakeSwapSyncNotifier;
      sync.swapRecoveryFailure = failure;
      final rounds = sync.swapRecoveryRounds;
      final notifier = container.read(swapStateProvider.notifier);
      notifier.selectDirection(SwapDirection.externalToZec);
      notifier.updateAmount('25');
      notifier.updateDestination('0x52908400098527886e0f7030069857d2e4169ee7');
      await notifier.showReview();
      await tester.pumpAndSettle();

      final state = container.read(swapStateProvider);
      expect(state.quoteError?.text(testL10n), message);
      expect(state.quoteLoading, isFalse);
      expect(state.reviewVisible, isFalse);
      expect(find.text(message), findsOneWidget);
      // One round ran, and the address was asked for again after it.
      expect(sync.swapRecoveryRounds, rounds + 1);
      expect(reservations, 2);
    });
  }

  testWidgets(
    'with NEAR swap privacy on, an address still unchecked after its retry '
    'waits on the button until the next round',
    (tester) async {
      final container = await _pumpSwapScreen(
        tester,
        swapProvider: _FakeSwapProvider(zecDepositMemo: null),
        nearSwapPrivacy: _OnNearSwapPrivacyNotifier.new,
        reservationStore: _StaleFirstReservationStore(),
        reserveSwapAddress: ({required accountUuid, required direction}) async {
          throw const ReceiveError(
            message: 'Preparing a private swap address. Try again in a moment.',
            kind: ReceiveErrorKind.receiveHistory,
          );
        },
      );
      final notifier = container.read(swapStateProvider.notifier);
      notifier.selectDirection(SwapDirection.externalToZec);
      notifier.updateAmount('25');
      notifier.updateDestination('0x52908400098527886e0f7030069857d2e4169ee7');
      await notifier.showReview();
      await tester.pumpAndSettle();

      final button = find.byKey(const ValueKey('swap_review_button'));
      expect(container.read(swapStateProvider).quoteError, isNull);
      expect(
        find.descendant(of: button, matching: find.text('Preparing address…')),
        findsOneWidget,
      );
      expect(tester.widget<AppButton>(button).onPressed, isNull);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('swap_one_time_address_payout')),
          matching: find.text('Preparing address…'),
        ),
        findsOneWidget,
      );

      // The next round may have checked it, so the button asks again.
      container.read(swapRecoveryRoundsProvider.notifier).ended();
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: button, matching: find.text('Review swap')),
        findsOneWidget,
      );
      expect(tester.widget<AppButton>(button).onPressed, isNotNull);
    },
  );

  testWidgets('the history lookup after turning on NEAR swap privacy holds the '
      'button before any quote', (tester) async {
    final container = await _pumpSwapScreen(
      tester,
      swapProvider: _FakeSwapProvider(zecDepositMemo: null),
      nearSwapPrivacy: _OnNearSwapPrivacyNotifier.new,
    );
    final sync = container.read(syncProvider.notifier) as _FakeSwapSyncNotifier;
    sync.swapAccountReadinessResult = const SwapAccountReadiness(
      seedWalk: true,
      lookups: false,
      awaitingAdmission: false,
    );
    final notifier = container.read(swapStateProvider.notifier);
    notifier.selectDirection(SwapDirection.externalToZec);
    notifier.updateAmount('25');
    notifier.updateDestination('0x52908400098527886e0f7030069857d2e4169ee7');
    container.read(swapRecoveryRoundsProvider.notifier).ended();
    await tester.pumpAndSettle();

    final button = find.byKey(const ValueKey('swap_review_button'));
    expect(
      find.descendant(of: button, matching: find.text('Preparing address…')),
      findsOneWidget,
    );
    expect(tester.widget<AppButton>(button).onPressed, isNull);

    // A failed round lets a press show why instead of waiting.
    container.read(swapRecoveryRoundFailedProvider.notifier).set(true);
    await tester.pumpAndSettle();
    expect(tester.widget<AppButton>(button).onPressed, isNotNull);
  });

  testWidgets('an unfinished history check whose round waits for a server '
      'asks for one, and the button opens the server picker', (tester) async {
    final container = await _pumpSwapScreen(
      tester,
      swapProvider: _FakeSwapProvider(zecDepositMemo: null),
      nearSwapPrivacy: _OnNearSwapPrivacyNotifier.new,
    );
    final sync = container.read(syncProvider.notifier) as _FakeSwapSyncNotifier;
    sync.swapAccountReadinessResult = const SwapAccountReadiness(
      seedWalk: true,
      lookups: false,
      awaitingAdmission: false,
    );
    final notifier = container.read(swapStateProvider.notifier);
    notifier.selectDirection(SwapDirection.externalToZec);
    notifier.updateAmount('25');
    notifier.updateDestination('0x52908400098527886e0f7030069857d2e4169ee7');
    container.read(swapRecoveryNeedsServerProvider.notifier).set(true);
    container.read(swapRecoveryRoundsProvider.notifier).ended();
    await tester.pumpAndSettle();

    final button = find.byKey(const ValueKey('swap_review_button'));
    expect(
      find.descendant(of: button, matching: find.text('Choose a server')),
      findsOneWidget,
    );
    await tester.tap(button);
    await tester.pumpAndSettle();
    final popup = find.byKey(const ValueKey('wallet_pir_server_popup'));
    expect(popup, findsOneWidget);
    Navigator.of(tester.element(popup)).pop();
    await tester.pumpAndSettle();

    // Choosing a server clears it, and the address is prepared as usual.
    container.read(swapRecoveryNeedsServerProvider.notifier).set(false);
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: button, matching: find.text('Preparing address…')),
      findsOneWidget,
    );
    expect(tester.widget<AppButton>(button).onPressed, isNull);
  });

  testWidgets('a ZEC swap with a one-time refund address waits for sync', (
    tester,
  ) async {
    final container = await _pumpSwapScreen(
      tester,
      swapProvider: _FakeSwapProvider(),
      nearSwapPrivacy: _OnNearSwapPrivacyNotifier.new,
      syncHeights: (chainTip: 1000, scanned: 900),
      ironwoodBalance: BigInt.from(10000000000),
    );
    final notifier = container.read(swapStateProvider.notifier);
    notifier.selectDirection(SwapDirection.zecToExternal);
    notifier.updateAmount('1');
    notifier.updateDestination('0x52908400098527886e0f7030069857d2e4169ee7');
    await tester.pumpAndSettle();

    final button = find.byKey(const ValueKey('swap_review_button'));
    expect(
      find.descendant(of: button, matching: find.text('Waiting for sync…')),
      findsOneWidget,
    );
    expect(tester.widget<AppButton>(button).onPressed, isNull);
  });

  testWidgets('a payment with a one-time refund address waits for sync', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _routerHarness(
        GoRouter(initialLocation: '/pay', routes: [_payRoute()]),
        seedSwapActivityFixtures: false,
        nearSwapPrivacy: _OnNearSwapPrivacyNotifier.new,
        syncHeights: (chainTip: 1000, scanned: 900),
        ironwoodBalance: BigInt.from(10000000000),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('pay_amount_input')),
      '25',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('pay_amount_continue_button')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('pay_recipient_search_field')),
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();

    final button = find.byKey(const ValueKey('pay_select_recipient_button'));
    expect(
      find.descendant(of: button, matching: find.text('Waiting for sync…')),
      findsOneWidget,
    );
    expect(tester.widget<AppButton>(button).onPressed, isNull);
  });

  for (final privacy in [true, false]) {
    testWidgets(
      'a ZEC amount above the Ironwood balance '
      '${privacy ? 'is short with NEAR swap privacy on' : 'is fine with it off'}',
      (tester) async {
        final container = await _pumpSwapScreen(
          tester,
          swapProvider: _FakeSwapProvider(),
          nearSwapPrivacy: privacy
              ? _OnNearSwapPrivacyNotifier.new
              : _FakeNearSwapPrivacyNotifier.new,
          ironwoodBalance: BigInt.from(820000000),
        );
        final notifier = container.read(swapStateProvider.notifier);
        notifier.selectDirection(SwapDirection.zecToExternal);
        notifier.updateAmount('9');
        notifier.updateDestination(
          '0x52908400098527886e0f7030069857d2e4169ee7',
        );
        await tester.pumpAndSettle();

        final button = find.byKey(const ValueKey('swap_review_button'));
        const message =
            'Private swaps use Ironwood ZEC only. You have 8.2\u00A0ZEC there.';
        if (privacy) {
          expect(
            find.descendant(of: button, matching: find.text('Not enough ZEC')),
            findsOneWidget,
          );
          expect(find.text(message), findsOneWidget);
        } else {
          expect(
            find.descendant(of: button, matching: find.text('Review swap')),
            findsOneWidget,
          );
          expect(find.text(message), findsNothing);
        }
      },
    );
  }

  for (final (shortfall, name) in [
    (true, 'wraps the Ironwood shortfall in full'),
    (false, 'keeps two lines for not enough ZEC'),
  ]) {
    testWidgets('the Pay review $name with large text in the narrowest '
        'window', (tester) async {
      await ignoringFlexOverflows(() async {
        await setWidgetTestViewport(
          tester,
          const Size(AppWindowSizing.minWidth, AppWindowSizing.minHeight),
        );
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.pumpWidget(
          _routerHarness(
            GoRouter(initialLocation: '/pay', routes: [_payRoute()]),
            seedSwapActivityFixtures: false,
            swapProvider: _FakeSwapProvider(zecDepositMemo: null),
            nearSwapPrivacy: shortfall
                ? _OnNearSwapPrivacyNotifier.new
                : _FakeNearSwapPrivacyNotifier.new,
            reserveSwapAddress: shortfall
                ? _CountingReservations('u1pay').reserve
                : null,
            spendableBalance: shortfall ? null : BigInt.from(1000),
            ironwoodBalance: BigInt.from(1000),
          ),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('pay_amount_input')),
          '25',
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('pay_amount_continue_button')),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('pay_recipient_search_field')),
          '0x52908400098527886e0f7030069857d2e4169ee7',
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('pay_select_recipient_button')),
        );
        await tester.pumpAndSettle();

        if (shortfall) {
          await expectTextFullyShown(
            tester,
            'Private payments use Ironwood ZEC only. '
            'You have 0.00001\u00A0ZEC there.',
          );
        } else {
          final reason = tester.widget<Text>(
            find.text(
              "You don't have enough ZEC for this payment. "
              'Try a smaller amount.',
            ),
          );
          expect(reason.maxLines, 2);
          expect(reason.overflow, TextOverflow.ellipsis);
        }
      });
    });
  }

  testWidgets('privacy mode masks the Ironwood balance in a shortfall', (
    tester,
  ) async {
    final container = await _pumpSwapScreen(
      tester,
      swapProvider: _FakeSwapProvider(),
      nearSwapPrivacy: _OnNearSwapPrivacyNotifier.new,
      bootstrap: _privacyModeBootstrap,
      ironwoodBalance: BigInt.from(820000000),
    );
    final notifier = container.read(swapStateProvider.notifier);
    notifier.selectDirection(SwapDirection.zecToExternal);
    notifier.updateAmount('9');
    notifier.updateDestination('0x52908400098527886e0f7030069857d2e4169ee7');
    await tester.pumpAndSettle();

    expect(
      find.text(
        'Private swaps use Ironwood ZEC only. You have •••••• ZEC there.',
      ),
      findsOneWidget,
    );
  });

  for (final (failure, message, name) in <(Object?, String, String)>[
    (
      null,
      testL10n.swapNoticePrivateReceiveAddressLimit,
      'a round that succeeded says too many swaps are waiting',
    ),
    (
      const ReceiveError(
        message:
            "The swap recovery service hasn't caught up with this "
            'wallet yet. Try again in a few minutes.',
        kind: ReceiveErrorKind.waitingForService,
      ),
      testL10n.swapNoticePrivateReceiveAddressLimit,
      'a round waiting for the receiver service says the same',
    ),
    (
      const ReceiveError(message: 'HTTP 503', kind: ReceiveErrorKind.other),
      testL10n.swapNoticePrivateReceiveAddressUnavailable,
      'a failed round says private swap addresses are unavailable',
    ),
  ]) {
    testWidgets('every receive address still held after its retry: $name', (
      tester,
    ) async {
      var reservations = 0;
      final container = await _pumpSwapScreen(
        tester,
        swapProvider: _FakeSwapProvider(zecDepositMemo: null),
        reservationStore: _StaleFirstReservationStore(),
        reserveSwapAddress: ({required accountUuid, required direction}) async {
          reservations++;
          throw const ReceiveError(
            message:
                'No swap address is free. Wait for a swap in progress to '
                'finish.',
            kind: ReceiveErrorKind.limit,
          );
        },
      );
      final sync =
          container.read(syncProvider.notifier) as _FakeSwapSyncNotifier;
      sync.swapRecoveryFailure = failure;
      final rounds = sync.swapRecoveryRounds;
      final notifier = container.read(swapStateProvider.notifier);
      notifier.selectDirection(SwapDirection.externalToZec);
      notifier.updateAmount('25');
      notifier.updateDestination('0x52908400098527886e0f7030069857d2e4169ee7');
      await notifier.showReview();
      await tester.pumpAndSettle();

      final state = container.read(swapStateProvider);
      expect(state.quoteError?.text(testL10n), message);
      expect(state.quoteLoading, isFalse);
      expect(state.reviewVisible, isFalse);
      // One round ran, and the address was asked for again after it.
      expect(sync.swapRecoveryRounds, rounds + 1);
      expect(reservations, 2);
      // Only the waiting swaps can free an address, so it links to them.
      expect(
        find.text('View swaps'),
        message == testL10n.swapNoticePrivateReceiveAddressLimit
            ? findsOneWidget
            : findsNothing,
      );
    });
  }

  testWidgets('a failed status refresh during a Limit retry ends loading', (
    tester,
  ) async {
    final reservation = _WaitingFirstReservation(ReceiveErrorKind.limit);
    final store = _FlakySaveSwapPersistenceStore(
      initialIntents: [
        _persistedExternalToZecIntent(
          id: 'held-incoming-quote',
          stagingAddress: 'u1held',
        ).copyWith(privateAddress: true),
      ],
    );
    final container = await _pumpSwapScreen(
      tester,
      sessionStore: store,
      swapProvider: _FakeSwapProvider(zecDepositMemo: null),
      reservationStore: _StaleFirstReservationStore(),
      reserveSwapAddress: reservation.reserve,
    );
    final notifier = container.read(swapStateProvider.notifier);
    notifier.selectDirection(SwapDirection.externalToZec);
    notifier.updateAmount('25');
    notifier.updateDestination('0x52908400098527886e0f7030069857d2e4169ee7');
    store.failSaves = true;
    await notifier.showReview();
    await tester.pumpAndSettle();

    final state = container.read(swapStateProvider);
    expect(state.quoteLoading, isFalse);
    expect(state.quoteError, isNotNull);
    expect(state.reviewVisible, isFalse);
    expect(reservation.calls, 1, reason: 'no retry after the failed refresh');
  });

  testWidgets('a private start that finishes after an account switch is '
      'saved for its account', (tester) async {
    final reservations = _CountingReservations('u1incoming');
    final store = _HeldStartReservationStore();
    final sessionStore = _FakeSwapPersistenceStore();
    final container = await _pumpSwapScreen(
      tester,
      swapProvider: _FakeSwapProvider(zecDepositMemo: null),
      sessionStore: sessionStore,
      reservationStore: store,
      reserveSwapAddress: reservations.reserve,
      bootstrap: _twoAccountBootstrap,
      accountNotifier: () =>
          _FakeSwapAccountNotifier(_twoAccountBootstrap.initialAccountState),
    );
    final notifier = container.read(swapStateProvider.notifier);
    notifier.selectDirection(SwapDirection.externalToZec);
    notifier.updateAmount('25');
    notifier.updateDestination('0x52908400098527886e0f7030069857d2e4169ee7');
    await notifier.showReview();
    await tester.pumpAndSettle();
    expect(
      container.read(swapStateProvider).reviewQuote?.receiveRequestId,
      isNotNull,
    );

    // The wallet holds the start while the user switches to account-2.
    final start = notifier.startIntent();
    await tester.pump();
    await container.read(accountProvider.notifier).switchAccount('account-2');
    await tester.pumpAndSettle();
    store.release();
    expect(await start, isNull, reason: 'no navigation for account-2');
    await tester.pumpAndSettle();

    expect(
      container
          .read(swapStateProvider)
          .intents
          .where((intent) => intent.accountUuid == 'account-1'),
      isEmpty,
      reason: "account-2's screen is left alone",
    );
    final saved = await sessionStore.loadRecords(accountUuid: 'account-1');
    expect(
      saved,
      hasLength(1),
      reason: 'the started swap is saved for account-1',
    );
    expect(saved.single.privateAddress, isTrue);
  });

  testWidgets('a private start that finishes while its account reloads keeps '
      "the account's other swaps", (tester) async {
    final reservations = _CountingReservations('u1incoming');
    final store = _HeldStartReservationStore();
    // Account-1 already has swap X. Its loads are held once the test asks.
    final sessionStore = _DelayedLoadSwapPersistenceStore(
      delayedAccounts: <String>{},
      initialIntents: [
        _persistedExternalToZecIntent(id: 'swap-x', stagingAddress: 'u1x'),
      ],
    );
    final container = await _pumpSwapScreen(
      tester,
      swapProvider: _FakeSwapProvider(zecDepositMemo: null),
      sessionStore: sessionStore,
      reservationStore: store,
      reserveSwapAddress: reservations.reserve,
      bootstrap: _twoAccountBootstrap,
      accountNotifier: () =>
          _FakeSwapAccountNotifier(_twoAccountBootstrap.initialAccountState),
    );
    final notifier = container.read(swapStateProvider.notifier);
    notifier.selectDirection(SwapDirection.externalToZec);
    notifier.updateAmount('25');
    notifier.updateDestination('0x52908400098527886e0f7030069857d2e4169ee7');
    await notifier.showReview();
    await tester.pumpAndSettle();

    // The start waits on the wallet while the user goes to account-2 and back,
    // and account-1's swaps are still reloading when the start finishes.
    final start = notifier.startIntent();
    await tester.pump();
    final accounts = container.read(accountProvider.notifier);
    await accounts.switchAccount('account-2');
    await tester.pumpAndSettle();
    sessionStore.delayedAccounts.add('account-1');
    await accounts.switchAccount('account-1');
    await tester.pump();
    store.release();
    await tester.pump();
    sessionStore.completeLoad('account-1');
    expect(await start, isNull, reason: 'the screen moved during the start');
    await tester.pumpAndSettle();

    final saved = await sessionStore.loadRecords(accountUuid: 'account-1');
    expect(
      saved.map((record) => record.id),
      containsAll(<String>['swap-x', '0xlive-deposit']),
      reason: 'the new swap merged in beside swap X',
    );
    expect(
      container.read(swapStateProvider).intents.map((intent) => intent.id),
      containsAll(<String>['swap-x', '0xlive-deposit']),
      reason: "account-1's reload shows both",
    );
  });

  testWidgets('a private start that finishes while its account reloads is '
      'never shown or saved as starting again', (tester) async {
    final store = _HeldStartReservationStore();
    final sessionStore = _DelayedLoadSwapPersistenceStore(
      delayedAccounts: <String>{},
    );
    // Status refreshes stay held, so none replaces the reloaded copy.
    final container = await _pumpSwapScreen(
      tester,
      swapProvider: _PendingExternalDepositSwapProvider(
        statusGate: Completer<void>(),
      ),
      sessionStore: sessionStore,
      reservationStore: store,
      reserveSwapAddress: _CountingReservations('u1incoming').reserve,
      bootstrap: _twoAccountBootstrap,
      accountNotifier: () =>
          _FakeSwapAccountNotifier(_twoAccountBootstrap.initialAccountState),
    );
    final notifier = container.read(swapStateProvider.notifier);
    notifier.selectDirection(SwapDirection.externalToZec);
    notifier.updateAmount('25');
    notifier.updateDestination('0x52908400098527886e0f7030069857d2e4169ee7');
    await notifier.showReview();
    await tester.pumpAndSettle();

    // Account-1's reload reads the swap while it is still starting, and lands
    // after the start finished.
    final start = notifier.startIntent();
    await tester.pump();
    final accounts = container.read(accountProvider.notifier);
    await accounts.switchAccount('account-2');
    await tester.pumpAndSettle();
    sessionStore.delayedAccounts.add('account-1');
    await accounts.switchAccount('account-1');
    await tester.pump();
    store.release();
    await tester.pumpAndSettle();
    sessionStore.completeLoad('account-1');
    await start;
    await tester.pumpAndSettle();

    final shown = container
        .read(swapStateProvider)
        .intents
        .swapIntentById('0xlive-deposit');
    expect(shown?.startPending, isFalse, reason: 'its instructions show');
    // Leaving account-1 saves its screen over its storage.
    await accounts.switchAccount('account-2');
    await tester.pumpAndSettle();
    final saved = await sessionStore.loadRecords(accountUuid: 'account-1');
    expect(
      saved.single.startPending,
      isFalse,
      reason: 'a later launch would mark it failed',
    );
  });

  testWidgets('a private start whose save fails never starts its '
      'reservation', (tester) async {
    final reservations = _CountingReservations('u1incoming');
    final store = _HeldStartReservationStore()..release();
    final sessionStore = _FlakySaveSwapPersistenceStore();
    final container = await _pumpSwapScreen(
      tester,
      swapProvider: _FakeSwapProvider(zecDepositMemo: null),
      sessionStore: sessionStore,
      reservationStore: store,
      reserveSwapAddress: reservations.reserve,
    );
    final notifier = container.read(swapStateProvider.notifier);
    notifier.selectDirection(SwapDirection.externalToZec);
    notifier.updateAmount('25');
    notifier.updateDestination('0x52908400098527886e0f7030069857d2e4169ee7');
    await notifier.showReview();
    await tester.pumpAndSettle();

    // The save fails once, as when secure storage is briefly unavailable.
    sessionStore.failNextSaves = 1;
    expect(await notifier.startIntent(), isNull);
    await tester.pumpAndSettle();

    final state = container.read(swapStateProvider);
    expect(state.startSubmitting, isFalse, reason: 'another start can run');
    expect(state.statusError, isNotNull);
    expect(state.intents, isEmpty);
    expect(store.starts, 0, reason: 'the wallet start never ran');
    expect(await sessionStore.loadRecords(accountUuid: 'account-1'), isEmpty);
  });

  testWidgets('a private start keeps a status saved while the wallet started '
      'it', (tester) async {
    final reservations = _CountingReservations('u1incoming');
    final store = _HeldStartReservationStore();
    final sessionStore = _FakeSwapPersistenceStore();
    final container = await _pumpSwapScreen(
      tester,
      swapProvider: _FakeSwapProvider(zecDepositMemo: null),
      sessionStore: sessionStore,
      reservationStore: store,
      reserveSwapAddress: reservations.reserve,
    );
    final notifier = container.read(swapStateProvider.notifier);
    notifier.selectDirection(SwapDirection.externalToZec);
    notifier.updateAmount('25');
    notifier.updateDestination('0x52908400098527886e0f7030069857d2e4169ee7');
    await notifier.showReview();
    await tester.pumpAndSettle();

    final start = notifier.startIntent();
    await tester.pump();
    // A status refresh saves newer fields while the wallet start is held.
    final claimedAt = DateTime.utc(2030);
    await container
        .read(swapActivityTrackerProvider)
        .updateIntents(
          accountUuid: 'account-1',
          transform: (saved) => [
            for (final intent in saved)
              intent.copyWith(
                status: SwapIntentStatus.processing,
                depositClaimedAt: claimedAt,
              ),
          ],
        );
    store.release();
    expect(await start, isA<SwapStartedActivity>());
    await tester.pumpAndSettle();

    final saved = await sessionStore.loadRecords(accountUuid: 'account-1');
    expect(saved.single.status, SwapIntentStatus.processing);
    expect(saved.single.depositClaimedAt, claimedAt);
    expect(saved.single.startPending, isFalse);
  });

  group('a private swap whose wallet start is pending', () {
    /// Quotes an incoming private swap on the desktop screen and starts it,
    /// leaving the wallet start held by `store`.
    Future<(ProviderContainer, Future<SwapStartResult?>)> startHeld(
      WidgetTester tester,
      _HeldStartReservationStore store,
      _FakeSwapPersistenceStore sessionStore,
    ) async {
      final container = await _pumpSwapScreen(
        tester,
        swapProvider: _FakeSwapProvider(zecDepositMemo: null),
        sessionStore: sessionStore,
        reservationStore: store,
        reserveSwapAddress: _CountingReservations('u1incoming').reserve,
      );
      final notifier = container.read(swapStateProvider.notifier);
      notifier.selectDirection(SwapDirection.externalToZec);
      notifier.updateAmount('25');
      notifier.updateDestination('0x52908400098527886e0f7030069857d2e4169ee7');
      await notifier.showReview();
      await tester.pumpAndSettle();
      final start = notifier.startIntent();
      await tester.pump();
      return (container, start);
    }

    /// Opens the swap's Activity row and detail, checking that neither shows
    /// a way to fund it.
    Future<void> expectNoInstructions(WidgetTester tester) async {
      await _openActivitySurface(tester);
      expect(find.text(testL10n.swapStartPending), findsWidgets);
      await _openActivityDetail(tester, '0xlive-deposit');
      expect(
        find.byKey(const ValueKey('swap_activity_start_pending')),
        findsOneWidget,
      );
      expect(find.byType(SwapDepositTokensPageContent), findsNothing);
    }

    testWidgets('shows no deposit instructions, then a refusal removes it', (
      tester,
    ) async {
      final store = _HeldStartReservationStore(
        refusal: const ReceiveError(
          message: 'This swap address is no longer available.',
          kind: ReceiveErrorKind.stale,
        ),
      );
      final sessionStore = _FakeSwapPersistenceStore();
      final (container, start) = await startHeld(tester, store, sessionStore);
      final saved = await sessionStore.loadRecords(accountUuid: 'account-1');
      expect(saved.single.startPending, isTrue);
      await expectNoInstructions(tester);

      store.release();
      expect(await start, isNull);
      await tester.pumpAndSettle();
      expect(find.byType(SwapDepositTokensPageContent), findsNothing);
      expect(container.read(swapStateProvider).intents, isEmpty);
      expect(await sessionStore.loadRecords(accountUuid: 'account-1'), isEmpty);
    });

    testWidgets('shows its deposit instructions once the start succeeds', (
      tester,
    ) async {
      final store = _HeldStartReservationStore();
      final sessionStore = _FakeSwapPersistenceStore();
      final (_, start) = await startHeld(tester, store, sessionStore);
      await expectNoInstructions(tester);

      store.release();
      expect(await start, isA<SwapStartedActivity>());
      await tester.pumpAndSettle();
      await _openActivityDetail(tester, '0xlive-deposit');
      expect(find.byType(SwapDepositTokensPageContent), findsOneWidget);
      final saved = await sessionStore.loadRecords(accountUuid: 'account-1');
      expect(saved.single.startPending, isFalse);
    });

    testWidgets('shows no deposit instructions until the started swap is '
        'saved', (tester) async {
      final store = _HeldStartReservationStore();
      final sessionStore = _FlakySaveSwapPersistenceStore();
      final (container, start) = await startHeld(tester, store, sessionStore);
      // The app could exit while this save is pending. A later launch then
      // finds the swap starting and marks it failed, which only fails a swap
      // the user was never shown a way to fund.
      final save = sessionStore.holdSaves = Completer<void>();
      store.release();
      await tester.pumpAndSettle();
      final shown = container.read(swapStateProvider).intents.single;
      expect(shown.startPending, isTrue);
      await expectNoInstructions(tester);

      save.complete();
      expect(await start, isA<SwapStartedActivity>());
      final saved = await sessionStore.loadRecords(accountUuid: 'account-1');
      expect(saved.single.startPending, isFalse);
    });

    testWidgets('a failed save of the started swap shows the start failure, '
        'not its deposit instructions', (tester) async {
      final store = _HeldStartReservationStore();
      final sessionStore = _FlakySaveSwapPersistenceStore();
      final (container, start) = await startHeld(tester, store, sessionStore);
      sessionStore.failSaves = true;
      store.release();
      expect(await start, isNull);
      await tester.pumpAndSettle();

      final state = container.read(swapStateProvider);
      expect(state.statusError, isNotNull);
      expect(state.intents, isEmpty);
      expect(find.byType(SwapDepositTokensPageContent), findsNothing);
      // Removing it failed too, so storage keeps it starting, and Home and
      // Activity read it so.
      final saved = await sessionStore.loadRecords(accountUuid: 'account-1');
      final read = container
          .read(swapActivityTrackerProvider)
          .recordsWithFinishedStarts('account-1', saved);
      expect(read.single.startPending, isTrue);
    });
  });

  testWidgets('a private swap left starting by an earlier launch is marked '
      'failed and never shows its instructions', (tester) async {
    final leftStarting =
        _persistedExternalToZecIntent(
          id: 'left-starting',
          stagingAddress: 'u1left',
        ).copyWith(
          accountUuid: 'account-1',
          privateAddress: true,
          startPending: true,
          createdAt: DateTime.utc(2020),
        );
    final sessionStore = _FakeSwapPersistenceStore(
      initialIntents: [leftStarting],
    );
    await _pumpSwapScreen(
      tester,
      swapProvider: _FakeSwapProvider(zecDepositMemo: null),
      sessionStore: sessionStore,
    );

    final saved = await sessionStore.loadRecords(accountUuid: 'account-1');
    expect(saved.single.status, SwapIntentStatus.failed);
    expect(saved.single.startPending, isTrue, reason: 'still hidden');
    await _openActivitySurface(tester);
    await _openActivityDetail(tester, 'left-starting');
    expect(find.text(testL10n.swapNoticeStartNotFinished), findsOneWidget);
    // A warning, not the sync icon of a swap still starting.
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('swap_activity_start_pending')),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is AppIcon && widget.name == AppIcons.warningCircle,
        ),
      ),
      findsOneWidget,
    );
    expect(find.byType(SwapDepositTokensPageContent), findsNothing);
  });

  testWidgets('a start refused while its address is rechecked asks to wait', (
    tester,
  ) async {
    final reservations = _CountingReservations('u1incoming');
    final sessionStore = _FakeSwapPersistenceStore();
    final container = await _pumpSwapScreen(
      tester,
      swapProvider: _FakeSwapProvider(zecDepositMemo: null),
      sessionStore: sessionStore,
      reservationStore: _HistoryPendingStartStore(),
      reserveSwapAddress: reservations.reserve,
    );
    final sync = container.read(syncProvider.notifier) as _FakeSwapSyncNotifier;
    final notifier = container.read(swapStateProvider.notifier);
    notifier.selectDirection(SwapDirection.externalToZec);
    notifier.updateAmount('25');
    notifier.updateDestination('0x52908400098527886e0f7030069857d2e4169ee7');
    await notifier.showReview();
    await tester.pumpAndSettle();
    expect(await notifier.startIntent(), isNull);
    await tester.pumpAndSettle();

    expect(
      container.read(swapStateProvider).statusError?.text(testL10n),
      testL10n.swapNoticePrivateReceiveAddressPreparing,
    );
    // The swap saved before the wallet start is removed, as if never started.
    expect(container.read(swapStateProvider).intents, isEmpty);
    expect(await sessionStore.loadRecords(accountUuid: 'account-1'), isEmpty);
    expect(sync.swapRecoveryContinues, greaterThan(0));
    // The next quote prepares an address again instead of reusing this one.
    await notifier.showReview();
    await tester.pumpAndSettle();
    expect(reservations.count, 2);
  });

  testWidgets('a start refused because its address went stale asks for a '
      'new quote', (tester) async {
    final reservations = _CountingReservations('u1incoming');
    final sessionStore = _FakeSwapPersistenceStore();
    final container = await _pumpSwapScreen(
      tester,
      swapProvider: _FakeSwapProvider(zecDepositMemo: null),
      sessionStore: sessionStore,
      reservationStore: _HeldStartReservationStore(
        refusal: const ReceiveError(
          message:
              'This swap address is no longer available. Request a new quote.',
          kind: ReceiveErrorKind.stale,
        ),
      )..release(),
      reserveSwapAddress: reservations.reserve,
    );
    final notifier = container.read(swapStateProvider.notifier);
    notifier.selectDirection(SwapDirection.externalToZec);
    notifier.updateAmount('25');
    notifier.updateDestination('0x52908400098527886e0f7030069857d2e4169ee7');
    await notifier.showReview();
    await tester.pumpAndSettle();
    expect(await notifier.startIntent(), isNull);
    await tester.pumpAndSettle();

    expect(
      container.read(swapStateProvider).statusError?.text(testL10n),
      testL10n.swapNoticePrivateReceiveAddressStale,
    );
    expect(container.read(swapStateProvider).intents, isEmpty);
    expect(await sessionStore.loadRecords(accountUuid: 'account-1'), isEmpty);
    // The next quote prepares a new address.
    await notifier.showReview();
    await tester.pumpAndSettle();
    expect(reservations.count, 2);
  });

  testWidgets('toggling NEAR swap privacy drops the cached review address', (
    tester,
  ) async {
    late ProviderContainer container;
    var swapReservations = 0;
    var ordinaryReservations = 0;
    Completer<void>? ordinaryGate;
    container = await _pumpSwapScreen(
      tester,
      swapProvider: _FakeSwapProvider(zecDepositMemo: null),
      nearSwapPrivacy: _FakeNearSwapPrivacyNotifier.new,
      // As in production, only NEAR swap privacy gives a swap address.
      reserveSwapAddress: ({required accountUuid, required direction}) async {
        if (container.read(nearSwapPrivacyProvider) != true) return null;
        swapReservations++;
        // The wallet resumes the incoming draft for each quote.
        return SwapZecStagingAddress(
          address: 'u1swap1',
          reservationIndex: BigInt.one,
        );
      },
      loadShieldedAddress: ({required accountUuid}) async {
        await ordinaryGate?.future;
        ordinaryReservations++;
        return 'u1ordinary$ordinaryReservations';
      },
    );
    final notifier = container.read(swapStateProvider.notifier);
    notifier.selectDirection(SwapDirection.externalToZec);
    notifier.updateDestination('0x52908400098527886e0f7030069857d2e4169ee7');
    Future<String?> reviewedRecipient(String amount) async {
      notifier.updateAmount(amount);
      await notifier.showReview();
      await tester.pumpAndSettle();
      return container
          .read(swapStateProvider)
          .reviewAddressPlan
          ?.oneClickRecipient;
    }

    // Only a reserved swap address is reused across quotes.
    expect(await reviewedRecipient('25'), 'u1ordinary1');
    expect(await reviewedRecipient('26'), 'u1ordinary2');
    await container.read(nearSwapPrivacyProvider.notifier).set(true);
    expect(await reviewedRecipient('27'), 'u1swap1');
    expect(await reviewedRecipient('28'), 'u1swap1');
    await container.read(nearSwapPrivacyProvider.notifier).set(false);
    expect(await reviewedRecipient('29'), 'u1ordinary3');
    expect(swapReservations, 2);
    expect(ordinaryReservations, 3);

    // A change while a quote is in flight discards it, rather than showing a review
    // for the other kind of address.
    ordinaryGate = Completer<void>();
    notifier.updateAmount('30');
    final inFlight = notifier.showReview();
    await tester.pump();
    await container.read(nearSwapPrivacyProvider.notifier).set(true);
    ordinaryGate.complete();
    await inFlight;
    await tester.pumpAndSettle();
    expect(container.read(swapStateProvider).reviewVisible, isFalse);
    expect(container.read(swapStateProvider).reviewAddressPlan, isNull);
  });

  for (final choice in [false, true]) {
    testWidgets(
      'an unreadable NEAR swap privacy setting blocks quotes until it is '
      'chosen ${choice ? 'on' : 'off'}',
      (tester) async {
        late ProviderContainer container;
        var swapReservations = 0;
        var ordinaryReservations = 0;
        container = await _pumpSwapScreen(
          tester,
          swapProvider: _FakeSwapProvider(zecDepositMemo: null),
          nearSwapPrivacy: _UnknownNearSwapPrivacyNotifier.new,
          reserveSwapAddress:
              ({required accountUuid, required direction}) async {
                if (container.read(nearSwapPrivacyProvider) != true) {
                  return null;
                }
                swapReservations++;
                return SwapZecStagingAddress(
                  address: 'u1swap1',
                  reservationIndex: BigInt.one,
                );
              },
          loadShieldedAddress: ({required accountUuid}) async {
            ordinaryReservations++;
            return 'u1ordinary1';
          },
        );
        final notifier = container.read(swapStateProvider.notifier);
        notifier.selectDirection(SwapDirection.externalToZec);
        notifier.updateDestination(
          '0x52908400098527886e0f7030069857d2e4169ee7',
        );
        notifier.updateAmount('25');
        await notifier.showReview();
        await tester.pumpAndSettle();
        expect(
          container.read(swapStateProvider).quoteError?.text(testL10n),
          testL10n.swapNoticeNearSwapPrivacyUnknown,
        );
        expect(swapReservations + ordinaryReservations, 0);

        await container.read(nearSwapPrivacyProvider.notifier).set(choice);
        await notifier.showReview();
        await tester.pumpAndSettle();
        final state = container.read(swapStateProvider);
        expect(state.quoteError, isNull);
        expect(
          state.reviewAddressPlan?.oneClickRecipient,
          choice ? 'u1swap1' : 'u1ordinary1',
        );
      },
    );
  }

  testWidgets(
    'turning NEAR swap privacy off keeps a quote for a reserved address',
    (tester) async {
      late ProviderContainer container;
      var swapReservations = 0;
      var ordinaryReservations = 0;
      Completer<void>? swapGate;
      container = await _pumpSwapScreen(
        tester,
        swapProvider: _FakeSwapProvider(zecDepositMemo: null),
        nearSwapPrivacy: _FakeNearSwapPrivacyNotifier.new,
        reserveSwapAddress: ({required accountUuid, required direction}) async {
          if (container.read(nearSwapPrivacyProvider) != true) return null;
          swapReservations++;
          final address = SwapZecStagingAddress(
            address: 'u1swap$swapReservations',
            reservationIndex: BigInt.from(swapReservations),
          );
          await swapGate?.future;
          return address;
        },
        loadShieldedAddress: ({required accountUuid}) async {
          ordinaryReservations++;
          return 'u1ordinary$ordinaryReservations';
        },
      );
      final notifier = container.read(swapStateProvider.notifier);
      notifier.selectDirection(SwapDirection.externalToZec);
      notifier.updateDestination('0x52908400098527886e0f7030069857d2e4169ee7');
      await container.read(nearSwapPrivacyProvider.notifier).set(true);

      // The address is reserved while the setting is on, then the setting
      // turns off before the quote finishes.
      swapGate = Completer<void>();
      notifier.updateAmount('25');
      final inFlight = notifier.showReview();
      await tester.pump();
      expect(swapReservations, 1);
      await container.read(nearSwapPrivacyProvider.notifier).set(false);
      swapGate.complete();
      await inFlight;
      await tester.pumpAndSettle();
      final state = container.read(swapStateProvider);
      expect(state.reviewVisible, isTrue);
      expect(state.reviewAddressPlan?.oneClickRecipient, 'u1swap1');

      // A new quote gets an ordinary address.
      notifier.updateAmount('26');
      await notifier.showReview();
      await tester.pumpAndSettle();
      expect(
        container.read(swapStateProvider).reviewAddressPlan?.oneClickRecipient,
        'u1ordinary1',
      );
      expect(swapReservations, 1);
    },
  );

  testWidgets('pay quote failure uses payment-specific copy', (tester) async {
    await _setDesktopViewport(tester);

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(initialLocation: '/pay', routes: [_payRoute()]),
        swapProvider: _LowAmountQuoteSwapProvider(),
        seedSwapActivityFixtures: false,
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('pay_amount_input')),
      '25',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('pay_amount_continue_button')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('pay_recipient_search_field')),
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('pay_select_recipient_button')));
    await tester.pumpAndSettle();

    expect(
      find.text('Amount is too low for this payment.\nTry a larger amount.'),
      findsOneWidget,
    );
    expect(find.textContaining('this swap'), findsNothing);
  });

  testWidgets('start failure stays on review and shows an inline error', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _FailingStartSwapProvider();

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '1.5',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('swap_start_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_start_button')));
    await tester.pumpAndSettle();

    expect(swapProvider.startedQuotes, hasLength(1));
    expect(find.byKey(const ValueKey('swap_review_panel')), findsOneWidget);
    expect(find.textContaining('Swap could not be started.'), findsOneWidget);
    expect(find.byKey(const ValueKey('swap_queue_title')), findsNothing);
  });

  testWidgets('swap composer supports receiving ZEC from an external asset', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async => null,
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
    });

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('swap_direction_externalToZec')),
    );
    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '140.35',
    );
    await _enterDestinationText(
      tester,
      '0x8617e340b3d01fa5f11f306f4090fd50e238070d',
    );
    await tester.pumpAndSettle();

    expect(find.text('Ethereum refund'), findsNothing);
    expect(find.byKey(const ValueKey('swap_address_summary')), findsOneWidget);
    expect(
      find.text(truncatedAddress('0x8617e340b3d01fa5f11f306f4090fd50e238070d')),
      findsWidgets,
    );
    expect(find.text('ZEC delivery'), findsNothing);
    expect(find.text('u1wallet-refund-placeholder'), findsNothing);
    expect(find.text('USDC source deposit'), findsNothing);
    expect(find.text('ZEC staging'), findsNothing);
    expect(
      find.byKey(const ValueKey('swap_settlement_shielding_note')),
      findsNothing,
    );
    expect(_fieldText(tester, 'swap_receive_amount_field'), '2.0000');
    expect(find.text('1 ZEC = 70.17 USDC'), findsOneWidget);
    expect(find.text('USDC -> ZEC'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();

    expect(find.text('Review swap'), findsOneWidget);
    expect(find.text('Slippage tolerance'), findsOneWidget);
    expect(find.text('Swap fee'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('swap_review_deposit_qr_panel')),
      findsNothing,
    );
    expect(find.text('ZEC delivery'), findsNothing);
    expect(find.text('Approval locks deposit instructions'), findsNothing);
    expect(
      find.byKey(const ValueKey('swap_review_details_toggle')),
      findsNothing,
    );

    await tester.ensureVisible(find.byKey(const ValueKey('swap_start_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_start_button')));
    await tester.pumpAndSettle();

    expect(find.text('Deposit tokens'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('swap_activity_deposit_qr_panel')),
      findsOneWidget,
    );
    await tester.tap(find.bySemanticsLabel('Back to Swap'));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('swap_compact_ticket')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('swap_review_cancel_button')),
      findsNothing,
    );
    expect(_fieldText(tester, 'swap_amount_field'), isEmpty);
    expect(_destinationSummaryText(tester), isEmpty);
  });

  testWidgets('review quote blocks when wallet UA cannot be loaded', (
    tester,
  ) async {
    await _setViewport(tester, const Size(1180, 720));
    final swapProvider = _FakeSwapProvider();

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
        loadShieldedAddress: ({required accountUuid}) async {
          throw Exception('shielded address unavailable');
        },
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '1.5',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();

    expect(swapProvider.requests, isEmpty);
    expect(
      find.byKey(const ValueKey('swap_review_cancel_button')),
      findsNothing,
    );
    expect(
      find.textContaining('Could not prepare a fresh wallet receive address.'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('review quote uses Orchard-only UA as ZEC recipient', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _FakeSwapProvider();

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('swap_direction_externalToZec')),
    );
    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '140.35',
    );
    await _enterDestinationText(
      tester,
      '0x8617e340b3d01fa5f11f306f4090fd50e238070d',
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();

    expect(swapProvider.requests, hasLength(1));
    expect(swapProvider.requests.single.direction, SwapDirection.externalToZec);
    expect(swapProvider.requests.single.mode, SwapQuoteMode.flexInput);
    expect(
      swapProvider.requests.single.destination,
      'u1actualshieldedrecipient',
    );
    expect(
      swapProvider.requests.single.refundAddress,
      '0x8617e340b3d01fa5f11f306f4090fd50e238070d',
    );
    expect(find.text('Review swap'), findsOneWidget);
    expect(
      find.textContaining('ZEC arrives at your shielded address'),
      findsNothing,
    );
  });

  testWidgets('hardware review quote rotates shielded ZEC recipient', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _FakeSwapProvider();

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        bootstrap: _hardwareBootstrap,
        swapProvider: swapProvider,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('swap_direction_externalToZec')),
    );
    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '140.35',
    );
    await _enterDestinationText(
      tester,
      '0x8617e340b3d01fa5f11f306f4090fd50e238070d',
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();

    expect(swapProvider.requests, hasLength(1));
    expect(swapProvider.requests.single.direction, SwapDirection.externalToZec);
    expect(swapProvider.requests.single.mode, SwapQuoteMode.flexInput);
    expect(
      swapProvider.requests.single.destination,
      'u1actualshieldedrecipient',
    );
    expect(
      swapProvider.requests.single.destination,
      isNot(_hardwareBootstrap.initialAccountState.activeAddress),
    );
    expect(
      swapProvider.requests.single.refundAddress,
      '0x8617e340b3d01fa5f11f306f4090fd50e238070d',
    );
  });

  testWidgets('started swap can refresh status from provider', (tester) async {
    await _setDesktopViewport(tester);
    final swapProvider = _FakeSwapProvider();

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '1.5',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('swap_start_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_start_button')));
    await tester.pumpAndSettle();

    expect(swapProvider.startedQuotes, hasLength(1));
    await _openSwapStatusDetails(tester);
    expect(find.text('t1live-deposit'), findsWidgets);
    expect(find.text('Technical details'), findsNothing);

    expect(swapProvider.statusRequests, isNotEmpty);
    expect(swapProvider.statusRequests.last.depositAddress, 't1live-deposit');
    expect(swapProvider.statusRequests.last.depositMemo, 'memo-live');
    expect(
      find.byKey(const ValueKey('swap_support_bundle_panel')),
      findsNothing,
    );
  });

  testWidgets('started swap routes to status page when deposit is claimed', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _FakeSwapProvider();

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('swap_direction_externalToZec')),
    );
    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '140.35',
    );
    await _enterDestinationText(
      tester,
      '0x8617e340b3d01fa5f11f306f4090fd50e238070d',
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('swap_start_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_start_button')));
    await tester.pumpAndSettle();

    expect(find.text('Deposit tokens'), findsOneWidget);
    expect(find.text('0xlive-deposit'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('swap_deposit_check_warning')),
      findsNothing,
    );

    await tester.tap(find.byKey(const ValueKey('swap_deposit_confirm_button')));
    await tester.pumpAndSettle();

    // Tapping "I've deposited" immediately routes to the status page and
    // requests a status check without waiting for the next polling interval.
    expect(swapProvider.statusRequests, isNotEmpty);
    expect(swapProvider.submittedDeposits, isEmpty);
    expect(
      find.byKey(const ValueKey('swap_deposit_confirm_button')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('swap_status_page_content')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('swap_deposit_check_warning')),
      findsNothing,
    );
  });

  testWidgets(
    'external deposit claim immediately routes to status page without warning',
    (tester) async {
      await _setDesktopViewport(tester);
      final swapProvider = _PendingExternalDepositSwapProvider();

      await tester.pumpWidget(
        _routerHarness(
          GoRouter(
            initialLocation: '/swap',
            routes: [_swapRoute(), _swapActivityRoute()],
          ),
          swapProvider: swapProvider,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('swap_direction_externalToZec')),
      );
      await tester.enterText(
        find.byKey(const ValueKey('swap_amount_field')),
        '140.35',
      );
      await _enterDestinationText(
        tester,
        '0x8617e340b3d01fa5f11f306f4090fd50e238070d',
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('swap_review_button')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('swap_start_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('swap_start_button')));
      await tester.pumpAndSettle();

      // Deposit page is shown before pressing.
      expect(find.text('Deposit tokens'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('swap_deposit_confirm_button')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('swap_deposit_check_warning')),
        findsNothing,
      );

      await tester.tap(
        find.byKey(const ValueKey('swap_deposit_confirm_button')),
      );
      await tester.pumpAndSettle();

      // After tapping, deposit page is gone and status page is shown.
      expect(
        find.byKey(const ValueKey('swap_deposit_confirm_button')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('swap_status_page_content')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('swap_deposit_check_warning')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'activity shows direction-specific external deposit instructions',
    (tester) async {
      await _setDesktopViewport(tester);
      final sessionStore = _FakeSwapPersistenceStore();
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

      await tester.pumpWidget(
        _routerHarness(
          GoRouter(
            initialLocation: '/swap',
            routes: [_swapRoute(), _swapActivityRoute()],
          ),
          sessionStore: sessionStore,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('swap_direction_externalToZec')),
      );
      await tester.enterText(
        find.byKey(const ValueKey('swap_amount_field')),
        '140.35',
      );
      await _enterDestinationText(
        tester,
        '0x8617e340b3d01fa5f11f306f4090fd50e238070d',
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('swap_review_button')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Confirm swap'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm swap'));
      await tester.pumpAndSettle();

      expect(find.text('Deposit tokens'), findsOneWidget);
      expect(find.text('0xlive-deposit'), findsOneWidget);
      expect(find.text('Make spendable'), findsNothing);
      expect(
        find.byKey(const ValueKey('swap_activity_deposit_qr_panel')),
        findsOneWidget,
      );
      // The redesigned detail pages drop the NEAR Intents attribution.
      expect(
        find.byKey(const ValueKey('swap_near_intents_attribution')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('swap_copy_deposit_address')),
        findsOneWidget,
      );
      expect(find.text('Memo'), findsOneWidget);
      expect(find.text('memo-live'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('swap_copy_deposit_memo')),
        findsOneWidget,
      );
      final copyDepositAddress = find.byKey(
        const ValueKey('swap_copy_deposit_address'),
      );
      final copyCursor = tester.widget<MouseRegion>(
        find
            .ancestor(
              of: copyDepositAddress,
              matching: find.byType(MouseRegion),
            )
            .first,
      );
      expect(copyCursor.cursor, SystemMouseCursors.click);
      final copyIcon = tester.widget<AppIcon>(
        find.descendant(
          of: copyDepositAddress,
          matching: find.byWidgetPredicate(
            (widget) => widget is AppIcon && widget.name == AppIcons.copy,
          ),
        ),
      );
      expect(copyIcon.size, AppIconSize.medium);
      expect(
        tester.getSize(find.byKey(const ValueKey('swap_deposit_qr_logo'))),
        const Size(34, 34),
      );
      final qrLogo = find.byKey(const ValueKey('swap_deposit_qr_logo'));
      final qrNetworkTooltip = tester.widget<Tooltip>(
        find.ancestor(of: qrLogo, matching: find.byType(Tooltip)).first,
      );
      expect(qrNetworkTooltip.message, SwapAsset.usdc.chainLabel);
      final qrNetworkImage = tester.widget<Image>(
        find.descendant(of: qrLogo, matching: find.byType(Image)),
      );
      expect(
        (qrNetworkImage.image as AssetImage).assetName,
        SwapAsset.usdc.chainIconAsset,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('swap_deposit_tokens_qr_code')),
          matching: find.byType(SwapAssetIcon),
        ),
        findsNothing,
      );
      await tester.ensureVisible(copyDepositAddress);
      await tester.pumpAndSettle();
      await tester.tap(copyDepositAddress);
      await tester.pumpAndSettle();
      expect(clipboardWrites.last, '0xlive-deposit');
      expect(find.text('Address copied'), findsOneWidget);
      final copyDepositMemo = find.byKey(
        const ValueKey('swap_copy_deposit_memo'),
      );
      await tester.ensureVisible(copyDepositMemo);
      await tester.pumpAndSettle();
      await tester.tap(copyDepositMemo);
      await tester.pumpAndSettle();
      expect(clipboardWrites.last, 'memo-live');
      expect(find.text('Memo copied'), findsOneWidget);
      expect(find.text('Receive address'), findsNothing);
      expect(
        find.byKey(const ValueKey('swap_copy_receive_address')),
        findsNothing,
      );
      expect(find.text('u1actualshieldedrecipient'), findsNothing);
      expect(
        find.byKey(const ValueKey('swap_open_receive_staging_button')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('swap_deposit_tx_hash_disclosure')),
        findsNothing,
      );
      expect(find.text('Add tx hash'), findsNothing);
      expect(
        find.textContaining(
          'Add the deposit transaction hash to speed up status checks.',
        ),
        findsNothing,
      );
      expect(find.text('Live submit disabled'), findsNothing);
      expect(sessionStore.savedIntents, hasLength(1));
      expect(sessionStore.savedIntents.single.id, '0xlive-deposit');
      expect(sessionStore.savedIntents.single.depositAddress, '0xlive-deposit');
      expect(sessionStore.savedIntents.single.depositMemo, 'memo-live');
      expect(sessionStore.savedIntents.single.providerQuoteId, 'quote-live');
      expect(
        sessionStore.savedIntents.single.oneClickRecipient,
        'u1actualshieldedrecipient',
      );
      expect(
        sessionStore.savedIntents.single.oneClickRefundTo,
        '0x8617e340b3d01fa5f11f306f4090fd50e238070d',
      );
    },
  );

  testWidgets('starting a ZEC swap sends and submits the deposit tx', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _FakeSwapProvider();
    final depositSender = _FakeSwapDepositSender();
    final sessionStore = _FakeSwapPersistenceStore();

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
        depositSender: depositSender,
        sessionStore: sessionStore,
        addressBookRepository: _FakeAddressBookRepository([
          _addressBookContact(
            id: 'first',
            label: 'First',
            network: AddressBookNetwork.ethereum,
            address: '0x52908400098527886e0f7030069857d2e4169ee7',
          ),
          _addressBookContact(
            id: 'second',
            label: 'Second',
            network: AddressBookNetwork.ethereum,
            address: '0x52908400098527886e0f7030069857d2e4169ee7',
          ),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '1.5',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(SwapScreen)),
      listen: false,
    );
    container
        .read(swapStateProvider.notifier)
        .selectDestinationContact(
          address: '0x52908400098527886e0f7030069857d2e4169ee7',
          contactId: 'second',
        );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('swap_start_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_start_button')));
    await tester.pumpAndSettle();

    expect(depositSender.requests, hasLength(1));
    expect(depositSender.requests.single.accountUuid, 'account-1');
    expect(depositSender.requests.single.depositAddress, 't1live-deposit');
    expect(depositSender.requests.single.sellAmountText, '1.5000 ZEC');
    expect(
      depositSender.requests.single.sellAmountBaseUnits,
      BigInt.from(150000000),
    );
    expect(swapProvider.submittedDeposits, hasLength(1));
    expect(swapProvider.submittedDeposits.single.txHash, 'zec-auto-txid');
    expect(
      swapProvider.submittedDeposits.single.depositAddress,
      't1live-deposit',
    );
    expect(swapProvider.submittedDeposits.single.depositMemo, 'memo-live');
    expect(sessionStore.savedIntents, hasLength(1));
    expect(sessionStore.savedIntents.single.id, 't1live-deposit');
    expect(sessionStore.savedIntents.single.depositAddress, 't1live-deposit');
    expect(sessionStore.savedIntents.single.accountUuid, 'account-1');
    expect(sessionStore.savedIntents.single.depositMemo, 'memo-live');
    expect(sessionStore.savedIntents.single.depositTxHash, 'zec-auto-txid');
    expect(sessionStore.savedIntents.single.providerQuoteId, 'quote-live');
    expect(
      sessionStore.savedIntents.single.direction,
      SwapDirection.zecToExternal,
    );
    expect(
      sessionStore.savedIntents.single.oneClickRecipient,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    expect(
      sessionStore.savedIntents.single.oneClickRefundTo,
      'u1actualshieldedrecipient',
    );
    expect(sessionStore.savedIntents.single.userExternalContactId, 'second');
    await _openSwapStatusDetails(tester, expand: true);
    expect(find.text('USDC recipient'), findsOneWidget);
    expect(find.text('Second'), findsOneWidget);
    expect(find.text('First'), findsNothing);
    expect(find.text(truncatedAddress(_reviewDestination)), findsOneWidget);
    expect(find.text('t1live-deposit'), findsWidgets);
    expect(find.text('ZEC deposit tx hash'), findsNothing);
    expect(find.text('Submit ZEC deposit'), findsNothing);
    expect(find.text('zec-auto-txid'), findsWidgets);
  });

  testWidgets(
    'pending ZEC deposit broadcast is checkpointed without provider submit',
    (tester) async {
      await _setDesktopViewport(tester);
      final swapProvider = _FakeSwapProvider();
      final depositSender = _FakeSwapDepositSender(
        broadcastStatus: SwapDepositBroadcastStatus.pendingBroadcast,
        broadcastMessage: 'Broadcast could not start after local creation',
      );
      final sessionStore = _FakeSwapPersistenceStore();

      await tester.pumpWidget(
        _routerHarness(
          GoRouter(
            initialLocation: '/swap',
            routes: [_swapRoute(), _swapActivityRoute()],
          ),
          swapProvider: swapProvider,
          depositSender: depositSender,
          sessionStore: sessionStore,
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('swap_amount_field')),
        '1.5',
      );
      await _enterDestinationText(
        tester,
        '0x52908400098527886e0f7030069857d2e4169ee7',
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('swap_review_button')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('swap_start_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('swap_start_button')));
      await tester.pumpAndSettle();

      expect(depositSender.requests, hasLength(1));
      expect(swapProvider.submittedDeposits, isEmpty);
      expect(sessionStore.savedIntents, hasLength(1));
      expect(sessionStore.savedIntents.single.depositTxHash, 'zec-auto-txid');
      expect(
        sessionStore.savedIntents.single.broadcastNotice,
        const SwapLiteralMessage(
          'Broadcast could not start after local creation',
        ),
      );
      await _openSwapStatusDetails(tester, expand: true);
      expect(find.text('zec-auto-txid'), findsWidgets);
      expect(
        find.text('Broadcast could not start after local creation'),
        findsWidgets,
      );
    },
  );

  testWidgets(
    'a deposit broadcast with notices stores them and shows the English Rust wrote',
    (tester) async {
      await _setDesktopViewport(tester);
      const english =
          'Broadcast failed after 0/1 txs sent (). Error: transport error';
      final swapProvider = _FakeSwapProvider();
      final depositSender = _FakeSwapDepositSender(
        broadcastStatus: SwapDepositBroadcastStatus.pendingBroadcast,
        broadcastMessage: english,
        broadcastNotices: const [
          rust_sync.BroadcastNotice(
            kind: 'broadcast_failed',
            index: 0,
            total: 1,
            txid: '',
            detail: 'transport error',
          ),
        ],
      );
      final sessionStore = _FakeSwapPersistenceStore();

      await tester.pumpWidget(
        _routerHarness(
          GoRouter(
            initialLocation: '/swap',
            routes: [_swapRoute(), _swapActivityRoute()],
          ),
          swapProvider: swapProvider,
          depositSender: depositSender,
          sessionStore: sessionStore,
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('swap_amount_field')),
        '1.5',
      );
      await _enterDestinationText(
        tester,
        '0x52908400098527886e0f7030069857d2e4169ee7',
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('swap_review_button')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('swap_start_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('swap_start_button')));
      await tester.pumpAndSettle();

      final saved = sessionStore.savedIntents.single.broadcastNotice;
      expect(saved, isA<SwapBroadcastMessage>());
      expect(saved!.text(testL10n), english);
      await _openSwapStatusDetails(tester, expand: true);
      expect(find.text(english), findsWidgets);
    },
  );

  testWidgets('pending ZEC deposit broadcast switches to a fallback endpoint', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _FakeSwapProvider();
    final depositSender = _FakeSwapDepositSender(
      broadcastStatus: SwapDepositBroadcastStatus.pendingBroadcast,
      broadcastMessage: 'gRPC connect failed: connection refused',
    );
    final sessionStore = _FakeSwapPersistenceStore();
    final primary = _fixedRpcEndpoint();
    final fallback = fallbackRpcEndpointCandidatesFor(primary).first;

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
        depositSender: depositSender,
        sessionStore: sessionStore,
        failoverChainNameGetter: (url) async => 'main',
        failoverHeightGetter: (url, _) async =>
            url == fallback.normalizedLightwalletdUrl
            ? BigInt.from(100)
            : BigInt.from(100),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '1.5',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(SwapScreen)),
    );

    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('swap_start_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_start_button')));
    await tester.pumpAndSettle();

    final failoverState = container.read(rpcEndpointFailoverProvider);
    expect(depositSender.requests, hasLength(1));
    expect(failoverState.isUsingFallback, isTrue);
    expect(
      failoverState.current.normalizedLightwalletdUrl,
      fallback.normalizedLightwalletdUrl,
    );
    final syncNotifier =
        container.read(syncProvider.notifier) as _FakeSwapSyncNotifier;
    expect(syncNotifier.restartCount, 1);
  });

  testWidgets('ZEC swap opens activity before deposit broadcast finishes', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _AwaitingSubmitSwapProvider();
    final depositSender = _DelayedSwapDepositSender();
    final sessionStore = _FakeSwapPersistenceStore();

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
        depositSender: depositSender,
        sessionStore: sessionStore,
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '1.5',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('swap_start_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_start_button')));
    await tester.pump();
    await tester.pump();

    expect(find.byKey(const ValueKey('swap_review_panel')), findsNothing);
    expect(
      find.byKey(const ValueKey('swap_activity_detail_page')),
      findsOneWidget,
    );
    expect(depositSender.requests, hasLength(1));
    expect(swapProvider.submittedDeposits, isEmpty);
    expect(sessionStore.savedIntents, hasLength(1));
    expect(sessionStore.savedIntents.single.depositTxHash, isNull);

    depositSender.completeSend();
    await tester.pumpAndSettle();

    expect(swapProvider.submittedDeposits, hasLength(1));
    expect(sessionStore.savedIntents.last.depositTxHash, 'zec-auto-txid');
    await _openSwapStatusDetails(tester, expand: true);
    expect(find.text('zec-auto-txid'), findsWidgets);
  });

  testWidgets(
    'a final deposit status the wallet fails to record keeps the swap polled',
    (tester) async {
      await _setDesktopViewport(tester);
      final swapProvider = _TerminalDepositSwapProvider();
      final sessionStore = _FakeSwapPersistenceStore();
      var failures = 1;
      final recorded = <SwapIntentStatus>[];
      await tester.pumpWidget(
        _routerHarness(
          GoRouter(
            initialLocation: '/swap',
            routes: [_swapRoute(), _swapActivityRoute()],
          ),
          seedSwapActivityFixtures: false,
          swapProvider: swapProvider,
          sessionStore: sessionStore,
          reserveSwapAddress:
              ({required accountUuid, required direction}) async =>
                  SwapZecStagingAddress(
                    address: 'u1swap1',
                    refundIndex: BigInt.one,
                  ),
          onProviderSnapshot: (_, snapshot, _) async {
            if (failures-- > 0) throw StateError('database is locked');
            recorded.add(snapshot.status);
            return true;
          },
        ),
      );
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(SwapScreen)),
      );
      final notifier = container.read(swapStateProvider.notifier);
      notifier.selectDirection(SwapDirection.zecToExternal);
      notifier.updateDestination('0x52908400098527886e0f7030069857d2e4169ee7');
      notifier.updateAmount('1.5');
      await notifier.showReview();
      await tester.pumpAndSettle();
      await notifier.startIntent();
      await tester.pumpAndSettle();

      // The provider reported the swap refunded, but the wallet never recorded it.
      expect(swapProvider.submittedDeposits, hasLength(1));
      expect(recorded, isEmpty);
      final submitted = sessionStore.savedIntents.single;
      expect(submitted.privateAddress, isTrue);
      expect(submitted.depositTxHash, 'zec-auto-txid');
      expect(submitted.status.isTerminal, isFalse);

      await notifier.refreshOpenIntentStatuses();
      await tester.pumpAndSettle();

      expect(recorded, [SwapIntentStatus.refunded]);
      expect(
        sessionStore.savedIntents.single.status,
        SwapIntentStatus.refunded,
      );
    },
  );

  testWidgets('ZEC deposit tx hash is checkpointed when submit fails', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _FakeSwapProvider(
      submitDepositError: Exception('submit temporarily unavailable'),
    );
    final depositSender = _FakeSwapDepositSender();
    final sessionStore = _FakeSwapPersistenceStore();

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
        depositSender: depositSender,
        sessionStore: sessionStore,
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '1.5',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('swap_start_button')));
    await tester.pumpAndSettle();
    // The submit only speeds detection up, so its failure shows no error,
    // not even until the next status refresh clears it.
    final shownErrors = <SwapMessage>[];
    final errors =
        ProviderScope.containerOf(
          tester.element(find.byType(Scaffold).first),
          listen: false,
        ).listen(swapStateProvider.select((state) => state.statusError), (
          _,
          next,
        ) {
          if (next != null) shownErrors.add(next);
        });
    addTearDown(errors.close);
    await tester.tap(find.byKey(const ValueKey('swap_start_button')));
    await tester.pumpAndSettle();

    expect(depositSender.requests, hasLength(1));
    expect(swapProvider.submittedDeposits, hasLength(1));
    expect(sessionStore.savedIntents, hasLength(1));
    expect(sessionStore.savedIntents.single.depositTxHash, 'zec-auto-txid');
    expect(sessionStore.savedIntents.single.accountUuid, 'account-1');
    expect(shownErrors, isEmpty);
    await _openSwapStatusDetails(tester, expand: true);
    expect(find.text('zec-auto-txid'), findsWidgets);
    expect(find.textContaining('Could not send ZEC deposit'), findsNothing);
  });

  testWidgets('a deposit broadcast after an account switch saves no submit '
      'error', (tester) async {
    await _setDesktopViewport(tester);
    final swapProvider = _FakeSwapProvider(
      submitDepositError: Exception('submit temporarily unavailable'),
    );
    final depositSender = _DelayedSwapDepositSender();
    final sessionStore = _FakeSwapPersistenceStore();
    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        bootstrap: _twoAccountBootstrap,
        accountNotifier: () =>
            _FakeSwapAccountNotifier(_twoAccountBootstrap.initialAccountState),
        swapProvider: swapProvider,
        depositSender: depositSender,
        sessionStore: sessionStore,
        seedSwapActivityFixtures: false,
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '1.5',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('swap_start_button')));
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
      listen: false,
    );
    await tester.tap(find.byKey(const ValueKey('swap_start_button')));
    await tester.pump();
    expect(depositSender.requests, hasLength(1));

    // The broadcast lands after the user moved to account-2.
    await container.read(accountProvider.notifier).switchAccount('account-2');
    await tester.pump();
    depositSender.completeSend();
    await tester.pumpAndSettle();

    expect(swapProvider.submittedDeposits, hasLength(1));
    final saved = sessionStore.intentsFor('account-1').single;
    expect(saved.depositTxHash, 'zec-auto-txid');
    expect(saved.statusError, isNull);
  });

  testWidgets(
    'only a transaction hash the user enters reports a failed submit',
    (tester) async {
      await _setDesktopViewport(tester);
      final swapProvider = _FakeSwapProvider(
        submitDepositError: Exception('submit temporarily unavailable'),
      );

      await tester.pumpWidget(
        _routerHarness(
          GoRouter(
            initialLocation: '/swap',
            routes: [_swapRoute(), _swapActivityRoute()],
          ),
          swapProvider: swapProvider,
          depositSender: _FakeSwapDepositSender(),
          sessionStore: _FakeSwapPersistenceStore(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('swap_amount_field')),
        '1.5',
      );
      await _enterDestinationText(
        tester,
        '0x52908400098527886e0f7030069857d2e4169ee7',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('swap_review_button')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('swap_start_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('swap_start_button')));
      await tester.pumpAndSettle();

      final container = ProviderScope.containerOf(
        tester.element(find.byType(Scaffold).first),
        listen: false,
      );
      final notifier = container.read(swapStateProvider.notifier);
      final shownErrors = <SwapMessage>[];
      final errors = container.listen(
        swapStateProvider.select((state) => state.statusError),
        (_, next) {
          if (next != null) shownErrors.add(next);
        },
      );
      addTearDown(errors.close);
      final intent = container
          .read(swapStateProvider)
          .intents
          .firstWhere((intent) => intent.depositTxHash == 'zec-auto-txid');

      // Hardware deposits the wallet broadcast itself, for a known intent and
      // for one the state does not hold yet.
      await notifier.submitDepositTransactionForIntent(
        intentId: intent.id,
        accountUuid: 'account-1',
        txHash: 'hardware-txid',
        broadcastStatus: SwapDepositBroadcastStatus.broadcasted,
      );
      await notifier.recordHardwareDepositBroadcast(
        intent: intent.copyWith(id: 'hardware-intent'),
        broadcast: const SwapDepositBroadcastResult(
          txHash: 'hardware-new-txid',
          status: SwapDepositBroadcastStatus.broadcasted,
        ),
      );
      await tester.pumpAndSettle();
      expect(swapProvider.submittedDeposits, hasLength(3));
      expect(shownErrors, isEmpty);

      notifier.updateDepositTxHash('typed-txid');
      await notifier.submitSelectedDepositTransaction();
      await tester.pumpAndSettle();
      expect(shownErrors, [
        const SwapFailureMessage(
          SwapFailureOperation.submitDeposit,
          SwapFailureCategory.serviceUnavailable,
        ),
      ]);
    },
  );

  testWidgets('a ZEC deposit held for the network upgrade opens no swap', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _FakeSwapProvider();
    final depositSender = _FakeSwapDepositSender();
    final sessionStore = _FakeSwapPersistenceStore();

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
        depositSender: depositSender,
        sessionStore: sessionStore,
        upgradeWindow: const NetworkUpgradeWindowState(
          nextActivationHeight: 3543405,
          holdsTransactions: true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '0.002',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('swap_start_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_start_button')));
    await tester.pumpAndSettle();

    expect(depositSender.preflightRequests, isEmpty);
    expect(swapProvider.startedQuotes, isEmpty);
    expect(sessionStore.savedIntents, isEmpty);
    expect(find.text(networkUpgradeHoldText(testL10n)), findsOneWidget);
  });

  testWidgets('ZEC deposit preflight failure does not start a swap intent', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _FakeSwapProvider();
    final depositSender = _FakeSwapDepositSender(
      preflightError: Exception(
        'Propose failed: Insufficient balance (have 0, need 210000 including fee)',
      ),
    );
    final sessionStore = _FakeSwapPersistenceStore();

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
        depositSender: depositSender,
        sessionStore: sessionStore,
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '0.002',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('swap_start_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_start_button')));
    await tester.pumpAndSettle();

    expect(depositSender.preflightRequests, hasLength(1));
    expect(depositSender.requests, isEmpty);
    expect(swapProvider.startedQuotes, isEmpty);
    expect(swapProvider.submittedDeposits, isEmpty);
    expect(sessionStore.savedIntents, isEmpty);
    expect(find.byKey(const ValueKey('swap_review_panel')), findsOneWidget);
    expect(
      find.textContaining(
        'Not enough spendable ZEC to cover this swap and its network fee.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('Insufficient balance'), findsNothing);
  });

  testWidgets(
    'Keystone ZEC swaps open Keystone signing without a deposit tap',
    (tester) async {
      await _setDesktopViewport(tester);
      final swapProvider = _FakeSwapProvider();
      final depositSender = _FakeSwapDepositSender();
      final hardwareSigningService = _FakeSwapHardwareSigningService();
      final sessionStore = _FakeSwapPersistenceStore();

      await tester.pumpWidget(
        _routerHarness(
          GoRouter(
            initialLocation: '/swap',
            routes: [_swapRoute(), _swapActivityRoute()],
          ),
          bootstrap: _hardwareBootstrap,
          swapProvider: swapProvider,
          depositSender: depositSender,
          hardwareSigningService: hardwareSigningService,
          sessionStore: sessionStore,
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('swap_amount_field')),
        '0.003',
      );
      await _enterDestinationText(
        tester,
        '0x52908400098527886e0f7030069857d2e4169ee7',
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('swap_review_button')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('swap_start_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('swap_start_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump();

      expect(depositSender.preflightRequests, hasLength(1));
      expect(depositSender.requests, isEmpty);
      expect(swapProvider.startedQuotes, hasLength(1));
      expect(swapProvider.submittedDeposits, isEmpty);
      expect(sessionStore.savedIntents, isEmpty);
      expect(find.byKey(const ValueKey('swap_review_panel')), findsNothing);
      // The deposit page waits behind the approval, with no address to pay.
      expect(
        find.byKey(const ValueKey('swap_deposit_tokens_panel')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('swap_zec_deposit_card')),
        findsOneWidget,
      );
      expect(find.text("I've deposited"), findsNothing);
      expect(
        find.byKey(const ValueKey('swap_activity_deposit_qr_panel')),
        findsNothing,
      );

      for (
        var i = 0;
        i < 20 && hardwareSigningService.depositDrafts.isEmpty;
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      expect(hardwareSigningService.depositDrafts, ['t1live-deposit']);
      expect(sessionStore.savedIntents, isEmpty);
      expect(find.text('Sign ZEC deposit on Keystone'), findsWidgets);
      final paneRect = tester.getRect(
        find.byKey(const ValueKey('swap_activity_detail_pane')),
      );
      final signingOverlayRect = tester.getRect(
        find.byKey(const ValueKey('swap_keystone_signing_overlay_surface')),
      );
      expect(signingOverlayRect.left, closeTo(paneRect.left, 1));
      expect(signingOverlayRect.top, closeTo(paneRect.top, 1));
      expect(signingOverlayRect.right, closeTo(paneRect.right, 1));
      expect(signingOverlayRect.bottom, closeTo(paneRect.bottom, 1));
    },
  );

  testWidgets('Ledger ZEC swaps sign directly and broadcast the PCZT pair', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _FakeSwapProvider();
    final depositSender = _FakeSwapDepositSender();
    final hardwareSigningService = _FakeSwapHardwareSigningService();
    final sessionStore = _FakeSwapPersistenceStore();
    List<SwapIntent>? savedWhenSigning;
    List<SwapIntent>? savedAtCheckpoint;
    final ledgerOperationService = _FakeLedgerSignedOperationService(
      onCheckpoint: () => savedAtCheckpoint = [...sessionStore.savedIntents],
    );
    final signingRequests = <List<int>>[];

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        bootstrap: _ledgerHardwareBootstrap,
        swapProvider: swapProvider,
        depositSender: depositSender,
        hardwareSigningService: hardwareSigningService,
        ledgerOperationService: ledgerOperationService,
        sessionStore: sessionStore,
        ledgerSigner: (pcztBytes) async {
          savedWhenSigning = [...sessionStore.savedIntents];
          signingRequests.add([...pcztBytes]);
          return const [10, 11, 12];
        },
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '0.003',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('swap_start_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_start_button')));

    for (
      var i = 0;
      i < 30 && ledgerOperationService.acknowledged.isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(hardwareSigningService.depositDrafts, ['t1live-deposit']);
    expect(savedWhenSigning, isEmpty);
    // Recovery sends every outbox row, and needs its saved order.
    expect(savedAtCheckpoint!.single.id, 't1live-deposit');
    expect(savedAtCheckpoint!.single.depositTxHash, 'hardware-broadcast-txid');
    expect(
      savedAtCheckpoint!.single.broadcastStatus,
      SwapDepositBroadcastStatus.broadcastUnknown,
    );
    expect(signingRequests, [
      const [1, 2, 3],
    ]);
    expect(hardwareSigningService.broadcasts, isEmpty);
    expect(ledgerOperationService.checkpoints, hasLength(1));
    expect(ledgerOperationService.checkpoints.single.proofs, const [7, 8, 9]);
    expect(ledgerOperationService.checkpoints.single.signatures, const [
      10,
      11,
      12,
    ]);
    expect(ledgerOperationService.broadcasts, [
      'swap_deposit:account-1:t1live-deposit',
    ]);
    expect(ledgerOperationService.acknowledged, [
      'swap_deposit:account-1:t1live-deposit',
    ]);
    await tester.pump();
    expect(find.text(testL10n.swapPanelDepositSent), findsOneWidget);
    expect(
      find.byKey(const ValueKey('swap_keystone_signing_overlay_surface')),
      findsNothing,
    );
  });

  Future<void> pumpVaultRound(
    WidgetTester tester,
    _FakeVaultDepositService service,
  ) async {
    for (var i = 0; i < 30 && !service.settled; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<GoRouter> startVaultSwap(
    WidgetTester tester, {
    required _FakeVaultDepositService service,
    required _FakeSwapPersistenceStore sessionStore,
    required _FakeSwapProvider swapProvider,
    required VaultSigner signer,
  }) async {
    await _setDesktopViewport(tester);
    final router = GoRouter(
      initialLocation: '/swap',
      routes: [_swapRoute(), _swapActivityRoute()],
    );
    await tester.pumpWidget(
      _routerHarness(
        router,
        bootstrap: _vaultHardwareBootstrap,
        swapProvider: swapProvider,
        useProductionStaging: true,
        nearSwapPrivacy: _OnNearSwapPrivacyNotifier.new,
        ironwoodBalance: BigInt.from(100000000),
        depositSender: _FakeSwapDepositSender(),
        sessionStore: sessionStore,
        overrides: [
          swapVaultDepositServiceProvider.overrideWithValue(service),
          vaultSignerProvider.overrideWithValue(signer),
        ],
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '0.003',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();
    expect(find.text('One-time address'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('swap_start_button')));
    await tester.pumpAndSettle();
    expect(find.text('One-time address'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('swap_start_button')));
    await pumpVaultRound(tester, service);
    return router;
  }

  testWidgets('Vault ZEC swaps sign with Vault, save the order, then send it', (
    tester,
  ) async {
    final sessionStore = _FakeSwapPersistenceStore();
    final swapProvider = _FakeSwapProvider(zecDepositMemo: null);
    List<SwapIntent>? savedWhenSigning;
    List<SwapIntent>? savedWhenSending;
    final service = _FakeVaultDepositService(
      onBroadcast: () => savedWhenSending = [...sessionStore.savedIntents],
    );
    await startVaultSwap(
      tester,
      service: service,
      sessionStore: sessionStore,
      swapProvider: swapProvider,
      signer:
          (ref, {required accountUuid, required open, valid, guidance}) async {
            savedWhenSigning = [...sessionStore.savedIntents];
            expect(accountUuid, 'account-1');
            return open(VaultRequestQrProfile.desktop);
          },
    );

    // Nothing is saved before the QR round ends in a signature.
    expect(savedWhenSigning, isEmpty);
    expect(
      swapProvider.requests.first.refundAddress,
      'u1actualshieldedrecipient',
    );
    expect(savedWhenSending!.single.id, 't1live-deposit');
    expect(savedWhenSending!.single.swapRefundIndex, isNull);
    expect(savedWhenSending!.single.privateAddress, isFalse);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Swap in progress...'), findsOneWidget);
    expect(find.text('One-time address'), findsNothing);
    expect(savedWhenSending!.single.depositTxHash, 'vault-txid');
    expect(
      savedWhenSending!.single.broadcastStatus,
      SwapDepositBroadcastStatus.broadcastUnknown,
    );
    expect(service.calls, ['propose', 'open', 'broadcast']);
    expect(swapProvider.submittedDeposits.single.txHash, 'vault-txid');
    expect(sessionStore.savedIntents.single.depositTxHash, 'vault-txid');
    expect(
      find.byKey(const ValueKey('swap_keystone_signing_overlay_surface')),
      findsNothing,
    );
  });

  testWidgets('a late Vault result cannot replace a newer deposit hash', (
    tester,
  ) async {
    final service = _FakeVaultDepositService();
    final sessionStore = _FakeSwapPersistenceStore();
    await startVaultSwap(
      tester,
      service: service,
      sessionStore: sessionStore,
      swapProvider: _FakeSwapProvider(),
      signer:
          (ref, {required accountUuid, required open, valid, guidance}) async =>
              open(VaultRequestQrProfile.desktop),
    );
    final notifier = tester
        .widget<UncontrolledProviderScope>(
          find.byType(UncontrolledProviderScope).first,
        )
        .container
        .read(swapStateProvider.notifier);
    await notifier.submitDepositTransactionForIntent(
      intentId: 't1live-deposit',
      accountUuid: 'account-1',
      txHash: 'replacement-txid',
    );
    service._attempts.add(VaultDepositAttemptState.pending);
    service.attemptTxidOverride = 'replacement-txid';

    await expectLater(
      notifier.recordVaultDepositResultForIntent(
        intentId: 't1live-deposit',
        accountUuid: 'account-1',
        result: const SwapHardwareBroadcastResult(
          txHash: 'vault-txid',
          status: 'broadcasted',
        ),
      ),
      throwsStateError,
    );
    expect(sessionStore.savedIntents.single.depositTxHash, 'replacement-txid');
    expect(service.acknowledged, ['t1live-deposit']);
  });

  testWidgets('a cancelled Vault round returns to the deposit page, unsaved', (
    tester,
  ) async {
    final service = _FakeVaultDepositService();
    final sessionStore = _FakeSwapPersistenceStore();
    final swapProvider = _FakeSwapProvider();
    var rounds = 0;
    final router = await startVaultSwap(
      tester,
      service: service,
      sessionStore: sessionStore,
      swapProvider: swapProvider,
      signer:
          (ref, {required accountUuid, required open, valid, guidance}) async {
            rounds++;
            service.settled = true;
            return rounds == 1 ? null : open(VaultRequestQrProfile.desktop);
          },
    );
    await tester.pumpAndSettle();

    expect(
      router.routerDelegate.currentConfiguration.uri.path,
      '/activity/swap/t1live-deposit',
    );
    expect(service.calls, ['propose', 'release']);
    expect(swapProvider.submittedDeposits, isEmpty);
    expect(sessionStore.savedIntents, isEmpty);

    // The same order signs again, without a new quote.
    service.settled = false;
    await tester.tap(find.text('Deposit ZEC'));
    await pumpVaultRound(tester, service);
    await tester.pumpAndSettle();
    expect(rounds, 2);
    expect(service.calls, [
      'propose',
      'release',
      'propose',
      'open',
      'broadcast',
    ]);
    expect(swapProvider.startedQuotes, hasLength(1));
    expect(sessionStore.savedIntents.single.depositTxHash, 'vault-txid');
  });

  /// The provider has not seen the deposit, so the swap still awaits it.
  _FakeSwapProvider awaitingDepositProvider() {
    final provider = _FakeSwapProvider();
    provider.statusSnapshots['t1live-deposit'] = SwapIntentSnapshot(
      id: 't1live-deposit',
      providerLabel: 'NEAR Intents',
      pairText: '',
      sellAmountText: '',
      receiveEstimateText: '',
      status: SwapIntentStatus.awaitingDeposit,
      nextAction: 'Waiting for deposit',
      depositInstruction: SwapDepositInstruction(
        asset: SwapAsset.zec,
        address: 't1live-deposit',
        deadline: DateTime.now().toUtc().add(const Duration(hours: 1)),
      ),
      statusOnly: true,
    );
    return provider;
  }

  Future<void> restoreVaultSwap(
    WidgetTester tester, {
    required _FakeSwapPersistenceStore sessionStore,
    required _FakeVaultDepositService service,
    required _FakeSwapProvider swapProvider,
  }) async {
    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/activity/swap/t1live-deposit',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        bootstrap: _vaultHardwareBootstrap,
        swapProvider: swapProvider,
        depositSender: _FakeSwapDepositSender(),
        sessionStore: sessionStore,
        overrides: [
          swapVaultDepositServiceProvider.overrideWithValue(service),
          vaultSignerProvider.overrideWithValue(
            (
              ref, {
              required accountUuid,
              required open,
              valid,
              guidance,
            }) async => fail('Rust did not allow another signature'),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
  }

  for (final payMode in [false, true]) {
    testWidgets('a saved Vault order without a deposit is never signed again '
        '(Pay=$payMode)', (tester) async {
      final intent = _persistedIntent(
        id: 't1live-deposit',
        txHash: null,
        status: SwapIntentStatus.awaitingDeposit,
      ).copyWith(privateAddress: true, payMode: payMode);
      await restoreVaultSwap(
        tester,
        sessionStore: _FakeSwapPersistenceStore(initialIntents: [intent]),
        service: _FakeVaultDepositService(),
        swapProvider: awaitingDepositProvider(),
      );
      expect(
        find.byKey(const ValueKey('swap_zec_deposit_card')),
        findsOneWidget,
      );
      expect(find.text('Deposit ZEC'), findsNothing);
      expect(find.text(intent.id), findsNothing);
      expect(
        find.byKey(const ValueKey('swap_activity_deposit_qr_panel')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('swap_deposit_details')), findsNothing);
    });
  }

  testWidgets(
    'a restored Vault order recovers its recorded deposit without signing again',
    (tester) async {
      final intent = _persistedIntent(
        id: 't1live-deposit',
        txHash: null,
        status: SwapIntentStatus.awaitingDeposit,
      );
      final sessionStore = _FakeSwapPersistenceStore(initialIntents: [intent]);
      final service = _FakeVaultDepositService(
        attempts: [VaultDepositAttemptState.result],
      );
      await restoreVaultSwap(
        tester,
        sessionStore: sessionStore,
        service: service,
        swapProvider: awaitingDepositProvider(),
      );
      expect(find.byType(SwapHardwareZecDepositPageContent), findsNothing);
      expect(
        sessionStore.intentsFor('account-1').single.depositTxHash,
        'vault-txid',
      );
      expect(service.acknowledged, [intent.id]);
      expect(service.calls, isEmpty);
    },
  );

  testWidgets('a Vault deposit killed after its broadcast restores with the '
      'deposit it may have sent', (tester) async {
    final sessionStore = _FakeSwapPersistenceStore();
    final firstRun = _FakeVaultDepositService(dieAfterBroadcast: true);
    await startVaultSwap(
      tester,
      service: firstRun,
      sessionStore: sessionStore,
      swapProvider: _FakeSwapProvider(),
      signer:
          (ref, {required accountUuid, required open, valid, guidance}) async =>
              open(VaultRequestQrProfile.desktop),
    );
    expect(firstRun.calls, ['propose', 'open', 'broadcast']);

    // The process dies: only the saved order and Rust's attempt survive.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();

    final restoredRun = _FakeVaultDepositService(
      attempts: [VaultDepositAttemptState.pending],
    );
    await restoreVaultSwap(
      tester,
      sessionStore: sessionStore,
      service: restoredRun,
      swapProvider: awaitingDepositProvider(),
    );

    final restored = sessionStore.intentsFor('account-1').single;
    expect(restored.depositTxHash, 'vault-txid');
    expect(
      restored.broadcastStatus,
      SwapDepositBroadcastStatus.broadcastUnknown,
    );
    expect(find.byType(SwapHardwareZecDepositPageContent), findsNothing);
    expect(restoredRun.calls, isEmpty);
  });

  testWidgets('a status refresh cannot open a Vault deposit Rust holds '
      'open; Rust closing it does', (tester) async {
    final sessionStore = _FakeSwapPersistenceStore(
      initialIntents: [
        _persistedIntent(
          id: 't1live-deposit',
          txHash: null,
          status: SwapIntentStatus.awaitingDeposit,
        ),
      ],
    );

    // Pending on open, then expired on the current fork.
    final restoredRun = _FakeVaultDepositService(
      attempts: [VaultDepositAttemptState.pending],
    );
    await restoreVaultSwap(
      tester,
      sessionStore: sessionStore,
      service: restoredRun,
      swapProvider: awaitingDepositProvider(),
    );
    expect(find.byType(SwapHardwareZecDepositPageContent), findsNothing);

    // Provider status refreshes rewrite the saved intent; none of it is
    // what decides the signature.
    final container = ProviderScope.containerOf(
      tester.element(find.byType(SwapActivityDetailScreen)),
    );
    await container
        .read(swapStateProvider.notifier)
        .refreshOpenIntentStatuses();
    await tester.pumpAndSettle();
    expect(find.byType(SwapHardwareZecDepositPageContent), findsNothing);

    // Rust settles the attempt as expired on the current fork; the next
    // answer opens the deposit page.
    await tester.pump(const Duration(seconds: 31));
    await tester.pumpAndSettle();
    expect(restoredRun.attemptChecks, ['t1live-deposit', 't1live-deposit']);
    expect(find.byType(SwapHardwareZecDepositPageContent), findsOneWidget);
    expect(restoredRun.calls, isEmpty);
  });

  for (final (reason, error, mayHaveLeft) in [
    ('Rust proves unsent', StateError('route unavailable'), false),
    (
      'Rust still holds open',
      const rust_sync.ApiWalletError(
        code: rust_sync.ApiWalletErrorCode.retryAfterRecovery,
        message: 'Private recovery is catching up',
      ),
      true,
    ),
  ]) {
    testWidgets('a Vault deposit $reason after its send '
        '${mayHaveLeft ? 'stays saved' : 'returns to the deposit page'}', (
      tester,
    ) async {
      final service = _FakeVaultDepositService(broadcastError: error);
      final sessionStore = _FakeSwapPersistenceStore();
      final swapProvider = awaitingDepositProvider();
      await startVaultSwap(
        tester,
        service: service,
        sessionStore: sessionStore,
        swapProvider: swapProvider,
        signer:
            (
              ref, {
              required accountUuid,
              required open,
              valid,
              guidance,
            }) async => open(VaultRequestQrProfile.desktop),
      );
      await tester.pumpAndSettle();

      expect(swapProvider.submittedDeposits, isEmpty);
      if (mayHaveLeft) {
        final saved = sessionStore.savedIntents.single;
        expect(saved.depositTxHash, 'vault-txid');
        expect(
          saved.broadcastStatus,
          SwapDepositBroadcastStatus.broadcastUnknown,
        );
        expect(service.calls, ['propose', 'open', 'broadcast']);
        expect(find.byType(SwapHardwareZecDepositPageContent), findsNothing);
      } else {
        expect(sessionStore.savedIntents, isEmpty);
        expect(service.calls, ['propose', 'open', 'broadcast', 'release']);
        expect(find.text('Deposit ZEC'), findsOneWidget);
        expect(find.text(testL10n.swapKeystoneBroadcastFailed), findsOneWidget);
      }
    });
  }

  testWidgets(
    'a Vault cancel whose release fails says so on the deposit page',
    (tester) async {
      final service = _FakeVaultDepositService(releaseSucceeds: false);
      final sessionStore = _FakeSwapPersistenceStore();
      final router = await startVaultSwap(
        tester,
        service: service,
        sessionStore: sessionStore,
        swapProvider: _FakeSwapProvider(),
        signer:
            (
              ref, {
              required accountUuid,
              required open,
              valid,
              guidance,
            }) async {
              service.settled = true;
              return null;
            },
      );
      await tester.pumpAndSettle();

      expect(service.calls, ['propose', 'release']);
      expect(
        router.routerDelegate.currentConfiguration.uri.path,
        '/activity/swap/t1live-deposit',
      );
      expect(find.text('Deposit ZEC'), findsOneWidget);
      expect(sessionStore.savedIntents, isEmpty);
      expect(
        find.text('Could not finish cancelling. Please try again.'),
        findsOneWidget,
      );
    },
  );

  testWidgets('Ledger signing cancel returns to the unsaved deposit page', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final hardwareSigningService = _FakeSwapHardwareSigningService();
    final sessionStore = _FakeSwapPersistenceStore();
    final signingCompleter = Completer<List<int>>();
    var cancelCalls = 0;

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        bootstrap: _ledgerHardwareBootstrap,
        swapProvider: _FakeSwapProvider(),
        depositSender: _FakeSwapDepositSender(),
        hardwareSigningService: hardwareSigningService,
        sessionStore: sessionStore,
        ledgerSigner: (_) => signingCompleter.future,
        ledgerCanceller: () async {
          cancelCalls++;
        },
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '0.003',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('swap_start_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_start_button')));

    for (
      var i = 0;
      i < 30 &&
          find
              .byKey(const ValueKey('swap_ledger_signing_overlay_surface'))
              .evaluate()
              .isEmpty;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(sessionStore.savedIntents, isEmpty);

    await tester.tap(find.text('Cancel'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(cancelCalls, 1);
    expect(sessionStore.savedIntents, isEmpty);
    expect(hardwareSigningService.discardedDrafts, [BigInt.one]);
    expect(find.text('Deposit ZEC'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('swap_ledger_signing_overlay_surface')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('swap_activity_detail_page')),
      findsOneWidget,
    );
  });

  testWidgets(
    'hardware ZEC signing keeps the modal preparing until proofs are ready',
    (tester) async {
      await _setDesktopViewport(tester);
      final swapProvider = _FakeSwapProvider();
      final depositSender = _FakeSwapDepositSender();
      final proofCompleter = Completer<List<int>>();
      final hardwareSigningService = _FakeSwapHardwareSigningService(
        proofCompleter: proofCompleter,
      );
      final sessionStore = _FakeSwapPersistenceStore();

      await tester.pumpWidget(
        _routerHarness(
          GoRouter(
            initialLocation: '/swap',
            routes: [_swapRoute(), _swapActivityRoute()],
          ),
          bootstrap: _hardwareBootstrap,
          swapProvider: swapProvider,
          depositSender: depositSender,
          hardwareSigningService: hardwareSigningService,
          sessionStore: sessionStore,
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('swap_amount_field')),
        '0.003',
      );
      await _enterDestinationText(
        tester,
        '0x52908400098527886e0f7030069857d2e4169ee7',
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('swap_review_button')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('swap_start_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('swap_start_button')));
      await tester.pump();
      for (
        var i = 0;
        i < 20 && hardwareSigningService.proofDrafts.isEmpty;
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      expect(hardwareSigningService.proofDrafts, hasLength(1));
      expect(sessionStore.savedIntents, isEmpty);
      expect(find.text('Sign ZEC deposit on Keystone'), findsOneWidget);
      final primary = find.byKey(
        const ValueKey('keystone_signing_primary_action'),
      );
      final enlarge = find
          .byKey(const ValueKey('keystone_qr_enlarge'))
          .hitTestable();
      expect(find.text('Preparing'), findsOneWidget);
      expect(find.text('Get signature'), findsNothing);
      expect(tester.widget<AppButton>(primary).onPressed, isNull);
      expect(enlarge, findsNothing);
      await tester.tap(find.text('Preparing'));
      await tester.pump();
      expect(hardwareSigningService.proofDrafts, hasLength(1));
      expect(find.text('Sign ZEC deposit on Keystone'), findsOneWidget);

      proofCompleter.complete(const [7, 8, 9]);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Preparing'), findsNothing);
      expect(find.text('Get signature'), findsOneWidget);
      expect(tester.widget<AppButton>(primary).onPressed, isNotNull);
      expect(enlarge, findsOneWidget);
    },
  );

  testWidgets(
    'leaving a hardware payment unsigned returns to an empty composer',
    (tester) async {
      await _setDesktopViewport(tester);
      final provider = _FakeSwapProvider();
      final signing = _FakeSwapHardwareSigningService();
      final router = GoRouter(
        initialLocation: '/pay',
        routes: [_payRoute(), _swapActivityRoute()],
      );
      await tester.pumpWidget(
        _routerHarness(
          router,
          bootstrap: _hardwareBootstrap,
          swapProvider: provider,
          hardwareSigningService: signing,
          seedSwapActivityFixtures: false,
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('pay_amount_input')),
        '25',
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('pay_amount_continue_button')),
      );
      await tester.pumpAndSettle();
      const recipient = '0x52908400098527886e0f7030069857d2e4169ee7';
      await tester.enterText(
        find.byKey(const ValueKey('pay_recipient_search_field')),
        recipient,
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('pay_select_recipient_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('pay_confirm_button')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byKey(
            const ValueKey('swap_keystone_signing_overlay_surface'),
          ),
          matching: find.text('Cancel'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Deposit ZEC'), findsOneWidget);
      await tester.tap(find.byType(AppBackLink));
      await tester.pumpAndSettle();
      expect(router.routerDelegate.currentConfiguration.uri.path, '/pay');
      final container = ProviderScope.containerOf(
        tester.element(find.byType(PayScreen)),
      );
      final restored = container.read(swapStateProvider);
      expect(restored.payMode, isTrue);
      expect(restored.quoteMode, SwapQuoteMode.exactOutput);
      expect(restored.receiveAmountText, isEmpty);
      expect(restored.destinationText, isEmpty);
      expect(restored.reviewQuote, isNull);
      expect(restored.pendingHardwareSigningIntent, isNull);
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).controller.text,
        isEmpty,
      );
      final requests = provider.requests.length;
      await tester.enterText(
        find.byKey(const ValueKey('pay_amount_input')),
        '25',
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('pay_amount_continue_button')),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('pay_recipient_search_field')),
        recipient,
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('pay_select_recipient_button')),
      );
      await tester.pumpAndSettle();
      expect(provider.requests, hasLength(requests + 1));
      expect(provider.requests.last.mode, SwapQuoteMode.exactOutput);
      expect(provider.requests.last.amount, 25);
    },
  );

  testWidgets(
    'hardware ZEC signing cancel keeps the order until its page closes',
    (tester) async {
      await _setDesktopViewport(tester);
      final swapProvider = _FakeSwapProvider();
      final depositSender = _FakeSwapDepositSender();
      final hardwareSigningService = _FakeSwapHardwareSigningService();
      final sessionStore = _FakeSwapPersistenceStore();

      await tester.pumpWidget(
        _routerHarness(
          GoRouter(
            initialLocation: '/swap',
            routes: [_swapRoute(), _swapActivityRoute()],
          ),
          bootstrap: _hardwareBootstrap,
          swapProvider: swapProvider,
          depositSender: depositSender,
          hardwareSigningService: hardwareSigningService,
          sessionStore: sessionStore,
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('swap_amount_field')),
        '0.003',
      );
      await _enterDestinationText(
        tester,
        '0x52908400098527886e0f7030069857d2e4169ee7',
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('swap_review_button')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('swap_start_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('swap_start_button')));
      await tester.pumpAndSettle();

      expect(sessionStore.savedIntents, isEmpty);
      for (
        var i = 0;
        i < 20 && hardwareSigningService.depositDrafts.isEmpty;
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(hardwareSigningService.depositDrafts, ['t1live-deposit']);
      expect(sessionStore.savedIntents, isEmpty);

      await tester.tap(
        find.descendant(
          of: find.byKey(
            const ValueKey('swap_keystone_signing_overlay_surface'),
          ),
          matching: find.text('Cancel'),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      expect(sessionStore.savedIntents, isEmpty);
      expect(hardwareSigningService.discardedDrafts, [BigInt.one]);
      expect(find.text('Sign ZEC deposit on Keystone'), findsNothing);

      // The deposit page signs the same order again, without a new quote.
      await tester.tap(find.text('Deposit ZEC'));
      await tester.pumpAndSettle();
      expect(hardwareSigningService.depositDrafts, [
        't1live-deposit',
        't1live-deposit',
      ]);
      expect(swapProvider.startedQuotes, hasLength(1));
      await tester.tap(
        find.descendant(
          of: find.byKey(
            const ValueKey('swap_keystone_signing_overlay_surface'),
          ),
          matching: find.text('Cancel'),
        ),
      );
      await tester.pumpAndSettle();

      // Leaving it drops the order.
      await tester.tap(find.byType(AppBackLink));
      await tester.pumpAndSettle();
      expect(sessionStore.savedIntents, isEmpty);
      expect(find.text('Deposit ZEC'), findsNothing);
      expect(
        tester
            .widget<EditableText>(
              find.descendant(
                of: find.byKey(const ValueKey('swap_amount_field')),
                matching: find.byType(EditableText),
              ),
            )
            .controller
            .text,
        '',
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byType(SwapScreen)),
      );
      final restored = container.read(swapStateProvider);
      expect(restored.destinationText, isEmpty);
      expect(restored.reviewQuote, isNull);
      expect(restored.pendingHardwareSigningIntent, isNull);
      final requestsBeforeRetry = swapProvider.requests.length;
      await tester.enterText(
        find.byKey(const ValueKey('swap_amount_field')),
        '0.003',
      );
      await _enterDestinationText(
        tester,
        '0x52908400098527886e0f7030069857d2e4169ee7',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('swap_review_button')));
      await tester.pumpAndSettle();
      expect(swapProvider.requests, hasLength(requestsBeforeRetry + 1));
      expect(container.read(swapStateProvider).reviewQuote, isNotNull);
    },
  );

  /// Confirms a swap, then returns Keystone's signature to its deposit page.
  Future<GoRouter> signKeystoneSwap(
    WidgetTester tester, {
    required _FakeSwapProvider swapProvider,
    required _FakeSwapHardwareSigningService signing,
    required _FakeSwapPersistenceStore sessionStore,
  }) async {
    await _setDesktopViewport(tester);
    final router = GoRouter(
      initialLocation: '/swap',
      routes: [
        _swapRoute(),
        _swapActivityRoute(),
        GoRoute(
          path: '/send/keystone/scan',
          builder: (_, _) => const _FakeKeystoneScanScreen(),
        ),
      ],
    );
    await tester.pumpWidget(
      _routerHarness(
        router,
        bootstrap: _hardwareBootstrap,
        swapProvider: swapProvider,
        depositSender: _FakeSwapDepositSender(),
        hardwareSigningService: signing,
        sessionStore: sessionStore,
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '0.003',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('swap_start_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_start_button')));
    await tester.pumpAndSettle();
    expect(sessionStore.savedIntents, isEmpty);
    await tester.tap(find.text('Get signature'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('fake_keystone_signature_done')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump();
    return router;
  }

  testWidgets('the desktop deposit page stays locked while its signed deposit '
      'is sent', (tester) async {
    final sent = Completer<void>();
    final sessionStore = _FakeSwapPersistenceStore();
    SwapIntent? savedWhenSending;
    final router = await signKeystoneSwap(
      tester,
      swapProvider: _FakeSwapProvider(),
      signing: _FakeSwapHardwareSigningService(
        broadcastCompleter: sent,
        onBroadcast: () => savedWhenSending = sessionStore.savedIntents.single,
      ),
      sessionStore: sessionStore,
    );
    expect(savedWhenSending!.depositTxHash, 'hardware-broadcast-txid');
    expect(
      savedWhenSending!.broadcastStatus,
      SwapDepositBroadcastStatus.broadcastUnknown,
    );
    expect(
      find.byKey(const ValueKey('swap_keystone_signing_overlay_surface')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('swap_zec_deposit_sending')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<AppButton>(
            find.byKey(const ValueKey('swap_deposit_confirm_button')),
          )
          .onPressed,
      isNull,
    );
    expect(find.byType(AppBackLink), findsNothing);

    // The sidebar waits for the result too.
    final guard = ProviderScope.containerOf(
      tester.element(find.byType(SwapActivityDetailScreen)),
    );
    bool navigationBlocked() => guard
        .read(externalActionGuardProvider)
        .blocks(ExternalAction.navigation);
    final activity = find.byKey(const ValueKey('sidebar_activity_button'));
    expect(navigationBlocked(), isTrue);
    expect(activity.hitTestable(), findsNothing);
    expect(
      router.routerDelegate.currentConfiguration.uri.path,
      '/activity/swap/t1live-deposit',
    );

    sent.complete();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('swap_zec_deposit_card')), findsNothing);
    expect(find.byType(AppBackLink), findsOneWidget);
    expect(find.text(testL10n.swapPanelDepositSent), findsOneWidget);
    expect(navigationBlocked(), isFalse);
    await tester.tap(activity);
    await tester.pumpAndSettle();
    expect(router.routerDelegate.currentConfiguration.uri.path, '/activity');
  });

  testWidgets('a desktop Keystone deposit that never left returns to its page '
      'with nothing saved', (tester) async {
    final swapProvider = _FakeSwapProvider();
    final sessionStore = _FakeSwapPersistenceStore();
    final signing = _FakeSwapHardwareSigningService(
      broadcastError: StateError('Keystone signature could not be applied.'),
    );
    await signKeystoneSwap(
      tester,
      swapProvider: swapProvider,
      signing: signing,
      sessionStore: sessionStore,
    );
    await tester.pumpAndSettle();

    expect(sessionStore.savedIntents, isEmpty);
    expect(swapProvider.submittedDeposits, isEmpty);
    expect(signing.discardedDrafts, [BigInt.one]);
    expect(find.text(testL10n.swapKeystoneBroadcastFailed), findsOneWidget);
    expect(find.text('Deposit ZEC'), findsOneWidget);
    expect(find.byType(AppBackLink), findsOneWidget);
  });

  testWidgets(
    'hardware ZEC broadcast storage failure still records deposit txid',
    (tester) async {
      await _setDesktopViewport(tester);
      final swapProvider = _FakeSwapProvider();
      final depositSender = _FakeSwapDepositSender();
      final hardwareSigningService = _FakeSwapHardwareSigningService(
        broadcastStatus: 'broadcasted_storage_failed',
        broadcastMessage: 'local storage failed after broadcast',
      );
      final sessionStore = _FakeSwapPersistenceStore();

      await tester.pumpWidget(
        _routerHarness(
          GoRouter(
            initialLocation: '/swap',
            routes: [
              _swapRoute(),
              _swapActivityRoute(),
              GoRoute(
                path: '/send/keystone/scan',
                builder: (_, _) => const _FakeKeystoneScanScreen(),
              ),
            ],
          ),
          bootstrap: _hardwareBootstrap,
          swapProvider: swapProvider,
          depositSender: depositSender,
          hardwareSigningService: hardwareSigningService,
          sessionStore: sessionStore,
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('swap_amount_field')),
        '0.003',
      );
      await _enterDestinationText(
        tester,
        '0x52908400098527886e0f7030069857d2e4169ee7',
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('swap_review_button')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('swap_start_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('swap_start_button')));
      await tester.pumpAndSettle();
      for (
        var i = 0;
        i < 20 && hardwareSigningService.proofDrafts.isEmpty;
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(hardwareSigningService.proofDrafts, hasLength(1));
      expect(sessionStore.savedIntents, isEmpty);
      await tester.pump();

      await tester.tap(find.text('Get signature'));
      for (
        var i = 0;
        i < 20 &&
            find
                .byKey(const ValueKey('fake_keystone_signature_done'))
                .evaluate()
                .isEmpty;
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(
        find.byKey(const ValueKey('fake_keystone_signature_done')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('fake_keystone_signature_done')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump();

      expect(hardwareSigningService.broadcasts, hasLength(1));
      expect(swapProvider.submittedDeposits, hasLength(1));
      expect(
        swapProvider.submittedDeposits.single.txHash,
        'hardware-broadcast-txid',
      );
      expect(
        sessionStore.savedIntents.single.depositTxHash,
        'hardware-broadcast-txid',
      );
      await _openSwapStatusDetails(tester, expand: true);
      expect(find.text(truncatedTxid('hardware-broadcast-txid')), findsWidgets);
      expect(find.text('Sign ZEC deposit on Keystone'), findsNothing);
    },
  );

  for (final payMode in [false, true]) {
    testWidgets(
      'partial Ledger ${payMode ? 'pay' : 'swap'} completion saves uncertain activity without provider submit',
      (tester) async {
        await _setDesktopViewport(tester);
        final provider = _FakeSwapProvider();
        final store = _FakeSwapPersistenceStore();
        final operations = _FakeLedgerSignedOperationService();
        await tester.pumpWidget(
          _routerHarness(
            GoRouter(
              initialLocation: '/swap',
              routes: [_swapRoute(), _swapActivityRoute()],
            ),
            bootstrap: _hardwareBootstrap,
            seedSwapActivityFixtures: false,
            swapProvider: provider,
            sessionStore: store,
            ledgerOperationService: operations,
          ),
        );
        await tester.pumpAndSettle();
        final container = ProviderScope.containerOf(
          tester.element(find.byType(SwapScreen)),
        );
        final intent = _persistedIntent(
          id: 'partial-deposit',
          txHash: null,
          status: SwapIntentStatus.awaitingDeposit,
        ).copyWith(payMode: payMode);
        await container
            .read(swapLedgerCompletionServiceProvider)
            .complete(
              intent,
              const LedgerSignedOperationBroadcastResult(
                operationId: 'partial-op',
                txid: 'mined-parent,expired-child',
                status: 'partial_broadcast',
                message: 'The remaining round expired',
                requiresAck: true,
              ),
            );
        expect(operations.acknowledged, ['partial-op']);
        expect(operations.broadcasts, isEmpty);
        expect(provider.submittedDeposits, isEmpty);
        final saved = store.savedIntents.single;
        expect(saved.id, intent.id);
        expect(saved.payMode, payMode);
        expect(saved.depositTxHash, 'mined-parent,expired-child');
        expect(saved.broadcastStatus, 'partial_broadcast');
        expect(
          saved.broadcastNotice,
          const SwapLiteralMessage('The remaining round expired'),
        );
        // Potential funds on the network must still protect account deletion.
        expect(saved.hasConfirmedDepositEvidence, isTrue);
        expect(saved.status, SwapIntentStatus.awaitingDeposit);
        expect(saved.hasProviderObservedDepositEvidence, isFalse);
      },
    );
  }

  testWidgets(
    'hardware ZEC unknown broadcast is checkpointed without provider submit',
    (tester) async {
      await _setDesktopViewport(tester);
      final swapProvider = _FakeSwapProvider();
      final depositSender = _FakeSwapDepositSender();
      final hardwareSigningService = _FakeSwapHardwareSigningService(
        broadcastStatus: SwapDepositBroadcastStatus.broadcastUnknown,
        broadcastMessage: 'broadcast timed out before confirmation',
      );
      final sessionStore = _FakeSwapPersistenceStore();

      await tester.pumpWidget(
        _routerHarness(
          GoRouter(
            initialLocation: '/swap',
            routes: [
              _swapRoute(),
              _swapActivityRoute(),
              GoRoute(
                path: '/send/keystone/scan',
                builder: (_, _) => const _FakeKeystoneScanScreen(),
              ),
            ],
          ),
          bootstrap: _hardwareBootstrap,
          swapProvider: swapProvider,
          depositSender: depositSender,
          hardwareSigningService: hardwareSigningService,
          sessionStore: sessionStore,
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('swap_amount_field')),
        '0.003',
      );
      await _enterDestinationText(
        tester,
        '0x52908400098527886e0f7030069857d2e4169ee7',
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('swap_review_button')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('swap_start_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('swap_start_button')));
      await tester.pumpAndSettle();
      for (
        var i = 0;
        i < 20 && hardwareSigningService.proofDrafts.isEmpty;
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(hardwareSigningService.proofDrafts, hasLength(1));
      expect(sessionStore.savedIntents, isEmpty);
      await tester.pump();

      await tester.tap(find.text('Get signature'));
      for (
        var i = 0;
        i < 20 &&
            find
                .byKey(const ValueKey('fake_keystone_signature_done'))
                .evaluate()
                .isEmpty;
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(
        find.byKey(const ValueKey('fake_keystone_signature_done')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('fake_keystone_signature_done')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump();

      expect(hardwareSigningService.broadcasts, hasLength(1));
      expect(swapProvider.submittedDeposits, isEmpty);
      expect(
        sessionStore.savedIntents.single.depositTxHash,
        'hardware-broadcast-txid',
      );
      expect(
        sessionStore.savedIntents.single.broadcastNotice,
        const SwapLiteralMessage('broadcast timed out before confirmation'),
      );
      await _openSwapStatusDetails(tester, expand: true);
      expect(find.text(truncatedTxid('hardware-broadcast-txid')), findsWidgets);
      expect(
        find.text('broadcast timed out before confirmation'),
        findsWidgets,
      );
    },
  );

  testWidgets(
    'hardware unknown ZEC broadcast switches to a fallback endpoint',
    (tester) async {
      // broadcast_unknown is the uncertain status Keystone's send returns.
      await _setDesktopViewport(tester);
      final swapProvider = _FakeSwapProvider();
      final depositSender = _FakeSwapDepositSender();
      final hardwareSigningService = _FakeSwapHardwareSigningService(
        broadcastStatus: SwapDepositBroadcastStatus.broadcastUnknown,
        broadcastMessage: 'gRPC connect failed: connection refused',
      );
      final sessionStore = _FakeSwapPersistenceStore();
      final primary = _fixedRpcEndpoint();
      final fallback = fallbackRpcEndpointCandidatesFor(primary).first;

      await tester.pumpWidget(
        _routerHarness(
          GoRouter(
            initialLocation: '/swap',
            routes: [
              _swapRoute(),
              _swapActivityRoute(),
              GoRoute(
                path: '/send/keystone/scan',
                builder: (_, _) => const _FakeKeystoneScanScreen(),
              ),
            ],
          ),
          bootstrap: _hardwareBootstrap,
          swapProvider: swapProvider,
          depositSender: depositSender,
          hardwareSigningService: hardwareSigningService,
          sessionStore: sessionStore,
          failoverChainNameGetter: (_) async => 'main',
          failoverHeightGetter: (_, _) async => BigInt.from(100),
        ),
      );
      await tester.pumpAndSettle();

      final container = ProviderScope.containerOf(
        tester.element(find.byType(SwapScreen)),
      );

      await tester.enterText(
        find.byKey(const ValueKey('swap_amount_field')),
        '0.003',
      );
      await _enterDestinationText(
        tester,
        '0x52908400098527886e0f7030069857d2e4169ee7',
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('swap_review_button')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('swap_start_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('swap_start_button')));
      await tester.pumpAndSettle();
      for (
        var i = 0;
        i < 20 && hardwareSigningService.proofDrafts.isEmpty;
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(hardwareSigningService.proofDrafts, hasLength(1));
      expect(sessionStore.savedIntents, isEmpty);
      await tester.pump();

      await tester.tap(find.text('Get signature'));
      for (
        var i = 0;
        i < 20 &&
            find
                .byKey(const ValueKey('fake_keystone_signature_done'))
                .evaluate()
                .isEmpty;
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(
        find.byKey(const ValueKey('fake_keystone_signature_done')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('fake_keystone_signature_done')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump();

      expect(hardwareSigningService.broadcasts, hasLength(1));
      final failoverState = container.read(rpcEndpointFailoverProvider);
      expect(failoverState.isUsingFallback, isTrue);
      expect(
        failoverState.current.normalizedLightwalletdUrl,
        fallback.normalizedLightwalletdUrl,
      );
      final syncNotifier =
          container.read(syncProvider.notifier) as _FakeSwapSyncNotifier;
      expect(syncNotifier.restartCount, 1);
    },
  );

  testWidgets('hardware receive-ZEC swaps start without automatic signing', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _FakeSwapProvider();
    final depositSender = _FakeSwapDepositSender();
    final hardwareSigningService = _FakeSwapHardwareSigningService();
    final sessionStore = _FakeSwapPersistenceStore();

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        bootstrap: _hardwareBootstrap,
        swapProvider: swapProvider,
        depositSender: depositSender,
        hardwareSigningService: hardwareSigningService,
        sessionStore: sessionStore,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('swap_direction_externalToZec')),
    );
    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '8.5',
    );
    await _enterDestinationText(
      tester,
      '0x8617e340b3d01fa5f11f306f4090fd50e238070d',
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('swap_start_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_start_button')));
    await tester.pumpAndSettle();

    expect(depositSender.preflightRequests, isEmpty);
    expect(depositSender.requests, isEmpty);
    final quoteDestinations = swapProvider.requests.map(
      (request) => request.destination,
    );
    expect(quoteDestinations, contains('u1actualshieldedrecipient'));
    expect(
      quoteDestinations,
      isNot(contains(_hardwareBootstrap.initialAccountState.activeAddress)),
    );
    expect(swapProvider.startedQuotes, hasLength(1));
    expect(swapProvider.submittedDeposits, isEmpty);
    expect(sessionStore.savedIntents, hasLength(1));
    expect(
      sessionStore.savedIntents.single.status,
      isIn([
        SwapIntentStatus.awaitingExternalDeposit,
        SwapIntentStatus.processing,
      ]),
    );
    expect(hardwareSigningService.depositDrafts, isEmpty);
    expect(find.byKey(const ValueKey('swap_review_panel')), findsNothing);
    expect(find.byKey(const ValueKey('swap_zec_deposit_card')), findsNothing);
    expect(find.text('Sign ZEC deposit on Keystone'), findsNothing);
  });

  testWidgets('starting a ZEC swap ignores duplicate taps while in flight', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _DelayedStartSwapProvider();
    final depositSender = _FakeSwapDepositSender();
    final sessionStore = _FakeSwapPersistenceStore();

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        swapProvider: swapProvider,
        depositSender: depositSender,
        sessionStore: sessionStore,
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '1.5',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('swap_start_button')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('swap_start_button')));
    await tester.pump();
    expect(find.text('Sending'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('swap_start_button')));
    await tester.pump();

    expect(swapProvider.startedQuotes, hasLength(1));
    expect(depositSender.requests, isEmpty);

    swapProvider.completeStart();
    await tester.pumpAndSettle();

    expect(swapProvider.startedQuotes, hasLength(1));
    expect(depositSender.requests, hasLength(1));
    expect(swapProvider.submittedDeposits, hasLength(1));
  });

  /// Opens the review of a software ZEC swap or payment, ready to start.
  Future<(GoRouter, ProviderContainer)> openZecReview(
    WidgetTester tester, {
    required _FakeSwapProvider swapProvider,
    required _FakeSwapDepositSender depositSender,
    required _FakeSwapPersistenceStore sessionStore,
    bool payMode = false,
  }) async {
    await _setDesktopViewport(tester);
    final router = GoRouter(
      initialLocation: payMode ? '/pay' : '/swap',
      routes: [_swapRoute(), _payRoute(), _swapActivityRoute()],
    );
    await tester.pumpWidget(
      _routerHarness(
        router,
        swapProvider: swapProvider,
        depositSender: depositSender,
        sessionStore: sessionStore,
        seedSwapActivityFixtures: false,
      ),
    );
    await tester.pumpAndSettle();
    const recipient = '0x52908400098527886e0f7030069857d2e4169ee7';
    if (payMode) {
      await tester.enterText(
        find.byKey(const ValueKey('pay_amount_input')),
        '25',
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('pay_amount_continue_button')),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('pay_recipient_search_field')),
        recipient,
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('pay_select_recipient_button')),
      );
    } else {
      await tester.enterText(
        find.byKey(const ValueKey('swap_amount_field')),
        '1.5',
      );
      await _enterDestinationText(tester, recipient);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    }
    await tester.pumpAndSettle();
    return (
      router,
      ProviderScope.containerOf(
        tester.element(find.byType(MaterialApp)),
        listen: false,
      ),
    );
  }

  /// Taps the sidebar's Activity and returns the page shown after it.
  Future<String> tapSidebarActivity(
    WidgetTester tester,
    GoRouter router,
  ) async {
    await tester.tap(
      find.byKey(const ValueKey('sidebar_activity_button')),
      warnIfMissed: false,
    );
    await tester.pump();
    return router.routerDelegate.currentConfiguration.uri.path;
  }

  testWidgets('a starting swap locks every way out until it ends', (
    tester,
  ) async {
    final swapProvider = _DelayedStartSwapProvider();
    final depositSender = _FakeSwapDepositSender();
    final (router, _) = await openZecReview(
      tester,
      swapProvider: swapProvider,
      depositSender: depositSender,
      sessionStore: _FakeSwapPersistenceStore(),
    );
    final cancel = find.byKey(const ValueKey('swap_review_cancel_button'));
    expect(tester.widget<AppButton>(cancel).onPressed, isNotNull);
    expect(find.byType(AppBackLink), findsOneWidget);

    await tester.ensureVisible(find.byKey(const ValueKey('swap_start_button')));
    await tester.tap(find.byKey(const ValueKey('swap_start_button')));
    await tester.pump();
    expect(tester.widget<AppButton>(cancel).onPressed, isNull);
    expect(find.byType(AppBackLink), findsNothing);
    // Review is pushed over the composer, which keeps the path.
    expect(await tapSidebarActivity(tester, router), '/swap');
    expect(find.byType(SwapReviewScreen), findsOneWidget);

    swapProvider.completeStart();
    await tester.pumpAndSettle();
    expect(depositSender.requests, hasLength(1));
    expect(
      router.routerDelegate.currentConfiguration.uri.path,
      '/activity/swap/t1live-deposit',
    );
    expect(await tapSidebarActivity(tester, router), '/activity');
  });

  testWidgets('a swap that fails to start can be left again', (tester) async {
    final depositSender = _FakeSwapDepositSender();
    final (router, _) = await openZecReview(
      tester,
      swapProvider: _FailingStartSwapProvider(),
      depositSender: depositSender,
      sessionStore: _FakeSwapPersistenceStore(),
    );
    await tester.ensureVisible(find.byKey(const ValueKey('swap_start_button')));
    await tester.tap(find.byKey(const ValueKey('swap_start_button')));
    await tester.pumpAndSettle();
    expect(depositSender.requests, isEmpty);
    expect(find.byType(AppBackLink), findsOneWidget);
    final cancel = find.byKey(const ValueKey('swap_review_cancel_button'));
    await tester.ensureVisible(cancel);
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    expect(router.routerDelegate.currentConfiguration.uri.path, '/swap');
    expect(await tapSidebarActivity(tester, router), '/activity');
  });

  testWidgets('a starting payment locks every way out until it ends', (
    tester,
  ) async {
    final swapProvider = _DelayedStartSwapProvider();
    final depositSender = _FakeSwapDepositSender();
    final (router, _) = await openZecReview(
      tester,
      swapProvider: swapProvider,
      depositSender: depositSender,
      sessionStore: _FakeSwapPersistenceStore(),
      payMode: true,
    );
    final back = find.byKey(const ValueKey('pay_wizard_back_link'));
    final firstStep = find.byKey(const ValueKey('pay_wizard_step_back_0'));
    expect(back, findsOneWidget);
    expect(firstStep, findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('pay_confirm_button')));
    await tester.pump();
    expect(back, findsNothing);
    expect(firstStep, findsNothing);
    expect(find.byKey(const ValueKey('pay_wizard_step_back_1')), findsNothing);
    expect(await tapSidebarActivity(tester, router), '/pay');

    swapProvider.completeStart();
    await tester.pumpAndSettle();
    expect(depositSender.requests, hasLength(1));
    expect(
      router.routerDelegate.currentConfiguration.uri.path,
      '/activity/swap/t1live-deposit',
    );
    expect(await tapSidebarActivity(tester, router), '/activity');
  });

  for (final (moment, payMode) in [
    ('its fee is checked', false),
    ('the provider opens it', false),
    ('the provider opens it', true),
    ('it is saved', false),
  ]) {
    testWidgets('a ${payMode ? 'payment' : 'swap'} cancelled while $moment '
        'sends nothing', (tester) async {
      final fee = Completer<void>();
      final save = Completer<void>();
      final swapProvider = moment == 'the provider opens it'
          ? _DelayedStartSwapProvider()
          : _FakeSwapProvider();
      final depositSender = _FakeSwapDepositSender();
      final sessionStore = _FlakySaveSwapPersistenceStore();
      final (_, container) = await openZecReview(
        tester,
        swapProvider: swapProvider,
        depositSender: depositSender,
        sessionStore: sessionStore,
        payMode: payMode,
      );
      if (moment == 'its fee is checked') depositSender.holdPreflight = fee;
      if (moment == 'it is saved') sessionStore.holdSaves = save;
      final notifier = container.read(swapStateProvider.notifier);
      final started = notifier.startIntent();
      await tester.pump();

      // The screens are locked, so this stands for any other way out.
      notifier.cancelReviewQuote();
      fee.complete();
      save.complete();
      if (swapProvider is _DelayedStartSwapProvider) {
        swapProvider.completeStart();
      }
      expect(await started, isNull);
      await tester.pumpAndSettle();

      expect(depositSender.requests, isEmpty);
      expect(sessionStore.savedIntents, isEmpty);
      expect(container.read(swapStateProvider).intents, isEmpty);
      expect(container.read(swapStateProvider).startSubmitting, isFalse);
      expect(container.read(swapStateProvider).statusError, isNull);
    });
  }

  testWidgets('a swap started again after a cancel is sent once', (
    tester,
  ) async {
    final swapProvider = _DelayedStartSwapProvider();
    final depositSender = _FakeSwapDepositSender();
    final sessionStore = _FakeSwapPersistenceStore();
    final (_, container) = await openZecReview(
      tester,
      swapProvider: swapProvider,
      depositSender: depositSender,
      sessionStore: sessionStore,
    );
    final notifier = container.read(swapStateProvider.notifier);
    final first = notifier.startIntent();
    await tester.pump();
    notifier.cancelReviewQuote();
    await notifier.showReview();
    final second = notifier.startIntent();
    await tester.pump();
    expect(swapProvider.startedQuotes, hasLength(2));

    swapProvider.completeStart();
    expect(await first, isNull);
    expect(await second, isA<SwapStartedActivity>());
    await tester.pumpAndSettle();
    expect(depositSender.requests, hasLength(1));
    expect(sessionStore.savedIntents, hasLength(1));
  });

  testWidgets('account switch during a swap start drops the start', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    final swapProvider = _DelayedStartSwapProvider();
    final depositSender = _FakeSwapDepositSender();
    final sessionStore = _FakeSwapPersistenceStore();
    final accountNotifier = _FakeSwapAccountNotifier(
      _twoAccountBootstrap.initialAccountState,
    );

    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        bootstrap: _twoAccountBootstrap,
        accountNotifier: () => accountNotifier,
        swapProvider: swapProvider,
        depositSender: depositSender,
        sessionStore: sessionStore,
        seedSwapActivityFixtures: false,
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '1.5',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('swap_start_button')));
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
      listen: false,
    );
    await tester.tap(find.byKey(const ValueKey('swap_start_button')));
    await tester.pump();
    expect(swapProvider.startedQuotes, hasLength(1));

    await container.read(accountProvider.notifier).switchAccount('account-2');
    await tester.pump();
    swapProvider.completeStart();
    await tester.pumpAndSettle();

    // Before, account-1's ZEC was sent to a swap listed only on account-2's
    // screen and saved under neither account.
    expect(depositSender.requests, isEmpty);
    expect(container.read(swapStateProvider).intents, isEmpty);
    expect(sessionStore.intentsFor('account-1'), isEmpty);
    expect(sessionStore.intentsFor('account-2'), isEmpty);
  });

  List<SwapIntent> savedSwapPerAccount() => [
    _persistedIntent(
      id: 'account-one-swap',
      txHash: 'account-one-txid',
      accountUuid: 'account-1',
    ),
    _persistedIntent(
      id: 'account-two-swap',
      txHash: 'account-two-txid',
      accountUuid: 'account-2',
    ),
  ];

  List<String> ids(List<SwapIntent> intents) => [
    for (final intent in intents) intent.id,
  ];

  Future<ProviderContainer> pumpTwoAccountSwap(
    WidgetTester tester,
    _FakeSwapPersistenceStore sessionStore, {
    SwapProvider? swapProvider,
    SwapDepositSender? depositSender,
  }) async {
    await _setDesktopViewport(tester);
    final accountNotifier = _FakeSwapAccountNotifier(
      _twoAccountBootstrap.initialAccountState,
    );
    await tester.pumpWidget(
      _routerHarness(
        GoRouter(
          initialLocation: '/swap',
          routes: [_swapRoute(), _swapActivityRoute()],
        ),
        bootstrap: _twoAccountBootstrap,
        accountNotifier: () => accountNotifier,
        swapProvider: swapProvider,
        depositSender: depositSender,
        sessionStore: sessionStore,
        seedSwapActivityFixtures: false,
      ),
    );
    await tester.pumpAndSettle();
    return ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
      listen: false,
    );
  }

  Future<void> reviewAndTapStart(WidgetTester tester) async {
    await tester.enterText(
      find.byKey(const ValueKey('swap_amount_field')),
      '1.5',
    );
    await _enterDestinationText(
      tester,
      '0x52908400098527886e0f7030069857d2e4169ee7',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_review_button')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('swap_start_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('swap_start_button')));
    await tester.pumpAndSettle();
  }

  testWidgets('account switch before saved swaps load keeps them', (
    tester,
  ) async {
    final sessionStore = _DelayedLoadSwapPersistenceStore(
      delayedAccounts: {'account-1'},
      initialIntents: savedSwapPerAccount(),
    );
    final container = await pumpTwoAccountSwap(tester, sessionStore);

    await container.read(accountProvider.notifier).switchAccount('account-2');
    await tester.pumpAndSettle();

    expect(ids(sessionStore.intentsFor('account-1')), ['account-one-swap']);
    expect(ids(sessionStore.intentsFor('account-2')), ['account-two-swap']);
  });

  testWidgets('switching back and away while saved swaps load keeps them', (
    tester,
  ) async {
    final delayedAccounts = <String>{};
    final sessionStore = _DelayedLoadSwapPersistenceStore(
      delayedAccounts: delayedAccounts,
      initialIntents: savedSwapPerAccount(),
    );
    final container = await pumpTwoAccountSwap(tester, sessionStore);
    final accounts = container.read(accountProvider.notifier);

    await accounts.switchAccount('account-2');
    await tester.pumpAndSettle();
    delayedAccounts.add('account-1');
    await accounts.switchAccount('account-1');
    await tester.pumpAndSettle();
    // The screen still lists account-2's swap while account-1's load is held.
    expect(ids(container.read(swapStateProvider).intents), [
      'account-two-swap',
    ]);
    // A refresh in this window must not save that list for account-1. It
    // waits on the held load, so it cannot be awaited here.
    unawaited(
      container.read(swapStateProvider.notifier).refreshOpenIntentStatuses(),
    );
    await tester.pump();
    await accounts.switchAccount('account-2');
    await tester.pumpAndSettle();

    expect(ids(sessionStore.intentsFor('account-1')), ['account-one-swap']);
    expect(ids(sessionStore.intentsFor('account-2')), ['account-two-swap']);
  });

  testWidgets('a status refresh while saved swaps load keeps them', (
    tester,
  ) async {
    final sessionStore = _HeldRestoreSwapPersistenceStore(
      initialIntents: savedSwapPerAccount(),
    );
    final container = await pumpTwoAccountSwap(tester, sessionStore);
    final accounts = container.read(accountProvider.notifier);
    await accounts.switchAccount('account-2');
    await tester.pumpAndSettle();
    sessionStore.heldAccounts.add('account-1');
    await accounts.switchAccount('account-1');
    await tester.pumpAndSettle();
    expect(ids(container.read(swapStateProvider).intents), [
      'account-two-swap',
    ]);

    await container
        .read(swapStateProvider.notifier)
        .refreshOpenIntentStatuses();
    await tester.pumpAndSettle();

    expect(ids(sessionStore.intentsFor('account-1')), ['account-one-swap']);
  });

  testWidgets('a deposit recorded before saved swaps load keeps them', (
    tester,
  ) async {
    final sessionStore = _HeldRestoreSwapPersistenceStore(
      initialIntents: [
        ...savedSwapPerAccount(),
        _persistedIntent(
          id: 'account-one-other-swap',
          txHash: 'account-one-other-txid',
          accountUuid: 'account-1',
        ),
      ],
    );
    final container = await pumpTwoAccountSwap(tester, sessionStore);
    final accounts = container.read(accountProvider.notifier);
    final recorded = container
        .read(swapStateProvider)
        .intents
        .firstWhere((intent) => intent.id == 'account-one-swap');
    await accounts.switchAccount('account-2');
    await tester.pumpAndSettle();
    sessionStore.heldAccounts.add('account-1');
    await accounts.switchAccount('account-1');
    await tester.pumpAndSettle();

    await container
        .read(swapStateProvider.notifier)
        .recordHardwareDepositBroadcast(
          intent: recorded,
          broadcast: const SwapDepositBroadcastResult(
            txHash: 'recorded-deposit-txid',
            status: SwapDepositBroadcastStatus.broadcasted,
          ),
        );
    await tester.pumpAndSettle();

    final saved = sessionStore.intentsFor('account-1');
    expect(
      ids(saved),
      unorderedEquals(['account-one-swap', 'account-one-other-swap']),
    );
    expect(
      saved
          .firstWhere((intent) => intent.id == 'account-one-swap')
          .depositTxHash,
      'recorded-deposit-txid',
    );

    // The held restore read the saved swaps before the deposit was recorded.
    sessionStore.completeLoad('account-1');
    await tester.pumpAndSettle();
    String? txHash(List<SwapIntent> intents) => intents
        .firstWhere((intent) => intent.id == 'account-one-swap')
        .depositTxHash;
    expect(
      txHash(container.read(swapStateProvider).intents),
      'recorded-deposit-txid',
    );
    expect(
      txHash(sessionStore.intentsFor('account-1')),
      'recorded-deposit-txid',
    );
  });

  testWidgets(
    'a restore that read before a recorded deposit does not undo it',
    (tester) async {
      final sessionStore = _HeldRestoreSwapPersistenceStore(
        initialIntents: [
          ...savedSwapPerAccount(),
          _persistedIntent(
            id: 'account-one-other-swap',
            txHash: 'account-one-other-txid',
            accountUuid: 'account-1',
          ),
        ],
      );
      // Status checks stay pending, so no refresh re-reads the saved swaps.
      final container = await pumpTwoAccountSwap(
        tester,
        sessionStore,
        swapProvider: _PendingExternalDepositSwapProvider(
          statusGate: Completer<void>(),
        ),
      );
      final accounts = container.read(accountProvider.notifier);
      final notifier = container.read(swapStateProvider.notifier);
      final recorded = container
          .read(swapStateProvider)
          .intents
          .firstWhere((intent) => intent.id == 'account-one-swap');
      await accounts.switchAccount('account-2');
      await tester.pumpAndSettle();
      sessionStore.heldAccounts.add('account-1');
      await accounts.switchAccount('account-1');
      await tester.pumpAndSettle();
      await notifier.recordHardwareDepositBroadcast(
        intent: recorded,
        broadcast: const SwapDepositBroadcastResult(
          txHash: 'recorded-deposit-txid',
          status: SwapDepositBroadcastStatus.broadcasted,
        ),
      );

      // The restore's read is older than the recorded deposit. A save of the
      // list it loads must not drop the deposit.
      sessionStore.completeLoad('account-1');
      await tester.pump();
      await notifier.removeIntent('account-one-other-swap');
      await tester.pumpAndSettle();

      final saved = sessionStore.intentsFor('account-1');
      expect(ids(saved), ['account-one-swap']);
      expect(saved.single.depositTxHash, 'recorded-deposit-txid');
    },
  );

  testWidgets(
    'a deposit submitted for a stored swap keeps a save made while it waited',
    (tester) async {
      final sessionStore = _FakeSwapPersistenceStore(
        initialIntents: [
          ...savedSwapPerAccount(),
          _persistedIntent(
            id: 'account-two-other-swap',
            txHash: 'account-two-other-txid',
            accountUuid: 'account-2',
          ),
        ],
      );
      final swapProvider = _HeldSubmitDepositSwapProvider();
      final container = await pumpTwoAccountSwap(
        tester,
        sessionStore,
        swapProvider: swapProvider,
      );

      // Account 1 is on screen, so account 2's swap goes through the stored
      // path: load its swaps, call the provider, save.
      final submit = container
          .read(swapStateProvider.notifier)
          .submitDepositTransactionForIntent(
            intentId: 'account-two-swap',
            accountUuid: 'account-2',
            txHash: 'submitted-deposit-txid',
            broadcastStatus: SwapDepositBroadcastStatus.broadcasted,
          );
      await swapProvider.submitReached;

      // A status refresh of another of account 2's swaps saves while the
      // provider has not answered yet.
      await container
          .read(swapActivityTrackerProvider)
          .updateIntents(
            accountUuid: 'account-2',
            transform: (saved) => [
              for (final intent in saved)
                if (intent.id == 'account-two-other-swap')
                  intent.copyWith(depositTxHash: 'refreshed-txid')
                else
                  intent,
            ],
          );

      swapProvider.releaseSubmit();
      await submit;
      await tester.pumpAndSettle();

      String? txHash(String id) => sessionStore
          .intentsFor('account-2')
          .firstWhere((intent) => intent.id == id)
          .depositTxHash;
      expect(txHash('account-two-swap'), 'submitted-deposit-txid');
      expect(
        txHash('account-two-other-swap'),
        'refreshed-txid',
        reason: 'the older list the deposit loaded must not overwrite it',
      );
    },
  );

  testWidgets('a failed swap load does not erase saved swaps', (tester) async {
    final sessionStore = _FailingLoadSwapPersistenceStore(
      initialIntents: savedSwapPerAccount(),
    );
    final container = await pumpTwoAccountSwap(tester, sessionStore);
    final accounts = container.read(accountProvider.notifier);
    expect(container.read(swapStateProvider).intents, isEmpty);

    sessionStore.failLoads = false;
    await accounts.switchAccount('account-2');
    await tester.pumpAndSettle();
    await accounts.switchAccount('account-1');
    await tester.pumpAndSettle();

    expect(ids(sessionStore.intentsFor('account-1')), ['account-one-swap']);
    expect(ids(container.read(swapStateProvider).intents), [
      'account-one-swap',
    ]);
  });

  testWidgets('a swap started while saved swaps load is kept with them', (
    tester,
  ) async {
    final swapProvider = _FakeSwapProvider();
    final sessionStore = _HeldRestoreSwapPersistenceStore(
      initialIntents: savedSwapPerAccount(),
    )..heldAccounts.add('account-1');
    final container = await pumpTwoAccountSwap(
      tester,
      sessionStore,
      swapProvider: swapProvider,
      depositSender: _FakeSwapDepositSender(),
    );
    expect(container.read(swapStateProvider).intents, isEmpty);

    await reviewAndTapStart(tester);

    expect(swapProvider.startedQuotes, hasLength(1));
    final saved = ids(sessionStore.intentsFor('account-1'));
    expect(saved, hasLength(2));
    expect(saved.last, 'account-one-swap');

    sessionStore.completeLoad('account-1');
    await tester.pumpAndSettle();

    expect(ids(container.read(swapStateProvider).intents), saved);
    expect(ids(sessionStore.intentsFor('account-1')), saved);
  });

  testWidgets('a swap started after a failed load keeps saved swaps', (
    tester,
  ) async {
    final swapProvider = _FakeSwapProvider();
    final sessionStore = _FailingLoadSwapPersistenceStore(
      initialIntents: savedSwapPerAccount(),
    );
    final container = await pumpTwoAccountSwap(
      tester,
      sessionStore,
      swapProvider: swapProvider,
      depositSender: _FakeSwapDepositSender(),
    );
    expect(container.read(swapStateProvider).intents, isEmpty);
    sessionStore.failLoads = false;

    await reviewAndTapStart(tester);

    expect(swapProvider.startedQuotes, hasLength(1));
    final saved = ids(sessionStore.intentsFor('account-1'));
    expect(saved, hasLength(2));
    expect(saved.last, 'account-one-swap');
  });
}

// Shared modal card shadow (core/widgets/app_modal_card.dart appModalShadow).
const _figmaModalSurfaceShadows = [
  BoxShadow(color: Color(0x0F000000), offset: Offset(0, 2), blurRadius: 8),
  BoxShadow(color: Color(0x08000000), offset: Offset(0, -6), blurRadius: 12),
  BoxShadow(color: Color(0x14000000), offset: Offset(0, 14), blurRadius: 28),
];

/// Pumps the swap screen on a desktop viewport with no seeded activity, using
/// the given [_routerHarness] overrides, and returns its provider container.
Future<ProviderContainer> _pumpSwapScreen(
  WidgetTester tester, {
  required SwapProvider swapProvider,
  _FakeSwapPersistenceStore? sessionStore,
  ReserveOrchardAddress? loadShieldedAddress,
  ReserveSwapAddress? reserveSwapAddress,
  ReceiveReservationStore? reservationStore,
  NearSwapPrivacyNotifier Function()? nearSwapPrivacy,
  Future<bool?> Function(SwapIntent, SwapIntentSnapshot, DateTime)?
  onProviderSnapshot,
  AppBootstrapState? bootstrap,
  AccountNotifier Function()? accountNotifier,
  SwapDepositSender? depositSender,
  ({int chainTip, int scanned})? syncHeights,
  BigInt? ironwoodBalance,
}) async {
  await _setDesktopViewport(tester);
  await tester.pumpWidget(
    _routerHarness(
      GoRouter(
        initialLocation: '/swap',
        routes: [_swapRoute(), _swapActivityRoute()],
      ),
      bootstrap: bootstrap,
      accountNotifier: accountNotifier,
      depositSender: depositSender,
      seedSwapActivityFixtures: false,
      swapProvider: swapProvider,
      sessionStore: sessionStore,
      loadShieldedAddress: loadShieldedAddress,
      reserveSwapAddress: reserveSwapAddress,
      reservationStore: reservationStore,
      nearSwapPrivacy: nearSwapPrivacy,
      onProviderSnapshot: onProviderSnapshot,
      syncHeights: syncHeights,
      ironwoodBalance: ironwoodBalance,
    ),
  );
  await tester.pumpAndSettle();
  return ProviderScope.containerOf(tester.element(find.byType(SwapScreen)));
}

Widget _routerHarness(
  GoRouter router, {
  SwapProvider? swapProvider,
  SwapDepositSender? depositSender,
  SwapMaxAmountEstimator? maxAmountEstimator,
  SwapHardwareSigningService? hardwareSigningService,
  _FakeSwapPersistenceStore? sessionStore,
  BigInt? spendableBalance,
  BigInt? displaySpendableBalance,
  SpendableBalanceFreshness displaySpendableFreshness =
      SpendableBalanceFreshness.authoritative,
  Duration? statusPollInterval,
  Duration? priceRefreshInterval,
  ReserveOrchardAddress? loadShieldedAddress,
  bool useProductionStaging = false,
  ReserveSwapAddress? reserveSwapAddress,
  ReceiveReservationStore? reservationStore,
  bool seedSwapActivityFixtures = true,
  AppBootstrapState? bootstrap,
  AccountNotifier Function()? accountNotifier,
  NearSwapPrivacyNotifier Function()? nearSwapPrivacy,
  AddressBookRepository? addressBookRepository,
  RpcEndpointChainNameGetter? failoverChainNameGetter,
  RpcEndpointLatestBlockHeightGetter? failoverHeightGetter,
  List<rust_sync.TransactionInfo> recentTransactions = const [],
  PayDepositTransactionLoader? payDepositTransactionLoader,
  NetworkPrivacyState networkPrivacyState = const NetworkPrivacyState.off(),
  Future<List<int>> Function(List<int> pcztBytes)? ledgerSigner,
  LedgerOperationCanceller? ledgerCanceller,
  LedgerSignedOperationService? ledgerOperationService,
  Future<bool?> Function(SwapIntent, SwapIntentSnapshot, DateTime)?
  onProviderSnapshot,
  SwapActivityStore? activityStore,
  NetworkUpgradeWindowState? upgradeWindow,
  ({int chainTip, int scanned})? syncHeights,
  BigInt? ironwoodBalance,
  NearIntentsServiceStatus? serviceStatus,
  List<Override> overrides = const [],
}) {
  final fixtureIntents = seedSwapActivityFixtures
      ? _accountScopedSwapActivityFixtureIntents()
      : const <SwapIntent>[];
  final effectiveSessionStore =
      sessionStore ?? _FakeSwapPersistenceStore(initialIntents: fixtureIntents);
  return ProviderScope(
    overrides: [
      ...overrides,
      appBootstrapProvider.overrideWithValue(bootstrap ?? _bootstrap),
      nearIntentsServiceStatusProvider.overrideWith(
        () => FixtureServiceStatusNotifier(serviceStatus),
      ),
      if (upgradeWindow != null)
        networkUpgradeWindowProvider.overrideWithValue(upgradeWindow),
      networkPrivacyProvider.overrideWith(
        () => _FakeNetworkPrivacyNotifier(networkPrivacyState),
      ),
      addressBookRepositoryProvider.overrideWithValue(
        addressBookRepository ?? _FakeAddressBookRepository(),
      ),
      if (accountNotifier != null)
        accountProvider.overrideWith(accountNotifier),
      if (nearSwapPrivacy != null)
        nearSwapPrivacyProvider.overrideWith(nearSwapPrivacy),
      walletPirServerProvider.overrideWith(_NoWalletPirServers.new),
      syncProvider.overrideWith(
        () => _FakeSwapSyncNotifier(
          spendableBalance ?? BigInt.from(10000000000),
          displaySpendableBalance: displaySpendableBalance,
          displaySpendableFreshness: displaySpendableFreshness,
          recentTransactions: recentTransactions,
          chainTipHeight: syncHeights?.chainTip ?? 0,
          scannedHeight: syncHeights?.scanned ?? 0,
          ironwoodBalance: ironwoodBalance,
        ),
      ),
      payDepositTransactionLoaderProvider.overrideWithValue(
        payDepositTransactionLoader ??
            ({required accountUuid, required walletTxid}) async => null,
      ),
      receiveAddressServiceProvider.overrideWith(
        _FakeReceiveAddressService.new,
      ),
      if (!useProductionStaging)
        swapZecStagingAddressServiceProvider.overrideWith(
          (ref) => SwapZecStagingAddressService(
            reserveSwapAddress: reserveSwapAddress,
            reserveFreshOrchardAddress:
                loadShieldedAddress ??
                ({required accountUuid}) {
                  final receiveAddressService = ref.read(
                    receiveAddressServiceProvider,
                  );
                  return receiveAddressService.reserveOrchardAddress(
                    accountUuid: accountUuid,
                  );
                },
            reservations: SwapReceiveReservationService(
              store: (_) async =>
                  reservationStore ?? _FakeReceiveReservationStore(),
            ),
          ),
        ),
      swapIntentProvider.overrideWithValue(swapProvider ?? _FakeSwapProvider()),
      swapDepositSenderProvider.overrideWithValue(
        depositSender ?? _FakeSwapDepositSender(),
      ),
      swapMaxAmountEstimatorProvider.overrideWithValue(
        maxAmountEstimator ?? _FakeSwapMaxAmountEstimator(),
      ),
      swapHardwareSigningServiceProvider.overrideWithValue(
        hardwareSigningService ?? _FakeSwapHardwareSigningService(),
      ),
      if (ledgerSigner != null)
        ledgerPcztSignerProvider.overrideWithValue(
          (_, pcztBytes) => ledgerSigner(pcztBytes),
        ),
      if (ledgerCanceller != null)
        ledgerOperationCancellerProvider.overrideWithValue(ledgerCanceller),
      ledgerSignedOperationServiceProvider.overrideWithValue(
        ledgerOperationService ?? _FakeLedgerSignedOperationService(),
      ),
      swapActivityStoreProvider.overrideWithValue(
        activityStore ?? effectiveSessionStore,
      ),
      // These widget tests use an in-memory activity store, not a wallet database.
      // Durable private-swap hooks are covered by the service and registry tests.
      swapActivityTrackerProvider.overrideWith(
        (ref) => SwapActivityTracker(
          activityStore: activityStore ?? effectiveSessionStore,
          swapProvider: ref.read(swapIntentProvider),
          isTorEnabled: () => ref.read(networkPrivacyProvider).torEnabled,
          onRecordsChanged: () =>
              ref.read(swapActivityRecordsRevisionProvider.notifier).bump(),
          onProviderSnapshot: onProviderSnapshot,
        ),
      ),
      swapComposerPreferencesStoreProvider.overrideWithValue(
        effectiveSessionStore,
      ),
      paySelectedAssetStoreProvider.overrideWithValue(effectiveSessionStore),
      if (seedSwapActivityFixtures) ...[
        swapInitialIntentsProvider.overrideWithValue(fixtureIntents),
      ],
      if (priceRefreshInterval != null)
        swapPriceRefreshIntervalProvider.overrideWithValue(
          priceRefreshInterval,
        ),
      if (statusPollInterval != null)
        swapStatusPollIntervalProvider.overrideWithValue(statusPollInterval),
      // Always override the failover health probes so no test reaches real
      // FFI/network. The defaults report a non-matching chain, so fallback
      // health checks fail and failover stays inert unless a test opts in
      // with passing getters.
      rpcEndpointFailoverChainNameGetterProvider.overrideWithValue(
        failoverChainNameGetter ?? (_) async => 'inert-no-failover',
      ),
      rpcEndpointFailoverLatestBlockHeightGetterProvider.overrideWithValue(
        failoverHeightGetter ?? (_, _) async => BigInt.zero,
      ),
    ],
    child: MaterialApp.router(
      localizationsDelegates: appLocalizationsDelegates,
      routerConfig: router,
      builder: (context, child) {
        final media = MediaQuery.maybeOf(context);
        final themed = AppTheme(data: AppThemeData.light, child: child!);
        if (media == null) return themed;
        return MediaQuery(
          data: media.copyWith(disableAnimations: true),
          child: themed,
        );
      },
    ),
  );
}

GoRoute _swapRoute() {
  return GoRoute(
    path: '/swap',
    builder: (_, _) => const SwapScreen(),
    routes: [
      GoRoute(path: 'review', builder: (_, _) => const SwapReviewScreen()),
    ],
  );
}

GoRoute _payRoute() {
  return GoRoute(
    path: '/pay',
    builder: (_, state) {
      final args = state.extra;
      return PayScreen(
        preservePreparedComposer:
            args is PayComposerNavigationArgs && args.preservePreparedComposer,
      );
    },
  );
}

GoRoute _swapActivityRoute() {
  return GoRoute(
    path: '/activity',
    // The desktop ActivityScreen no longer renders the sync snapshot
    // directly; feed it through its injectable history loader instead, with
    // the fake sync notifier's seeded recentTransactions standing in for the
    // FFI-backed history the loader would fetch on a real device.
    builder: (_, _) => Consumer(
      builder: (context, ref, _) => ActivityScreen(
        historyLoader: (_) async =>
            ref.read(syncProvider).value?.recentTransactions ??
            const <rust_sync.TransactionInfo>[],
      ),
    ),
    routes: [
      GoRoute(
        path: 'swap/:swapId',
        builder: (_, state) => SwapActivityDetailScreen(
          swapIntentId: state.pathParameters['swapId'] ?? '',
          returnTarget: SwapActivityReturnTarget.fromQueryValue(
            state.uri.queryParameters[swapActivityReturnQueryKey],
          ),
          autoSignZecDeposit:
              state.uri.queryParameters[swapActivitySignQueryKey] ==
              swapActivitySignZecDepositValue,
        ),
      ),
    ],
  );
}

const _unusedZecDepositDisplayOrder =
    '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
const _unusedZecRefundDisplayOrder =
    'fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210';

/// A completed ZEC→USDC swap whose 0.0199 unused ZEC came back in the
/// transaction [_unusedZecRefundDisplayOrder] names.
SwapIntent _completedSwapWithUnusedZec({
  bool refundReported = true,
  DateTime? lastStatusCheckedAt,
}) => SwapIntent(
  id: 'swap-unused-zec',
  pair: 'ZEC -> USDC',
  sellAmount: '1.00 ZEC',
  receiveEstimate: '70 USDC',
  provider: 'NEAR Intents',
  status: SwapIntentStatus.complete,
  nextAction: 'Swap complete',
  direction: SwapDirection.zecToExternal,
  externalAsset: SwapAsset.usdc,
  depositAddress: 't1unused-zec',
  depositTxHash: _unusedZecDepositDisplayOrder,
  originChainTxHash: _unusedZecDepositDisplayOrder,
  originChainTxHashes: const [_unusedZecDepositDisplayOrder],
  // 1Click gives the hashes no role; the refund is listed second.
  destinationChainTxHashes: refundReported
      ? const ['0xdelivery', _unusedZecRefundDisplayOrder]
      : const ['0xdelivery'],
  destinationChainTxHash: '0xdelivery',
  providerSwapType: 'EXACT_OUTPUT',
  providerRefundInfo: refundReported ? _unusedZecRefundInfo : null,
  lastStatusCheckedAt: lastStatusCheckedAt,
  accountUuid: 'account-1',
  createdAt: DateTime.utc(2026, 5, 7, 10),
  completedAt: DateTime.utc(2026, 5, 7, 10, 5),
);

const _unusedZecRefundInfo = SwapProviderRefundInfo(
  depositedAmountText: '1.02 ZEC',
  refundedAmountText: '0.0199 ZEC',
);

/// What 1Click reports for [_completedSwapWithUnusedZec] once the refund is
/// sent.
SwapIntentSnapshot _unusedZecRefundSnapshot() => SwapIntentSnapshot(
  id: 't1unused-zec',
  providerLabel: 'NEAR Intents',
  pairText: '',
  sellAmountText: '',
  receiveEstimateText: '',
  status: SwapIntentStatus.complete,
  nextAction: 'Swap complete',
  depositInstruction: const SwapDepositInstruction(
    asset: SwapAsset.zec,
    address: 't1unused-zec',
  ),
  statusOnly: true,
  providerSwapType: 'EXACT_OUTPUT',
  originChainTxHashes: const [_unusedZecDepositDisplayOrder],
  destinationChainTxHashes: const ['0xdelivery', _unusedZecRefundDisplayOrder],
  providerRefundInfo: _unusedZecRefundInfo,
);

List<rust_sync.TransactionInfo> _unusedZecWalletTransactions() => [
  _sentZecTx(
    txidHex: swapChainTxidToWalletTxidHex(_unusedZecDepositDisplayOrder)!,
    zatoshi: BigInt.from(102000000),
  ),
  _receivedZecTx(
    txidHex: swapChainTxidToWalletTxidHex(_unusedZecRefundDisplayOrder)!,
    zatoshi: BigInt.from(1990000),
  ),
];

GoRoute _activityTransactionRoute() {
  return GoRoute(
    path: '/activity/tx/:txid',
    builder: (_, state) {
      final extra = state.extra;
      return ActivityTransactionStatusScreen(
        args: extra is ActivityTransactionStatusArgs
            ? extra
            : ActivityTransactionStatusArgs(
                txidHex: state.pathParameters['txid'] ?? '',
              ),
      );
    },
  );
}

List<SwapIntent> _accountScopedSwapActivityFixtureIntents() {
  return [
    for (final intent in swapActivityFixtureIntents)
      intent.copyWith(accountUuid: 'account-1'),
  ];
}

Widget _themeHarness(Widget child) {
  return _themeHarnessWithTheme(AppThemeData.light, child);
}

Widget _themeHarnessWithTheme(AppThemeData theme, Widget child) {
  return AppTheme(
    data: theme,
    child: LocalizedTestScope(child: child),
  );
}

/// Like [_themeHarness] but provides an [Overlay], which the shared review
/// primitives need: [ReviewListRow]'s help affordance always wraps its trailing
/// icon in an [AppTooltip], and [AppTooltip] requires an [Overlay] ancestor.
///
/// Uses [_OverlayHarness] so the hosted child reconciles across repeated
/// `pumpWidget` calls instead of being torn down and rebuilt (which would reset
/// any [State] between pumps).
Widget _themeHarnessWithOverlay(Widget child) {
  return AppTheme(
    data: AppThemeData.light,
    child: LocalizedTestScope(child: _OverlayHarness(child: child)),
  );
}

/// Hosts [child] inside an [Overlay] using a single, stable [OverlayEntry] that
/// is rebuilt whenever [child] changes, so widget [State] survives across
/// successive `pumpWidget` calls.
class _OverlayHarness extends StatefulWidget {
  const _OverlayHarness({required this.child});

  final Widget child;

  @override
  State<_OverlayHarness> createState() => _OverlayHarnessState();
}

class _OverlayHarnessState extends State<_OverlayHarness> {
  late final OverlayEntry _entry = OverlayEntry(builder: (_) => widget.child);

  @override
  void didUpdateWidget(_OverlayHarness oldWidget) {
    super.didUpdateWidget(oldWidget);
    _entry.markNeedsBuild();
  }

  @override
  Widget build(BuildContext context) {
    return Overlay(initialEntries: [_entry]);
  }
}

final _testShitAsset = SwapAsset.live(
  assetId: 'test-shit-sol',
  symbol: r'$SHIT',
  blockchain: 'sol',
  decimals: 6,
);

/// Asserts that one side of the redesigned [SwapReviewInfo] renders its
/// amount + symbol verbatim as a single serif text, inside a FittedBox that
/// scales it down to fit (no overflow, no digit compaction).
void _expectReviewInfoAmountFits(
  WidgetTester tester, {
  required Key sideKey,
  required String amountText,
}) {
  final sideFinder = find.byKey(sideKey);
  expect(sideFinder, findsOneWidget);
  final amountFinder = find.descendant(
    of: sideFinder,
    matching: find.text(amountText),
  );
  expect(amountFinder, findsOneWidget);
  expect(tester.widget<Text>(amountFinder).overflow, isNull);
  final fittedBox = find.ancestor(
    of: amountFinder,
    matching: find.byType(FittedBox),
  );
  expect(fittedBox, findsOneWidget);
  expect(tester.widget<FittedBox>(fittedBox).fit, BoxFit.scaleDown);

  final sideRect = tester.getRect(sideFinder);
  final amountRect = tester.getRect(amountFinder);
  expect(amountRect.left, greaterThanOrEqualTo(sideRect.left - 0.5));
  expect(amountRect.right, lessThanOrEqualTo(sideRect.right + 0.5));
}

Widget _reviewTestPage({
  required SwapDirection direction,
  required SwapAsset sellAsset,
  required SwapAsset receiveAsset,
  required String sellAmountText,
  required String receiveAmountText,
  ValueChanged<String>? onCopy,
  List<AddressBookContact> addressBookContacts = const [],
  String? userExternalContactId,
  bool payMode = false,
}) {
  final externalAsset = direction.sendsZec ? receiveAsset : sellAsset;
  return SwapReviewPageContent(
    onCopy: onCopy,
    addressBookContacts: addressBookContacts,
    userExternalContactId: userExternalContactId,
    quote: SwapQuote(
      direction: direction,
      sellAsset: sellAsset,
      receiveAsset: receiveAsset,
      externalAsset: externalAsset,
      sellAmount: 1,
      receiveAmount: 1,
      minimumReceiveAmount: 1,
      providerLabel: 'NEAR Intents',
      feeLabel: 'Included in shown rate',
      expiryLabel: '2hrs',
      depositInstruction: SwapDepositInstruction(
        asset: sellAsset,
        address: 't1testdepositaddress',
        expiresInLabel: '2hrs',
        reuseWarning: 'Do not reuse this address',
      ),
      sellAmountTextOverride: sellAmountText,
      receiveEstimateTextOverride: receiveAmountText,
      minimumReceiveTextOverride: receiveAmountText,
    ),
    addressPlan: SwapAddressPlan.fromUserInput(
      direction: direction,
      externalAsset: externalAsset,
      userExternalAddress: '0x52908400098527886e0f7030069857d2e4169ee7',
      walletZecAddress: 'u1wallet',
    ),
    expired: false,
    amountWarning: null,
    startError: null,
    payMode: payMode,
  );
}

Widget _statusTestPage({
  String title = 'Swap in progress...',
  SwapAsset payAsset = SwapAsset.usdc,
  SwapAsset receiveAsset = SwapAsset.zec,
  String payLabel = "You're paying",
  String receiveLabel = "You're receiving",
  String payDetailText = r'$110.24',
  String receiveDetailText = r'$110.24',
  String payAmountText = '999.99 USDC',
  String receiveAmountText = '0.251 ZEC',
  String statusLabel = 'Processing',
  int progressIndex = 0,
  Duration progressAdvanceInterval = const Duration(milliseconds: 520),
  SwapStatusBadgeKind badgeKind = SwapStatusBadgeKind.liveQuote,
  SwapStatusTab activeTab = SwapStatusTab.progress,
  bool paymentMode = false,
  bool showTabs = true,
  List<SwapStatusDetailRowData>? details,
}) {
  // The real screens host this content in the pane scroll scaffold; the
  // 800x600 test surface is shorter than the full progress page, so scroll
  // here too instead of overflowing the column.
  return SingleChildScrollView(
    child: SwapStatusPageContent(
      title: title,
      payAsset: payAsset,
      receiveAsset: receiveAsset,
      payLabel: payLabel,
      receiveLabel: receiveLabel,
      payDetailText: payDetailText,
      receiveDetailText: receiveDetailText,
      payAmountText: payAmountText,
      receiveAmountText: receiveAmountText,
      statusLabel: statusLabel,
      badgeKind: badgeKind,
      progressIndex: progressIndex,
      progressAdvanceInterval: progressAdvanceInterval,
      activeTab: activeTab,
      showTabs: showTabs,
      paymentMode: paymentMode,
      steps: const [
        SwapStatusStepData(
          title: 'USDC source deposit',
          state: SwapStatusStepState.pending,
          completeTitle: 'USDC Deposited',
          activeTitle: 'Depositing USDC...',
          pendingTitle: 'Deposit USDC',
          lastCheckedLabel: 'Last check: just now',
          description: 'Waiting for the source chain.',
        ),
        SwapStatusStepData(
          title: 'Deposit confirmation',
          state: SwapStatusStepState.pending,
          activeTitle: 'Deposit confirmation...',
          lastCheckedLabel: 'Last check: just now',
          description: 'Confirming the deposit.',
        ),
        SwapStatusStepData(
          title: 'Swap',
          state: SwapStatusStepState.pending,
          activeTitle: 'Swap...',
          lastCheckedLabel: 'Last check: just now',
          description: 'The provider is executing the swap route.',
        ),
        SwapStatusStepData(
          title: 'Send ZEC',
          state: SwapStatusStepState.pending,
          activeTitle: 'Send ZEC...',
          lastCheckedLabel: 'Last check: just now',
          description: 'Delivering ZEC.',
        ),
      ],
      details:
          details ??
          const [
            SwapStatusDetailRowData(
              label: 'USDC refund address',
              kind: SwapStatusDetailKind.refundAddress,
              value: '0x123kjhc ... 4x98g20',
            ),
            SwapStatusDetailRowData(
              label: 'Deposit USDC to',
              kind: SwapStatusDetailKind.depositAddress,
              value: '0x123kjhc ... 4x98g20',
            ),
            SwapStatusDetailRowData(
              label: 'Swap fee',
              kind: SwapStatusDetailKind.swapFee,
              value: 'Included in shown rate',
              help: true,
            ),
            SwapStatusDetailRowData(
              label: 'Slippage tolerance',
              kind: SwapStatusDetailKind.slippageTolerance,
              value: '0.25 USDC (0.5%)',
            ),
            SwapStatusDetailRowData(
              label: 'Guaranteed minimum',
              kind: SwapStatusDetailKind.guaranteedMinimum,
              value: '0.249 ZEC',
              help: true,
            ),
          ],
    ),
  );
}

SwapIntent _persistedIntent({
  required String id,
  required String? txHash,
  String? originChainTxHash,
  String? depositAddress,
  SwapIntentStatus status = SwapIntentStatus.processing,
  String? nextAction,
  String accountUuid = 'account-1',
}) {
  final effectiveNextAction = nextAction ?? status.name;
  return SwapIntent(
    id: id,
    pair: 'ZEC -> USDC',
    sellAmount: '1.5000 ZEC',
    receiveEstimate: '105.25 USDC',
    provider: 'NEAR Intents',
    status: status,
    nextAction: effectiveNextAction,
    direction: SwapDirection.zecToExternal,
    externalAsset: SwapAsset.usdc,
    depositAddress: depositAddress ?? id,
    depositMemo: 'memo-7',
    depositTxHash: txHash,
    originChainTxHash: originChainTxHash,
    providerQuoteId: 'quote-1',
    oneClickRecipient: '0x52908400098527886e0f7030069857d2e4169ee7',
    oneClickRefundTo: 'u1refund',
    accountUuid: accountUuid,
  );
}

SwapIntentSnapshot _statusSnapshot({required String id}) {
  return SwapIntentSnapshot(
    id: id,
    providerLabel: 'NEAR Intents',
    pairText: 'ZEC -> USDC',
    sellAmountText: '1.5000 ZEC',
    receiveEstimateText: '105.25 USDC',
    status: SwapIntentStatus.processing,
    nextAction: 'Swap is processing',
    depositInstruction: SwapDepositInstruction(
      asset: SwapAsset.zec,
      address: id,
      expiresInLabel: '07:12',
      reuseWarning: 'Do not reuse this address',
      memo: 'memo-7',
    ),
  );
}

SwapIntent _persistedExternalToZecIntent({
  required String id,
  required String stagingAddress,
}) {
  return SwapIntent(
    id: id,
    pair: 'USDC -> ZEC',
    sellAmount: '140.350000 USDC',
    receiveEstimate: '2.0000 ZEC',
    provider: 'NEAR Intents',
    status: SwapIntentStatus.awaitingExternalDeposit,
    nextAction: 'Waiting for the stored source-chain deposit',
    direction: SwapDirection.externalToZec,
    externalAsset: SwapAsset.usdc,
    depositAddress: id,
    depositMemo: 'memo-7',
    providerQuoteId: 'quote-1',
    oneClickRecipient: stagingAddress,
    oneClickRefundTo: '0xpersisted-refund',
  );
}

SwapIntent _persistedExternalToZecCompleteIntent({
  required String id,
  required String destinationChainTxHash,
}) {
  return SwapIntent(
    id: id,
    pair: 'USDC -> ZEC',
    sellAmount: '101.23 USDC',
    receiveEstimate: '4.12 ZEC',
    provider: 'NEAR Intents',
    status: SwapIntentStatus.complete,
    nextAction: 'Swap complete',
    direction: SwapDirection.externalToZec,
    externalAsset: SwapAsset.usdc,
    depositAddress: id,
    depositMemo: 'memo-7',
    providerQuoteId: 'quote-1',
    oneClickRecipient: 'u1wallet-receive',
    oneClickRefundTo: '0xpersisted-refund',
    destinationChainTxHash: destinationChainTxHash,
    accountUuid: 'account-1',
    createdAt: DateTime.utc(2026, 5, 7, 10),
    completedAt: DateTime.utc(2026, 5, 7, 10, 5),
  );
}

rust_sync.TransactionInfo _sentZecTx({
  required String txidHex,
  required BigInt zatoshi,
  BigInt? minedHeight,
}) {
  return rust_sync.TransactionInfo(
    txidHex: txidHex,
    minedHeight: minedHeight ?? BigInt.from(2000000),
    expiredUnmined: false,
    accountBalanceDelta: -zatoshi.toInt(),
    fee: BigInt.from(15000),
    feeState: rust_sync.TransactionFeeState.known,
    detailsComplete: true,
    provisional: false,
    amountIncludesFee: false,
    blockTime: BigInt.from(1800000000),
    isTransparent: false,
    txKind: 'sent',
    displayAmount: zatoshi,
    displayPool: 'shielded',
    createdTime: BigInt.from(1800000000),
  );
}

rust_sync.TransactionInfo _receivedZecTx({
  required String txidHex,
  required BigInt zatoshi,
}) {
  return rust_sync.TransactionInfo(
    txidHex: txidHex,
    minedHeight: BigInt.from(2000000),
    expiredUnmined: false,
    accountBalanceDelta: zatoshi.toInt(),
    fee: BigInt.zero,
    feeState: rust_sync.TransactionFeeState.notApplicable,
    detailsComplete: true,
    provisional: false,
    amountIncludesFee: false,
    blockTime: BigInt.from(1800000000),
    isTransparent: false,
    txKind: 'received',
    displayAmount: zatoshi,
    displayPool: 'shielded',
    createdTime: BigInt.from(1800000000),
  );
}

class _FakePathProviderPlatform extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  @override
  Future<String?> getApplicationSupportPath() async =>
      Directory.systemTemp.path;

  @override
  Future<String?> getTemporaryPath() async => Directory.systemTemp.path;
}

class _FakeSecureStoragePlatform extends FlutterSecureStoragePlatform
    with MockPlatformInterfaceMixin {
  _FakeSecureStoragePlatform(Map<String, String> seed)
    : _store = Map<String, String>.of(seed);

  final Map<String, String> _store;

  @override
  Future<String?> read({
    required String key,
    required Map<String, String> options,
  }) async => _store[key];

  @override
  Future<bool> containsKey({
    required String key,
    required Map<String, String> options,
  }) async => _store.containsKey(key);

  @override
  Future<Map<String, String>> readAll({
    required Map<String, String> options,
  }) async => Map<String, String>.of(_store);

  @override
  Future<void> write({
    required String key,
    required String value,
    required Map<String, String> options,
  }) async {
    _store[key] = value;
  }

  @override
  Future<void> delete({
    required String key,
    required Map<String, String> options,
  }) async {
    _store.remove(key);
  }

  @override
  Future<void> deleteAll({required Map<String, String> options}) async {
    _store.clear();
  }
}

class _DepositSendRequest {
  const _DepositSendRequest({
    required this.accountUuid,
    required this.depositAddress,
    required this.sellAmountText,
    required this.sellAmountBaseUnits,
  });

  final String accountUuid;
  final String depositAddress;
  final String sellAmountText;
  final BigInt? sellAmountBaseUnits;
}

Future<void> _setDesktopViewport(WidgetTester tester) async {
  await _setViewport(tester, const Size(1512, 982));
}

Future<void> _sendShortcut(
  WidgetTester tester,
  LogicalKeyboardKey modifier,
  LogicalKeyboardKey key,
) async {
  await tester.sendKeyDownEvent(modifier);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(modifier);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 250));
}

Future<void> _openActivitySurface(WidgetTester tester) async {
  final context = tester.element(find.byType(AppDesktopShell).first);
  GoRouter.of(context).go('/activity');
  await _pumpUntilPresent(
    tester,
    find.byKey(const ValueKey('activity_screen_title_row')),
  );
  await tester.pump(const Duration(milliseconds: 250));
  await _pumpUntilAbsent(
    tester,
    find.byKey(const ValueKey('swap_compact_ticket')),
  );
}

Future<void> _openSwapSurface(WidgetTester tester) async {
  final context = tester.element(find.byType(AppDesktopShell).first);
  GoRouter.of(context).go('/swap');
  await _pumpUntilPresent(
    tester,
    find.byKey(const ValueKey('swap_compact_ticket')),
  );
}

Future<void> _openActivityDetail(WidgetTester tester, String intentId) async {
  await _closeActivityDetail(tester);
  final context = tester.element(find.byType(AppDesktopShell).first);
  GoRouter.of(context).go(
    swapActivityDetailUri(
      intentId: intentId,
      returnTarget: SwapActivityReturnTarget.activity,
    ).toString(),
  );
  await _pumpUntilPresent(
    tester,
    find.byKey(const ValueKey('swap_activity_detail_page')),
  );
}

Future<void> _closeActivityDetail(WidgetTester tester) async {
  final page = find.byKey(const ValueKey('swap_activity_detail_page'));
  if (page.evaluate().isEmpty) return;
  final context = tester.element(find.byType(AppDesktopShell).first);
  GoRouter.of(context).go('/activity');
  await _pumpUntilAbsent(
    tester,
    find.byKey(const ValueKey('swap_activity_detail_page')),
  );
}

Future<void> _pumpUntilPresent(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    if (finder.evaluate().isNotEmpty) return;
  }
}

Future<void> _pumpUntilAbsent(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    if (finder.evaluate().isEmpty) return;
  }
}

Future<void> _openSwapStatusDetails(
  WidgetTester tester, {
  bool expand = false,
}) async {
  final tab = find.byKey(const ValueKey('swap_status_tab_details'));
  await tester.ensureVisible(tab);
  await tester.pumpAndSettle();
  await tester.tap(tab);
  await tester.pumpAndSettle();
  if (!expand) return;

  final moreDetails = find.text('More details');
  if (moreDetails.evaluate().isEmpty) return;
  await tester.ensureVisible(moreDetails);
  await tester.pumpAndSettle();
  await tester.tap(moreDetails);
  await tester.pumpAndSettle();
}

Future<void> _setViewport(WidgetTester tester, Size size) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() async {
    await tester.binding.setSurfaceSize(null);
  });
}

final _bootstrap = AppBootstrapState(
  initialLocation: '/swap',
  initialAccountState: const AccountState(
    accounts: [AccountInfo(uuid: 'account-1', name: 'Account 1', order: 0)],
    activeAccountUuid: 'account-1',
    activeAddress: 'u1swapaddress',
  ),
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: 'main',
  rpcEndpointConfig: _fixedRpcEndpoint(),
  themeMode: ThemeMode.system,
  privacyModeEnabled: false,
  isPasswordConfigured: true,
  isUnlocked: true,
  passwordRotationRecoveryFailed: false,
);

final _privacyModeBootstrap = AppBootstrapState(
  initialLocation: '/swap',
  initialAccountState: const AccountState(
    accounts: [AccountInfo(uuid: 'account-1', name: 'Account 1', order: 0)],
    activeAccountUuid: 'account-1',
    activeAddress: 'u1swapaddress',
  ),
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: 'main',
  rpcEndpointConfig: _fixedRpcEndpoint(),
  themeMode: ThemeMode.system,
  privacyModeEnabled: true,
  isPasswordConfigured: true,
  isUnlocked: true,
  passwordRotationRecoveryFailed: false,
);

final _twoAccountBootstrap = AppBootstrapState(
  initialLocation: '/swap',
  initialAccountState: const AccountState(
    accounts: [
      AccountInfo(uuid: 'account-1', name: 'Primary', order: 0),
      AccountInfo(uuid: 'account-2', name: 'Trading', order: 1),
    ],
    activeAccountUuid: 'account-1',
    activeAddress: 'u1accountone',
  ),
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: 'main',
  rpcEndpointConfig: _fixedRpcEndpoint(),
  themeMode: ThemeMode.system,
  privacyModeEnabled: false,
  isPasswordConfigured: true,
  isUnlocked: true,
  passwordRotationRecoveryFailed: false,
);

final _hardwareBootstrap = AppBootstrapState(
  initialLocation: '/swap',
  initialAccountState: const AccountState(
    accounts: [
      AccountInfo(
        uuid: 'account-1',
        name: 'Keystone',
        order: 0,
        isHardware: true,
      ),
    ],
    activeAccountUuid: 'account-1',
    activeAddress: 'u1swapaddress',
  ),
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: 'main',
  rpcEndpointConfig: _fixedRpcEndpoint(),
  themeMode: ThemeMode.system,
  privacyModeEnabled: false,
  isPasswordConfigured: true,
  isUnlocked: true,
  passwordRotationRecoveryFailed: false,
);

final _vaultHardwareBootstrap = AppBootstrapState(
  initialLocation: '/swap',
  initialAccountState: const AccountState(
    accounts: [
      AccountInfo(
        uuid: 'account-1',
        name: 'Vault',
        order: 0,
        isHardware: true,
        hardwareSignerKind: HardwareSignerKind.vault,
        zip32AccountIndex: 0,
      ),
    ],
    activeAccountUuid: 'account-1',
    activeAddress: 'u1swapaddress',
  ),
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: 'main',
  rpcEndpointConfig: _fixedRpcEndpoint(),
  themeMode: ThemeMode.system,
  privacyModeEnabled: false,
  isPasswordConfigured: true,
  isUnlocked: true,
  passwordRotationRecoveryFailed: false,
);

class _FakeVaultPayment implements VaultPayment {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeVaultDepositService implements SwapVaultDepositService {
  _FakeVaultDepositService({
    this.dieAfterBroadcast = false,
    this.releaseSucceeds = true,
    this.broadcastError,
    this.onBroadcast,
    List<VaultDepositAttemptState> attempts = const [],
  }) : _attempts = [...attempts];

  /// Thrown instead of a broadcast result.
  final Object? broadcastError;

  /// Runs as the signed deposit is handed over to be sent.
  final VoidCallback? onBroadcast;

  /// What the shared proposal release reports.
  final bool releaseSucceeds;

  /// The network accepts the deposit but the app dies before the broadcast
  /// result returns to Dart.
  final bool dieAfterBroadcast;

  /// Rust's answers to [attempt], in order; closed once they run out.
  final List<VaultDepositAttemptState> _attempts;
  final calls = <String>[];
  final attemptChecks = <String>[];
  final acknowledged = <String>[];
  var settled = false;
  var _broadcasted = false;
  String? attemptTxidOverride;
  final _deposit = SwapVaultDeposit(
    accountUuid: 'account-1',
    proposalId: BigInt.one,
    sendFlowId: 'vault-flow',
    needsSaplingParams: false,
  );

  @override
  Future<SwapVaultDeposit> propose({
    required String accountUuid,
    required SwapIntent intent,
  }) async {
    calls.add('propose');
    return _deposit;
  }

  @override
  VaultPaymentOpener opener(
    SwapVaultDeposit deposit, {
    required String intentId,
  }) => (_) async {
    expect(intentId, 't1live-deposit');
    calls.add('open');
    return _FakeVaultPayment();
  };

  @override
  Future<bool> release(
    SwapVaultDeposit deposit, {
    VaultPayment? payment,
  }) async {
    calls.add('release');
    return releaseSucceeds;
  }

  @override
  Future<String> depositTxid(VaultPayment payment) async => 'vault-txid';

  @override
  Future<SwapHardwareBroadcastResult> broadcast({
    required SwapVaultDeposit deposit,
    required VaultPayment payment,
    required String intentId,
    SaplingParamsStatus? saplingParams,
  }) async {
    calls.add('broadcast');
    onBroadcast?.call();
    settled = true;
    final error = broadcastError;
    if (error != null) throw error;
    if (dieAfterBroadcast) {
      return Completer<SwapHardwareBroadcastResult>().future;
    }
    _broadcasted = true;
    return const SwapHardwareBroadcastResult(
      txHash: 'vault-txid',
      status: 'broadcasted',
    );
  }

  @override
  Future<VaultDepositAttempt> attempt(String intentId) async {
    attemptChecks.add(intentId);
    final state = _attempts.isEmpty
        ? (_broadcasted
              ? VaultDepositAttemptState.result
              : VaultDepositAttemptState.closed)
        : _attempts.removeAt(0);
    return VaultDepositAttempt(
      state: state,
      txid: state == VaultDepositAttemptState.closed
          ? null
          : attemptTxidOverride ?? 'vault-txid',
      status: state == VaultDepositAttemptState.result ? 'broadcasted' : null,
      notices: const [],
    );
  }

  @override
  Future<void> acknowledge(String intentId, String txid) async {
    acknowledged.add(intentId);
    _broadcasted = false;
  }
}

final _ledgerHardwareBootstrap = AppBootstrapState(
  initialLocation: '/swap',
  initialAccountState: const AccountState(
    accounts: [
      AccountInfo(
        uuid: 'account-1',
        name: 'Ledger',
        order: 0,
        isHardware: true,
        hardwareSignerKind: HardwareSignerKind.ledger,
      ),
    ],
    activeAccountUuid: 'account-1',
    activeAddress: 'u1swapaddress',
  ),
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: 'main',
  rpcEndpointConfig: _fixedRpcEndpoint(),
  themeMode: ThemeMode.system,
  privacyModeEnabled: false,
  isPasswordConfigured: true,
  isUnlocked: true,
  passwordRotationRecoveryFailed: false,
);

Future<void> _enterDestinationText(WidgetTester tester, String value) async {
  final field = find.byKey(const ValueKey('swap_destination_field'));
  if (field.evaluate().isEmpty) {
    await tester.tap(find.byKey(const ValueKey('swap_address_summary')));
    await tester.pumpAndSettle();
  }
  await tester.enterText(field, value);
  await tester.tap(find.byKey(const ValueKey('swap_address_update_button')));
  await tester.pumpAndSettle();
}

String _depositExpiryLabelPlainText(WidgetTester tester) {
  final expiry = find.byKey(const ValueKey('swap_deposit_expiry_label'));
  final parts = tester
      .widgetList<Text>(
        find.descendant(of: expiry, matching: find.byType(Text)),
      )
      .map((text) => text.data ?? text.textSpan?.toPlainText() ?? '')
      .where((text) => text.isNotEmpty)
      .toList();
  return parts.join(' ');
}

String _destinationSummaryText(WidgetTester tester) {
  final finder = find.byKey(const ValueKey('swap_destination_value'));
  if (finder.evaluate().isEmpty) return '';
  // The chip renders a plain Text for addresses and a ContactNameInline
  // (with a Text descendant) for matched contacts.
  final widget = finder.evaluate().first.widget;
  final text = widget is Text
      ? (widget.data ?? '')
      : (tester
                .widget<Text>(
                  find.descendant(
                    of: finder.first,
                    matching: find.byType(Text),
                  ),
                )
                .data ??
            '');
  return text.startsWith('Add ') ? '' : text;
}

Finder _tooltipWithMessage(String message) {
  return find.byWidgetPredicate(
    (widget) => widget is Tooltip && widget.message == message,
  );
}

String _fieldText(WidgetTester tester, String keyValue) {
  final editable = tester.widget<EditableText>(
    find.descendant(
      of: find.byKey(ValueKey(keyValue)),
      matching: find.byType(EditableText),
    ),
  );
  return editable.controller.text;
}

// Swap fixtures either keep failover inert or opt in to a fixed primary and
// fallback explicitly. Automatic selection has separate transport coverage.
RpcEndpointConfig _fixedRpcEndpoint() => defaultRpcEndpointConfig(
  'main',
).copyWith(presetId: kManualUsRpcEndpointPresetId);
