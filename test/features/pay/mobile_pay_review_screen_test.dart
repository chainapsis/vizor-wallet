@Tags(['mobile'])
library;

import 'dart:async';
import 'package:zcash_wallet/src/core/zcash/spendable_wait.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/profile_pictures.dart';
import 'package:zcash_wallet/src/core/privacy/privacy_mask.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/features/address_book/models/address_book_contact.dart';
import 'package:zcash_wallet/src/features/address_book/providers/address_book_provider.dart';
import 'package:zcash_wallet/src/features/pay/models/pay_recent_recipients.dart';
import 'package:zcash_wallet/src/features/pay/screens/mobile/mobile_pay_submitted_screen.dart';
import 'package:zcash_wallet/src/features/pay/widgets/mobile/mobile_pay_review_content.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_models.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_state_provider.dart';
import 'package:zcash_wallet/src/features/swap/screens/mobile/mobile_swap_review_screen.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';

import '../../fakes/fake_sync_notifier.dart';

const _recipient = '0x1111111111111111111111111111111111111111';

// A 402pt phone: inside the 20px page margins, the test font (every glyph a
// full em square) needs that width for the quote-expiry label.
const _phoneSize = Size(402, 852);

void main() {
  testWidgets(
    'payment review uses the completed spendable snapshot during sync',
    (tester) async {
      tester.view.physicalSize = _phoneSize;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final router = GoRouter(
        initialLocation: '/pay/review',
        routes: [
          GoRoute(
            path: '/pay/review',
            builder: (_, _) => const MobileSwapReviewScreen(payMode: true),
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(
        _app(
          router,
          quoteLifetime: const Duration(minutes: 5),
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

      final confirm = find.byKey(
        const ValueKey('mobile_pay_review_confirm_button'),
      );
      expect(confirm, findsOneWidget);
      expect(tester.widget<AppButton>(confirm).onPressed, isNotNull);
      expect(find.text('Not enough ZEC'), findsNothing);
    },
  );

  testWidgets('private Pay review only waits for Ironwood and still expires', (
    tester,
  ) async {
    tester.view.physicalSize = _phoneSize;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = GoRouter(
      initialLocation: '/pay/review',
      routes: [
        GoRoute(
          path: '/pay/review',
          builder: (_, _) => const MobileSwapReviewScreen(payMode: true),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      _app(
        router,
        quoteLifetime: const Duration(seconds: 6),
        swapNotifier: () => _ExpiringPayReviewNotifier(
          const Duration(seconds: 6),
          oneTimeZecAddress: true,
        ),
        privacyMode: true,
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          spendableBalance: BigInt.from(10000000000),
          totalBalance: BigInt.from(10000000000),
          ironwoodBalance: BigInt.from(1000000),
          pendingSpendable: PendingSpendable(
            tipHeight: 100,
            entries: [
              rust_sync.PendingSpendableEntry(
                pool: 'ironwood',
                txidHex: 'id',
                isChange: false,
                value: BigInt.from(10000000000),
                blocksUntilSpendable: 5,
                confirmations: 1,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final button = find.byKey(
      const ValueKey('mobile_pay_review_confirm_button'),
    );
    expect(tester.widget<AppButton>(button).onPressed, isNull);
    expect(
      find.descendant(
        of: button,
        matching: find.textContaining('Available in'),
      ),
      findsOneWidget,
    );
    expect(find.text('Not enough ZEC'), findsNothing);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1100)),
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<AppButton>(
            find.byKey(
              const ValueKey('mobile_pay_review_refresh_quote_button'),
            ),
          )
          .onPressed,
      isNotNull,
    );
  });

  testWidgets('privacy mode masks the Ironwood balance in a private '
      'payment shortfall', (tester) async {
    tester.view.physicalSize = _phoneSize;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = GoRouter(
      initialLocation: '/pay/review',
      routes: [
        GoRoute(
          path: '/pay/review',
          builder: (_, _) => const MobileSwapReviewScreen(payMode: true),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      _app(
        router,
        quoteLifetime: const Duration(minutes: 5),
        swapNotifier: () => _ExpiringPayReviewNotifier(
          const Duration(minutes: 5),
          oneTimeZecAddress: true,
        ),
        privacyMode: true,
        syncState: SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          spendableBalance: BigInt.from(10000000000),
          totalBalance: BigInt.from(10000000000),
          ironwoodBalance: BigInt.from(1000000),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.text(
        'Private payments use Ironwood ZEC only. '
        'You have ${fixedPrivacyMask()}\u00A0ZEC there.',
      ),
      findsOneWidget,
    );
  });

  testWidgets(
    'payment review renders the explicitly selected duplicate contact',
    (tester) async {
      tester.view.physicalSize = _phoneSize;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const contacts = [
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
      ];
      final router = GoRouter(
        initialLocation: '/pay/review',
        routes: [
          GoRoute(
            path: '/pay/review',
            builder: (_, _) => const MobileSwapReviewScreen(
              payMode: true,
              recipientSelection: PayRecipientSelection(
                address: _recipient,
                contactId: 'second',
              ),
            ),
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(
        _app(
          router,
          quoteLifetime: const Duration(minutes: 5),
          contacts: contacts,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Second'), findsOneWidget);
      expect(find.text('First'), findsNothing);
    },
  );

  testWidgets('payment review expires when its countdown reaches zero', (
    tester,
  ) async {
    tester.view.physicalSize = _phoneSize;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final router = GoRouter(
      initialLocation: '/pay/review',
      routes: [
        GoRoute(
          path: '/pay/review',
          builder: (_, _) => const MobileSwapReviewScreen(payMode: true),
        ),
        GoRoute(path: '/pay', builder: (_, _) => const SizedBox.shrink()),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      _app(router, quoteLifetime: const Duration(seconds: 6)),
    );
    await tester.pump();

    final confirm = find.byKey(
      const ValueKey('mobile_pay_review_confirm_button'),
    );
    expect(confirm, findsOneWidget);
    expect(tester.widget<AppButton>(confirm).onPressed, isNotNull);
    expect(find.text('Quote expired'), findsNothing);

    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1100)),
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.text('Quote expired'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_pay_review_refresh_quote_button')),
      findsOneWidget,
    );
    expect(confirm, findsNothing);
  });

  testWidgets('payment review opens expired inside the start safety window', (
    tester,
  ) async {
    tester.view.physicalSize = _phoneSize;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final router = GoRouter(
      initialLocation: '/pay/review',
      routes: [
        GoRoute(
          path: '/pay/review',
          builder: (_, _) => const MobileSwapReviewScreen(payMode: true),
        ),
        GoRoute(path: '/pay', builder: (_, _) => const SizedBox.shrink()),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      _app(router, quoteLifetime: const Duration(seconds: 4)),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.text('Quote expired'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_pay_review_refresh_quote_button')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('mobile_pay_review_confirm_button')),
      findsNothing,
    );
  });

  testWidgets(
    'refresh keeps payment review visible until the replacement quote arrives',
    (tester) async {
      tester.view.physicalSize = _phoneSize;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final router = GoRouter(
        initialLocation: '/pay/review',
        routes: [
          GoRoute(
            path: '/pay/review',
            builder: (_, _) => const MobileSwapReviewScreen(payMode: true),
          ),
          GoRoute(path: '/pay', builder: (_, _) => const Text('Pay composer')),
        ],
      );
      addTearDown(router.dispose);

      late _DelayedRefreshingPayReviewNotifier swapNotifier;
      await tester.pumpWidget(
        _app(
          router,
          quoteLifetime: const Duration(seconds: 4),
          swapNotifier: () {
            swapNotifier = _DelayedRefreshingPayReviewNotifier();
            return swapNotifier;
          },
        ),
      );
      await tester.pump();

      expect(
        find.byKey(const ValueKey('mobile_pay_review_content')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('mobile_pay_review_refresh_quote_button')),
      );
      await tester.pump();
      await tester.pump();

      expect(
        router.routerDelegate.currentConfiguration.uri.path,
        '/pay/review',
      );
      expect(swapNotifier.preserveCurrentReviewRequested, isTrue);
      expect(
        find.byKey(const ValueKey('mobile_pay_review_content')),
        findsOneWidget,
      );

      swapNotifier.completeRefresh();
      await tester.pumpAndSettle();

      expect(
        router.routerDelegate.currentConfiguration.uri.path,
        '/pay/review',
      );
      expect(
        tester
            .widget<MobilePayReviewContent>(find.byType(MobilePayReviewContent))
            .quote
            .receiveAmount,
        12,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'payment start blocks cancel, top back, and system back before handoff',
    (tester) async {
      tester.view.physicalSize = _phoneSize;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final router = GoRouter(
        initialLocation: '/pay/review',
        routes: [
          GoRoute(
            path: '/pay/review',
            builder: (_, _) => const MobileSwapReviewScreen(payMode: true),
          ),
          GoRoute(
            path: '/pay/submitted/:intentId',
            builder: (_, state) => MobilePaySubmittedScreen(
              intentId: state.pathParameters['intentId'] ?? '',
            ),
          ),
        ],
      );
      addTearDown(router.dispose);

      late _DelayedStartingPayReviewNotifier swapNotifier;
      await tester.pumpWidget(
        _app(
          router,
          quoteLifetime: const Duration(minutes: 5),
          swapNotifier: () {
            swapNotifier = _DelayedStartingPayReviewNotifier();
            return swapNotifier;
          },
        ),
      );
      await tester.pumpAndSettle();

      expect(find.bySemanticsLabel('Back'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('mobile_pay_review_confirm_button')),
      );
      await tester.pump();

      final cancel = find.byKey(
        const ValueKey('mobile_pay_review_cancel_button'),
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('mobile_pay_review_confirm_button')),
          matching: find.text('Paying'),
        ),
        findsOneWidget,
      );
      expect(tester.widget<AppButton>(cancel).onPressed, isNull);
      expect(find.bySemanticsLabel('Back'), findsNothing);
      expect(
        tester.widget<PopScope<void>>(find.byType(PopScope<void>)).canPop,
        isFalse,
      );

      expect(
        router.routerDelegate.currentConfiguration.uri.path,
        '/pay/review',
      );

      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(
        router.routerDelegate.currentConfiguration.uri.path,
        '/pay/review',
      );

      swapNotifier.completeStart(const SwapStartedActivity('intent-123'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));

      expect(find.byType(MobilePaySubmittedScreen), findsOneWidget);
      expect(
        tester
            .widget<MobilePaySubmittedScreen>(
              find.byType(MobilePaySubmittedScreen),
            )
            .intentId,
        'intent-123',
      );
      expect(tester.takeException(), isNull);
    },
  );
}

Widget _app(
  GoRouter router, {
  required Duration quoteLifetime,
  SwapNotifier Function()? swapNotifier,
  SyncState? syncState,
  List<AddressBookContact> contacts = const [],
  bool privacyMode = false,
}) {
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(
        _bootstrap(privacyMode: privacyMode),
      ),
      addressBookRepositoryProvider.overrideWithValue(
        _TestAddressBookRepository(contacts),
      ),
      swapStateProvider.overrideWith(
        swapNotifier ?? () => _ExpiringPayReviewNotifier(quoteLifetime),
      ),
      syncProvider.overrideWith(
        () => FakeSyncNotifier(
          syncState ??
              SyncState(
                accountUuid: 'account-1',
                hasAccountScopedData: true,
                spendableBalance: BigInt.from(10000000000),
                totalBalance: BigInt.from(10000000000),
              ),
        ),
      ),
    ],
    child: MaterialApp.router(
      localizationsDelegates: appLocalizationsDelegates,
      routerConfig: router,
      builder: (_, child) => AppTheme(data: AppThemeData.light, child: child!),
    ),
  );
}

AppBootstrapState _bootstrap({bool privacyMode = false}) => AppBootstrapState(
  initialLocation: '/pay/review',
  initialAccountState: const AccountState(
    accounts: [
      AccountInfo(
        uuid: 'account-1',
        name: 'Account1',
        order: 0,
        profilePictureId: kDefaultProfilePictureId,
      ),
    ],
    activeAccountUuid: 'account-1',
    activeAddress: 'u1payreview',
  ),
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: 'main',
  rpcEndpointConfig: defaultRpcEndpointConfig('main'),
  themeMode: ThemeMode.light,
  privacyModeEnabled: privacyMode,
  isPasswordConfigured: true,
  isUnlocked: true,
  passwordRotationRecoveryFailed: false,
);

class _ExpiringPayReviewNotifier extends SwapNotifier {
  _ExpiringPayReviewNotifier(
    this.quoteLifetime, {
    this.oneTimeZecAddress = false,
  });

  final Duration quoteLifetime;
  final bool oneTimeZecAddress;

  @override
  SwapState build() {
    final quote = SwapQuote.estimate(
      direction: SwapDirection.zecToExternal,
      externalAsset: SwapAsset.usdc,
      mode: SwapQuoteMode.exactOutput,
      amount: 10,
      externalPerZec: 400,
      expiryLabel: '0:02',
      quoteExpiresAt: DateTime.now().add(quoteLifetime),
    );
    return const SwapState(
      direction: SwapDirection.zecToExternal,
      quoteMode: SwapQuoteMode.exactOutput,
      amountText: '0.025',
      receiveAmountText: '10',
      destinationText: _recipient,
      externalAsset: SwapAsset.usdc,
      reviewVisible: true,
      intents: [],
      payMode: true,
    ).copyWith(
      reviewQuote: quote,
      reviewAddressPlan: SwapAddressPlan(
        direction: SwapDirection.zecToExternal,
        externalAsset: SwapAsset.usdc,
        userExternalAddress: _recipient,
        walletZecAddress: 'u1payreview',
        oneClickRecipient: _recipient,
        oneClickRefundTo: 'u1payreview',
        oneTimeZecAddress: oneTimeZecAddress,
      ),
      reviewAccountUuid: 'account-1',
    );
  }
}

class _DelayedStartingPayReviewNotifier extends _ExpiringPayReviewNotifier {
  _DelayedStartingPayReviewNotifier() : super(const Duration(minutes: 5));

  final _startCompleter = Completer<SwapStartResult?>();

  void completeStart(SwapStartResult result) {
    _startCompleter.complete(result);
  }

  @override
  Future<SwapStartResult?> startIntent() async {
    return _startCompleter.future;
  }
}

class _DelayedRefreshingPayReviewNotifier extends _ExpiringPayReviewNotifier {
  _DelayedRefreshingPayReviewNotifier() : super(const Duration(seconds: 4));

  final _refreshCompleter = Completer<void>();
  bool preserveCurrentReviewRequested = false;

  void completeRefresh() {
    _refreshCompleter.complete();
  }

  @override
  Future<void> showReview({bool preserveCurrentReview = false}) async {
    preserveCurrentReviewRequested = preserveCurrentReview;
    final reviewAddressPlan = state.reviewAddressPlan;
    final reviewAccountUuid = state.reviewAccountUuid;
    final keepCurrentReview =
        preserveCurrentReview &&
        state.reviewVisible &&
        state.reviewQuote != null &&
        state.reviewAddressPlan != null;
    state = state.copyWith(
      reviewVisible: keepCurrentReview,
      quoteLoading: true,
      clearReview: !keepCurrentReview,
      clearQuoteError: true,
    );
    await _refreshCompleter.future;
    state = state.copyWith(
      reviewVisible: true,
      reviewQuote: SwapQuote.estimate(
        direction: SwapDirection.zecToExternal,
        externalAsset: SwapAsset.usdc,
        mode: SwapQuoteMode.exactOutput,
        amount: 12,
        externalPerZec: 400,
        quoteExpiresAt: DateTime.now().add(const Duration(minutes: 5)),
      ),
      reviewAddressPlan: reviewAddressPlan,
      reviewAccountUuid: reviewAccountUuid,
      quoteLoading: false,
      quoteExpired: false,
      clearQuoteError: true,
    );
  }
}

class _TestAddressBookRepository implements AddressBookRepository {
  const _TestAddressBookRepository(this.contacts);

  final List<AddressBookContact> contacts;

  @override
  Future<List<AddressBookContact>> loadContacts() async => [...contacts];

  @override
  Future<void> saveContacts(List<AddressBookContact> contacts) async {}
}
