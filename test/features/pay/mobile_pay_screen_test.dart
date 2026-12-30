@Tags(['mobile'])
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:zcash_wallet/src/services/qr_scanner.dart';
import 'package:zcash_wallet/src/features/address_scan/widgets/mobile_address_scan_card.dart';
import 'package:zcash_wallet/src/features/swap/domain/near_intents_service_status.dart';
import 'package:zcash_wallet/src/features/swap/providers/near_intents_service_status_provider.dart';
import '../swap/support/service_status_fixture.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/profile_pictures.dart';
import 'package:zcash_wallet/src/core/privacy/privacy_mask.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/features/address_book/models/address_book_contact.dart';
import 'package:zcash_wallet/src/features/address_book/providers/address_book_provider.dart';
import 'package:zcash_wallet/src/features/pay/models/pay_recent_recipients.dart';
import 'package:zcash_wallet/src/features/pay/screens/mobile/mobile_pay_screen.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_models.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_state_provider.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_zec_staging_address_service.dart';
import 'package:zcash_wallet/src/features/swap/screens/mobile/mobile_swap_review_screen.dart';
import 'package:zcash_wallet/src/features/swap/widgets/mobile/mobile_swap_asset_selector_modal.dart';
import 'package:zcash_wallet/src/features/swap/widgets/mobile/mobile_swap_slippage_stepper_modal.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';

import '../../fakes/fake_sync_notifier.dart';
import '../../support/full_text_expectations.dart';
import '../../support/widget_test_viewport.dart';
import '../../support/app_test_fonts.dart';
import '../../support/test_l10n.dart';
import '../swap/support/static_near_intents_swap_provider.dart';

const _accountState = AccountState(
  accounts: [
    AccountInfo(
      uuid: 'account-1',
      name: 'Account1',
      order: 0,
      profilePictureId: kDefaultProfilePictureId,
    ),
  ],
  activeAccountUuid: 'account-1',
  activeAddress: 'u1payaddress',
);

AppBootstrapState _bootstrap({bool privacyMode = false}) => AppBootstrapState(
  initialLocation: '/pay',
  initialAccountState: _accountState,
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: 'main',
  rpcEndpointConfig: defaultRpcEndpointConfig('main'),
  themeMode: ThemeMode.dark,
  privacyModeEnabled: privacyMode,
  isPasswordConfigured: true,
  isUnlocked: true,
  passwordRotationRecoveryFailed: false,
);

Widget _app({
  NearIntentsServiceStatus? serviceStatus,
  bool preservePreparedComposer = false,
  bool usePreparedComposer = false,
  SyncState? syncState,
  bool oneTimeZecAddress = false,
  bool privacyMode = false,
  SwapProvider swapProvider = const StaticNearIntentsSwapProvider(),
}) {
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(
        _bootstrap(privacyMode: privacyMode),
      ),
      if (oneTimeZecAddress)
        swapUsesOneTimeAddressProvider.overrideWithValue(true),
      nearIntentsServiceStatusProvider.overrideWith(
        () => FixtureServiceStatusNotifier(serviceStatus),
      ),
      if (!usePreparedComposer)
        swapIntentProvider.overrideWithValue(swapProvider),
      if (usePreparedComposer)
        swapStateProvider.overrideWith(_PreparedPayNotifier.new),
      syncProvider.overrideWith(
        () => FakeSyncNotifier(
          syncState ??
              SyncState(
                accountUuid: 'account-1',
                hasAccountScopedData: true,
                orchardBalance: BigInt.from(14_312_000_000),
                spendableBalance: BigInt.from(14_312_000_000),
                totalBalance: BigInt.from(14_312_000_000),
              ),
        ),
      ),
    ],
    child: MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      home: AppTheme(
        data: AppThemeData.dark,
        child: MobilePayScreen(
          preservePreparedComposer: preservePreparedComposer,
        ),
      ),
    ),
  );
}

class _FailingPricesSwapProvider extends StaticNearIntentsSwapProvider {
  var failing = true;

  @override
  Future<SwapPricingSnapshot> loadPricingSnapshot({
    bool forceRefresh = false,
  }) async {
    if (failing) throw StateError('token list failed');
    return super.loadPricingSnapshot(forceRefresh: forceRefresh);
  }
}

class _PreparedPayNotifier extends SwapNotifier {
  @override
  SwapState build() => const SwapState(
    direction: SwapDirection.zecToExternal,
    quoteMode: SwapQuoteMode.exactOutput,
    amountText: '',
    receiveAmountText: '25',
    destinationText: 'So11111111111111111111111111111111111111112',
    externalAsset: SwapAsset.sol,
    reviewVisible: false,
    intents: [],
    payMode: true,
  );
}

class _DelayedPayReviewNotifier extends SwapNotifier {
  _DelayedPayReviewNotifier({this.fail = false});

  final bool fail;
  final Completer<void> _quoteCompleter = Completer<void>();
  int _requestGeneration = 0;

  @override
  SwapState build() => const SwapState(
    direction: SwapDirection.zecToExternal,
    quoteMode: SwapQuoteMode.exactOutput,
    amountText: '0.025',
    receiveAmountText: '10',
    destinationText: '0x1111111111111111111111111111111111111111',
    externalAsset: SwapAsset.usdc,
    reviewVisible: false,
    intents: [],
    payMode: true,
  );

  @override
  Future<void> showReview({bool preserveCurrentReview = false}) async {
    final generation = ++_requestGeneration;
    state = state.copyWith(
      reviewVisible: false,
      quoteLoading: true,
      clearReview: true,
      clearQuoteError: true,
    );
    await _quoteCompleter.future;
    if (generation != _requestGeneration) return;

    if (fail) {
      state = state.copyWith(
        reviewVisible: false,
        quoteLoading: false,
        quoteError: const SwapLiteralMessage(
          'Unable to fetch a quote. Try again.',
        ),
        clearReview: true,
      );
      return;
    }

    state = state.copyWith(
      reviewVisible: true,
      reviewQuote: SwapQuote.estimate(
        direction: SwapDirection.zecToExternal,
        externalAsset: SwapAsset.usdc,
        mode: SwapQuoteMode.exactOutput,
        amount: 10,
        externalPerZec: 400,
      ),
      reviewAddressPlan: const SwapAddressPlan(
        direction: SwapDirection.zecToExternal,
        externalAsset: SwapAsset.usdc,
        userExternalAddress: '0x1111111111111111111111111111111111111111',
        walletZecAddress: 'u1payreview',
        oneClickRecipient: '0x1111111111111111111111111111111111111111',
        oneClickRefundTo: 'u1payreview',
      ),
      reviewAccountUuid: 'account-1',
      quoteLoading: false,
      clearQuoteError: true,
    );
  }

  @override
  void cancelReviewQuote() {
    _requestGeneration++;
    state = state.copyWith(
      reviewVisible: false,
      quoteLoading: false,
      clearReview: true,
      clearQuoteError: true,
    );
  }

  void completeQuote() => _quoteCompleter.complete();

  bool get quoteLoading => state.quoteLoading;
  bool get reviewVisible => state.reviewVisible;
}

class _RefreshFailPayReviewNotifier extends SwapNotifier {
  var _reviewRequestCount = 0;
  bool preserveCurrentReviewRequested = false;

  @override
  SwapState build() => const SwapState(
    direction: SwapDirection.zecToExternal,
    quoteMode: SwapQuoteMode.exactOutput,
    amountText: '0.025',
    receiveAmountText: '10',
    destinationText: '0x1111111111111111111111111111111111111111',
    externalAsset: SwapAsset.usdc,
    reviewVisible: false,
    intents: [],
    payMode: true,
  );

  @override
  Future<void> showReview({bool preserveCurrentReview = false}) async {
    _reviewRequestCount++;
    if (_reviewRequestCount == 1) {
      state = state.copyWith(
        reviewVisible: true,
        reviewQuote: SwapQuote.estimate(
          direction: SwapDirection.zecToExternal,
          externalAsset: SwapAsset.usdc,
          mode: SwapQuoteMode.exactOutput,
          amount: 10,
          externalPerZec: 400,
          quoteExpiresAt: DateTime.now().add(const Duration(seconds: 4)),
        ),
        reviewAddressPlan: const SwapAddressPlan(
          direction: SwapDirection.zecToExternal,
          externalAsset: SwapAsset.usdc,
          userExternalAddress: '0x1111111111111111111111111111111111111111',
          walletZecAddress: 'u1payreview',
          oneClickRecipient: '0x1111111111111111111111111111111111111111',
          oneClickRefundTo: 'u1payreview',
        ),
        reviewAccountUuid: 'account-1',
        quoteLoading: false,
        clearQuoteError: true,
      );
      return;
    }

    preserveCurrentReviewRequested = preserveCurrentReview;
    state = state.copyWith(
      reviewVisible: false,
      quoteLoading: false,
      quoteError: const SwapLiteralMessage(
        'Unable to fetch a quote. Try again.',
      ),
      clearReview: true,
    );
  }
}

const _torBlockedPayMessage =
    'Pay is unavailable over Tor because the service blocked this '
    'connection.\nTurn off Tor in Settings to pay.';

class _TorBlockablePayNotifier extends SwapNotifier {
  @override
  SwapState build() => const SwapState(
    direction: SwapDirection.zecToExternal,
    quoteMode: SwapQuoteMode.exactOutput,
    amountText: '0.025',
    receiveAmountText: '10',
    destinationText: '0x1111111111111111111111111111111111111111',
    externalAsset: SwapAsset.usdc,
    reviewVisible: false,
    intents: [],
    payMode: true,
  );

  void blockTokenListOverTor() {
    state = state.copyWith(
      supportedAssetsError: const SwapFailureMessage(
        SwapFailureOperation.tokenList,
        SwapFailureCategory.torBlocked,
        surface: SwapFailureSurface.pay,
      ),
    );
  }
}

/// Standard quotes fail for lack of liquidity, as 1Click does when only the
/// confidential route can fill the amount.
class _NoStandardLiquidityPayNotifier extends SwapNotifier {
  int confidentialReviews = 0;

  @override
  SwapState build() => const SwapState(
    direction: SwapDirection.zecToExternal,
    quoteMode: SwapQuoteMode.exactOutput,
    amountText: '0.025',
    receiveAmountText: '10',
    destinationText: '0x1111111111111111111111111111111111111111',
    externalAsset: SwapAsset.usdc,
    reviewVisible: false,
    intents: [],
    payMode: true,
  );

  @override
  Future<void> showReview({bool preserveCurrentReview = false}) async {
    if (state.confidential) {
      confidentialReviews++;
      return;
    }
    state = state.copyWith(
      quoteError: const SwapNotice(SwapNoticeKind.noQuoteForAmount),
      quoteNoLiquidity: true,
    );
  }
}

Widget _routedPayApp(
  GoRouter router,
  SwapNotifier notifier, {
  List<AddressBookContact> contacts = const [],
  AddressBookRepository? addressBookRepository,
}) {
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(_bootstrap()),
      addressBookRepositoryProvider.overrideWithValue(
        addressBookRepository ?? _FakeAddressBookRepository(contacts),
      ),
      swapStateProvider.overrideWith(() => notifier),
      syncProvider.overrideWith(
        () => FakeSyncNotifier(
          SyncState(
            accountUuid: 'account-1',
            hasAccountScopedData: true,
            orchardBalance: BigInt.from(14_312_000_000),
            spendableBalance: BigInt.from(14_312_000_000),
            totalBalance: BigInt.from(14_312_000_000),
          ),
        ),
      ),
    ],
    child: MaterialApp.router(
      localizationsDelegates: appLocalizationsDelegates,
      routerConfig: router,
      builder: (context, child) => AppTheme(
        data: AppThemeData.dark,
        child: child ?? const SizedBox.shrink(),
      ),
    ),
  );
}

class _FakeAddressBookRepository implements AddressBookRepository {
  _FakeAddressBookRepository(this.contacts);

  final List<AddressBookContact> contacts;

  @override
  Future<List<AddressBookContact>> loadContacts() async => [...contacts];

  @override
  Future<void> saveContacts(List<AddressBookContact> contacts) async {}
}

class _DelayedAddressBookRepository implements AddressBookRepository {
  final _contacts = Completer<List<AddressBookContact>>();

  void complete(List<AddressBookContact> contacts) {
    _contacts.complete(contacts);
  }

  @override
  Future<List<AddressBookContact>> loadContacts() => _contacts.future;

  @override
  Future<void> saveContacts(List<AddressBookContact> contacts) async {}
}

Future<void> _setMobileViewport(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  setUpAll(loadAppTestFonts);
  testWidgets(
    'service notice keeps mobile Pay usable with multiple windows and keyboard',
    (tester) async {
      await _setMobileViewport(tester, const Size(320, 568));
      addTearDown(tester.view.resetViewInsets);
      tester.view.viewInsets = const FakeViewPadding(bottom: 216);
      await tester.pumpWidget(
        _app(
          serviceStatus: serviceStatusFixture(windows: 5),
          usePreparedComposer: true,
          preservePreparedComposer: true,
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find
            .byKey(const ValueKey('near_intents_service_notice_ok'))
            .hitTestable(),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('near_intents_service_notice_ok')),
      );
      await tester.pumpAndSettle();
      expect(
        find
            .byKey(const ValueKey('mobile_pay_amount_continue_button'))
            .hitTestable(),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'service notice is advisory and only on the mobile Pay amount step',
    (tester) async {
      await _setMobileViewport(tester, const Size(320, 568));
      await tester.pumpWidget(_app(serviceStatus: serviceStatusFixture()));
      await tester.pumpAndSettle();
      expect(find.text('Payments may not work right now.'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('near_intents_service_notice_ok')),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('mobile_pay_amount_input')),
        '10',
      );
      await tester.pumpAndSettle();
      final button = find.byKey(
        const ValueKey('mobile_pay_amount_continue_button'),
      );
      expect(tester.widget<AppButton>(button).onPressed, isNotNull);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('mobile_pay_recipient_step')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('near_intents_service_notice')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('slippage buttons stay above the keyboard on a compact route', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mobile_pay_slippage_button')));
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 216);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('mobile_swap_slippage_value')),
      '1.25',
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    for (final key in [
      'swap_slippage_update_button',
      'swap_slippage_cancel_button',
    ]) {
      final button = find.byKey(ValueKey(key));
      expect(tester.getRect(button).bottom, lessThanOrEqualTo(352));
      expect(button.hitTestable(), findsOneWidget);
    }
    await tester.tap(find.byKey(const ValueKey('swap_slippage_update_button')));
    await tester.pumpAndSettle();
    expect(find.byType(MobileSwapSlippageStepperModal), findsNothing);
    await tester.tap(find.byKey(const ValueKey('mobile_pay_slippage_button')));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(find.byType(MobileSwapSlippageStepperModal), findsNothing);
  });

  testWidgets(
    'mobile pay amount uses the completed spendable snapshot during sync',
    (tester) async {
      await _setMobileViewport(tester, const Size(393, 852));
      await tester.pumpWidget(
        _app(
          syncState: SyncState(
            accountUuid: 'account-1',
            hasAccountScopedData: true,
            spendableBalance: BigInt.zero,
            displaySpendableBalance: BigInt.from(100000000),
            displaySpendableFreshness:
                SpendableBalanceFreshness.lastCompletedSync,
            totalBalance: BigInt.from(100000000),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('mobile_pay_amount_input')),
        '10',
      );
      await tester.pump();

      expect(find.text('Not enough ZEC'), findsNothing);
      await tester.tap(
        find.byKey(const ValueKey('mobile_pay_amount_continue_button')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('mobile_pay_recipient_step')),
        findsOneWidget,
      );
    },
  );

  testWidgets('a failed price load offers Retry and shows no estimate', (
    tester,
  ) async {
    await _setMobileViewport(tester, const Size(393, 852));
    final provider = _FailingPricesSwapProvider();
    await tester.pumpWidget(_app(swapProvider: provider));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('mobile_pay_amount_input')),
      '25',
    );
    await tester.pumpAndSettle();

    expect(find.text('--'), findsOneWidget);
    expect(find.text(r'$--'), findsOneWidget);
    expect(find.textContaining('Prices could not be loaded'), findsOneWidget);

    provider.failing = false;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Prices could not be loaded'), findsNothing);
    expect(find.text('--'), findsNothing);
    expect(find.text('Continue'), findsOneWidget);
  });

  testWidgets('privacy mode masks the Ironwood balance in a private '
      'payment shortfall', (tester) async {
    await _setMobileViewport(tester, const Size(393, 852));
    await tester.pumpWidget(
      _app(
        oneTimeZecAddress: true,
        privacyMode: true,
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          spendableBalance: BigInt.from(14_312_000_000),
          totalBalance: BigInt.from(14_312_000_000),
          ironwoodBalance: BigInt.from(10_000_000),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('mobile_pay_amount_input')),
      '1000',
    );
    await tester.pump();

    expect(
      find.text(
        'Private payments use Ironwood ZEC only. '
        'You have ${fixedPrivacyMask()}\u00A0ZEC there.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('the Ironwood shortfall wraps in full with large text on a '
      'narrow screen', (tester) async {
    await ignoringFlexOverflows(() async {
      await setWidgetTestViewport(tester, const Size(320, 568));
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(
        _app(
          oneTimeZecAddress: true,
          syncState: SyncState(
            accountUuid: 'account-1',
            hasAccountScopedData: true,
            spendableBalance: BigInt.from(14_312_000_000),
            totalBalance: BigInt.from(14_312_000_000),
            ironwoodBalance: BigInt.from(10_000_000),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('mobile_pay_amount_input')),
        '1000',
      );
      await tester.pumpAndSettle();

      await expectTextFullyShown(
        tester,
        'Private payments use Ironwood ZEC only. You have 0.1\u00A0ZEC there.',
      );
    });
  });

  testWidgets('mobile pay follows the amount to recipient flow', (
    tester,
  ) async {
    await _setMobileViewport(tester, const Size(393, 852));
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byType(MobilePayScreen), findsOneWidget);
    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
    expect(
      scaffold.backgroundColor,
      AppThemeData.dark.colors.background.window,
    );
    expect(find.text('Pay in USDC'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_pay_amount_step')),
      findsOneWidget,
    );
    expect(
      tester.getSize(find.byKey(const ValueKey('mobile_pay_amount_card'))),
      const Size(353, 240),
    );
    expect(
      tester.getRect(find.byKey(const ValueKey('mobile_pay_amount_card'))).top,
      closeTo(100, 0.01),
    );
    expect(
      find.byKey(const ValueKey('mobile_pay_amount_continue_button')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('mobile_pay_recipient_step')),
      findsNothing,
    );

    await tester.enterText(
      find.byKey(const ValueKey('mobile_pay_amount_input')),
      '10',
    );
    await tester.pump();
    expect(tester.takeException(), isNull);

    await tester.tap(
      find.byKey(const ValueKey('mobile_pay_amount_continue_button')),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    expect(find.text('Select Recipient'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_pay_recipient_step')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('mobile_pay_recipient_field')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('mobile_pay_amount_step')), findsNothing);

    await tester.enterText(
      find.byKey(const ValueKey('mobile_pay_recipient_input')),
      '0x1111111111111111111111111111111111111111',
    );
    await tester.pump();
    expect(tester.takeException(), isNull);

    expect(
      find.byKey(const ValueKey('mobile_pay_recipient_error')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('mobile_pay_new_address_notice')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('mobile_pay_add_to_contacts_button')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('mobile_pay_recipient_continue_button')),
      findsOneWidget,
    );

    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    await tester.tap(
      find.byKey(const ValueKey('mobile_pay_add_to_contacts_button')),
    );
    // The sheet slides in; let it finish before typing.
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('mobile_pay_add_contact_card')),
      findsOneWidget,
    );
    await tester.enterText(
      find.byKey(const ValueKey('mobile_pay_add_contact_label')),
      'Mike',
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(
      tester
          .getRect(find.byKey(const ValueKey('mobile_pay_add_contact_save')))
          .bottom,
      lessThanOrEqualTo(552),
    );

    tester.view.resetViewInsets();
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('mobile_pay_add_contact_card')),
      findsNothing,
    );

    await tester.tap(find.bySemanticsLabel('Back'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    expect(find.text('Pay in USDC'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_pay_amount_step')),
      findsOneWidget,
    );
    final amountInput = tester.widget<TextField>(
      find.byKey(const ValueKey('mobile_pay_amount_input')),
    );
    expect(amountInput.controller?.text, '10');
  });

  testWidgets('a scanned payment request fills the recipient', (tester) async {
    const recipient = '0x1111111111111111111111111111111111111111';
    await _setMobileViewport(tester, const Size(393, 852));
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('mobile_pay_amount_input')),
      '10',
    );
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey('mobile_pay_amount_continue_button')),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text(testL10n.payScanQrTitle));
    await tester.pumpAndSettle();
    expect(find.byType(MobileAddressScanCard), findsOneWidget);

    PlainQrScannerView scanner() => tester.widget<PlainQrScannerView>(
      find.byType(PlainQrScannerView, skipOffstage: false),
    );
    scanner().onComplete('bitcoin:bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t4');
    await tester.pumpAndSettle();
    // Refused: the scanner stays up and the recipient is left alone. (The
    // wording shows only over a live preview, which a test has no camera for.)
    expect(find.byType(MobileAddressScanCard), findsOneWidget);
    expect(find.text(recipient), findsNothing);

    scanner().onComplete('ethereum:$recipient?value=1e18');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(MobileAddressScanCard), findsNothing);
    expect(
      tester
          .widget<EditableText>(
            find.descendant(
              of: find.byKey(const ValueKey('mobile_pay_recipient_input')),
              matching: find.byType(EditableText),
            ),
          )
          .controller
          .text,
      recipient,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('contact row selects the clicked identity before review', (
    tester,
  ) async {
    await _setMobileViewport(tester, const Size(393, 852));
    const address = '0x1111111111111111111111111111111111111111';
    const contacts = [
      AddressBookContact(
        id: 'first',
        label: 'First',
        network: AddressBookNetwork.ethereum,
        address: address,
        profilePictureId: 'pfp-01',
        createdAtMs: 0,
        updatedAtMs: 0,
      ),
      AddressBookContact(
        id: 'second',
        label: 'Second',
        network: AddressBookNetwork.ethereum,
        address: address,
        profilePictureId: 'pfp-02',
        createdAtMs: 1,
        updatedAtMs: 1,
      ),
    ];
    Object? reviewExtra;
    final router = GoRouter(
      initialLocation: '/pay',
      routes: [
        GoRoute(
          path: '/pay',
          builder: (_, _) =>
              const MobilePayScreen(preservePreparedComposer: true),
        ),
        GoRoute(
          path: '/pay/review',
          builder: (_, state) {
            reviewExtra = state.extra;
            return const Text('Review route');
          },
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      _routedPayApp(
        router,
        _RefreshFailPayReviewNotifier(),
        contacts: contacts,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('mobile_pay_amount_continue_button')),
    );
    await tester.pumpAndSettle();

    expect(find.text('Contacts'), findsOneWidget);
    await tester.tap(find.text('Second'));
    await tester.pumpAndSettle();

    expect(find.text('Review route'), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('mobile_pay_contact_second')),
        matching: find.byWidgetPredicate(
          (widget) => widget is AppIcon && widget.name == AppIcons.check,
        ),
      ),
      findsOneWidget,
    );
    final firstSelectionSlot = find.byKey(
      const ValueKey('mobile_pay_contact_selection_slot_first'),
    );
    final secondSelectionSlot = find.byKey(
      const ValueKey('mobile_pay_contact_selection_slot_second'),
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
        find.byKey(const ValueKey('mobile_pay_contact_row_surface_second')),
      ),
      isA<SizedBox>(),
    );
    expect(
      tester.widget<Text>(find.text('Second')).style?.fontWeight,
      tester.widget<Text>(find.text('First')).style?.fontWeight,
    );
    expect(
      find.byKey(const ValueKey('mobile_pay_recipient_continue_button')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey('mobile_pay_recipient_continue_button')),
    );
    await tester.pumpAndSettle();

    expect(find.text('Review route'), findsOneWidget);
    expect(reviewExtra, isA<PayRecipientSelection>());
    expect((reviewExtra! as PayRecipientSelection).contactId, 'second');
  });

  testWidgets('recipient actions wait for the initial address book load', (
    tester,
  ) async {
    await _setMobileViewport(tester, const Size(393, 852));
    final repository = _DelayedAddressBookRepository();
    final router = GoRouter(
      initialLocation: '/pay',
      routes: [
        GoRoute(
          path: '/pay',
          builder: (_, _) =>
              const MobilePayScreen(preservePreparedComposer: true),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      _routedPayApp(
        router,
        _RefreshFailPayReviewNotifier(),
        addressBookRepository: repository,
      ),
    );
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey('mobile_pay_amount_continue_button')),
    );
    await tester.pump();

    var continueButton = tester.widget<AppButton>(
      find.byKey(const ValueKey('mobile_pay_recipient_continue_button')),
    );
    expect(continueButton.onPressed, isNull);

    repository.complete(const []);
    await tester.pumpAndSettle();

    continueButton = tester.widget<AppButton>(
      find.byKey(const ValueKey('mobile_pay_recipient_continue_button')),
    );
    expect(continueButton.onPressed, isNotNull);
  });

  testWidgets(
    'failed review refresh returns to the preserved Pay recipient draft',
    (tester) async {
      await _setMobileViewport(tester, const Size(393, 852));
      final notifier = _RefreshFailPayReviewNotifier();
      final router = GoRouter(
        initialLocation: '/pay',
        routes: [
          GoRoute(
            path: '/pay',
            builder: (_, _) =>
                const MobilePayScreen(preservePreparedComposer: true),
          ),
          GoRoute(
            path: '/pay/review',
            builder: (_, _) => const MobileSwapReviewScreen(payMode: true),
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(_routedPayApp(router, notifier));
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('mobile_pay_amount_continue_button')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('mobile_pay_recipient_step')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('mobile_pay_recipient_continue_button')),
      );
      await tester.pumpAndSettle();

      expect(find.byType(MobileSwapReviewScreen), findsOneWidget);
      expect(
        find.byKey(const ValueKey('mobile_pay_review_refresh_quote_button')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('mobile_pay_review_refresh_quote_button')),
      );
      await tester.pumpAndSettle();

      expect(notifier.preserveCurrentReviewRequested, isTrue);
      expect(router.routerDelegate.currentConfiguration.uri.path, '/pay');
      expect(
        find.byKey(const ValueKey('mobile_pay_recipient_step')),
        findsOneWidget,
      );
      expect(find.text('Unable to fetch a quote. Try again.'), findsOneWidget);
      expect(
        tester
            .widget<TextField>(
              find.byKey(const ValueKey('mobile_pay_recipient_input')),
            )
            .controller
            ?.text,
        '0x1111111111111111111111111111111111111111',
      );

      await tester.tap(find.bySemanticsLabel('Back'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(
              find.byKey(const ValueKey('mobile_pay_amount_input')),
            )
            .controller
            ?.text,
        '10',
      );
    },
  );

  testWidgets('Pay reuses the Swap asset and slippage sheets', (tester) async {
    await _setMobileViewport(tester, const Size(393, 852));
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('mobile_pay_asset_selector')));
    await tester.pump();
    expect(find.byType(MobileSwapAssetSelectorModal), findsOneWidget);

    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(find.byType(MobileSwapAssetSelectorModal), findsNothing);

    await tester.tap(find.byKey(const ValueKey('mobile_pay_slippage_button')));
    await tester.pump();
    expect(find.byType(MobileSwapSlippageStepperModal), findsOneWidget);

    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(find.byType(MobileSwapSlippageStepperModal), findsNothing);
  });

  testWidgets('prepared Pay retry keeps its amount, asset, and recipient', (
    tester,
  ) async {
    await _setMobileViewport(tester, const Size(393, 852));
    await tester.pumpWidget(
      _app(preservePreparedComposer: true, usePreparedComposer: true),
    );
    await tester.pump();
    await tester.pump();

    final input = tester.widget<TextField>(
      find.byKey(const ValueKey('mobile_pay_amount_input')),
    );
    expect(input.controller?.text, '25');
    expect(find.text('SOL'), findsWidgets);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(MobilePayScreen)),
      listen: false,
    );
    final state = container.read(swapStateProvider);
    expect(state.externalAsset, SwapAsset.sol);
    expect(state.receiveAmountText, '25');
    expect(
      state.destinationText,
      'So11111111111111111111111111111111111111112',
    );
  });

  testWidgets('changing the payout chain clears the previous recipient', (
    tester,
  ) async {
    await _setMobileViewport(tester, const Size(393, 852));
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(MobilePayScreen)),
      listen: false,
    );
    container
        .read(swapStateProvider.notifier)
        .updateDestination('0x1111111111111111111111111111111111111111');
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('mobile_pay_asset_selector')));
    // The sheet slides in; let it finish before tapping a row.
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(ValueKey('swap_asset_row_${SwapAsset.sol.identityKey}')),
    );
    await tester.pump();

    final state = container.read(swapStateProvider);
    expect(state.externalAsset, SwapAsset.sol);
    expect(state.destinationText, isEmpty);
  });

  testWidgets('leaving recipient while quote loads cannot open review later', (
    tester,
  ) async {
    await _setMobileViewport(tester, const Size(393, 852));
    final notifier = _DelayedPayReviewNotifier();
    final router = GoRouter(
      initialLocation: '/pay',
      routes: [
        GoRoute(
          path: '/pay',
          builder: (_, _) =>
              const MobilePayScreen(preservePreparedComposer: true),
        ),
        GoRoute(
          path: '/pay/review',
          builder: (_, _) => const Scaffold(body: Text('Pay review route')),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(_routedPayApp(router, notifier));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('mobile_pay_amount_continue_button')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('mobile_pay_recipient_continue_button')),
    );
    await tester.pump();

    expect(find.text('Fetching quote'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('mobile_pay_recipient_continue_button')),
        matching: find.byWidgetPredicate(
          (widget) => widget is AppIcon && widget.name == AppIcons.loader,
        ),
      ),
      findsOneWidget,
    );
    await tester.tap(find.bySemanticsLabel('Back'));
    await tester.pump();
    expect(find.text('Pay in USDC'), findsOneWidget);

    notifier.completeQuote();
    await tester.pumpAndSettle();

    expect(find.text('Pay review route'), findsNothing);
    expect(
      find.byKey(const ValueKey('mobile_pay_amount_step')),
      findsOneWidget,
    );
    expect(notifier.quoteLoading, isFalse);
    expect(notifier.reviewVisible, isFalse);
  });

  testWidgets('quote failures are shown on the active recipient step', (
    tester,
  ) async {
    await _setMobileViewport(tester, const Size(393, 852));
    final notifier = _DelayedPayReviewNotifier(fail: true);
    final router = GoRouter(
      initialLocation: '/pay',
      routes: [
        GoRoute(
          path: '/pay',
          builder: (_, _) =>
              const MobilePayScreen(preservePreparedComposer: true),
        ),
        GoRoute(
          path: '/pay/review',
          builder: (_, _) => const Scaffold(body: Text('Pay review route')),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(_routedPayApp(router, notifier));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('mobile_pay_amount_continue_button')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('mobile_pay_recipient_continue_button')),
    );
    await tester.pump();

    notifier.completeQuote();
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('mobile_pay_recipient_quote_error')),
      findsOneWidget,
    );
    expect(find.text('Unable to fetch a quote. Try again.'), findsOneWidget);
    expect(find.text('Continue'), findsOneWidget);
    expect(find.text('Pay review route'), findsNothing);
  });

  testWidgets('a missing standard quote offers the confidential route', (
    tester,
  ) async {
    await _setMobileViewport(tester, const Size(393, 852));
    final notifier = _NoStandardLiquidityPayNotifier();
    final router = GoRouter(
      initialLocation: '/pay',
      routes: [
        GoRoute(
          path: '/pay',
          builder: (_, _) =>
              const MobilePayScreen(preservePreparedComposer: true),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(_routedPayApp(router, notifier));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('mobile_pay_amount_continue_button')),
    );
    await tester.pumpAndSettle();
    final cta = find.byKey(
      const ValueKey('mobile_pay_recipient_continue_button'),
    );
    await tester.tap(cta);
    await tester.pumpAndSettle();

    expect(find.text('No quote for this amount'), findsOneWidget);
    expect(
      find.descendant(of: cta, matching: find.text('Get confidential quote')),
      findsOneWidget,
    );
    await tester.tap(cta);
    await tester.pumpAndSettle();
    expect(notifier.confidentialReviews, 1);
    expect(notifier.state.confidential, isTrue);
  });

  testWidgets('a Tor-blocked token list closes the recipient CTA', (
    tester,
  ) async {
    await _setMobileViewport(tester, const Size(393, 852));
    final notifier = _TorBlockablePayNotifier();
    final router = GoRouter(
      initialLocation: '/pay',
      routes: [
        GoRoute(
          path: '/pay',
          builder: (_, _) =>
              const MobilePayScreen(preservePreparedComposer: true),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(_routedPayApp(router, notifier));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('mobile_pay_amount_continue_button')),
    );
    await tester.pumpAndSettle();

    expect(
      tester
          .widget<AppButton>(
            find.byKey(const ValueKey('mobile_pay_recipient_continue_button')),
          )
          .onPressed,
      isNotNull,
    );

    notifier.blockTokenListOverTor();
    await tester.pumpAndSettle();

    expect(find.text(_torBlockedPayMessage), findsOneWidget);
    expect(
      tester
          .widget<AppButton>(
            find.byKey(const ValueKey('mobile_pay_recipient_continue_button')),
          )
          .onPressed,
      isNull,
    );
  });
}
