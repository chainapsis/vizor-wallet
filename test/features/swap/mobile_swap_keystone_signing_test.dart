@Tags(['mobile'])
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/config/swap_feature_config.dart';
import 'package:zcash_wallet/src/core/profile_pictures.dart';
import 'package:zcash_wallet/src/core/layout/mobile/mobile_sticky_bottom_action.dart';
import 'package:zcash_wallet/src/core/layout/mobile/mobile_top_nav.dart';
import 'package:zcash_wallet/src/core/navigation/external_action_guard_provider.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/core/widgets/app_toast.dart';
import 'package:zcash_wallet/src/features/activity/screens/mobile/mobile_swap_activity_detail_screen.dart';
import 'package:zcash_wallet/src/features/address_book/models/address_book_contact.dart';
import 'package:zcash_wallet/src/features/address_book/providers/address_book_provider.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_activity_navigation.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_deposit_broadcast_result.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_models.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_hardware_broadcast_result.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_activity_store.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_activity_tracker.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_composer_preferences_store.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_deposit_sender.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_hardware_signing_service.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_state_provider.dart';
import 'package:zcash_wallet/src/features/swap/screens/mobile/mobile_swap_keystone_sign_screen.dart';
import 'package:zcash_wallet/src/features/swap/screens/mobile/mobile_swap_ledger_sign_screen.dart';
import 'package:zcash_wallet/src/features/swap/screens/mobile/mobile_swap_review_screen.dart';
import 'package:zcash_wallet/src/features/swap/widgets/mobile/mobile_swap_review_header.dart';
import 'package:zcash_wallet/src/features/swap/widgets/swap_activity_panel.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;
import 'package:zcash_wallet/src/services/qr_scanner.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';

import '../../fakes/fake_sync_notifier.dart';
import '../../support/test_l10n.dart';
import 'support/hardware_deposit_order_support.dart';

final _hardwareIntent = SwapIntent(
  id: 'swap-mobile-hardware',
  pair: 'ZEC -> USDC',
  sellAmount: '0.0030 ZEC',
  receiveEstimate: '0.21 USDC',
  provider: 'NEAR Intents',
  status: SwapIntentStatus.awaitingDeposit,
  nextAction: 'Sign and send the ZEC deposit with Keystone.',
  sellAmountBaseUnits: BigInt.from(300000),
  direction: SwapDirection.zecToExternal,
  externalAsset: SwapAsset.usdc,
  depositAddress: 't1mobile-deposit',
  accountUuid: 'account-1',
);

final _completedSwapIntent = SwapIntent(
  id: 'swap-mobile-completed',
  pair: 'ZEC -> USDC',
  sellAmount: '1.0000 ZEC',
  receiveEstimate: '70.00 USDC',
  provider: 'NEAR Intents',
  status: SwapIntentStatus.complete,
  nextAction: 'Swap completed.',
  direction: SwapDirection.zecToExternal,
  externalAsset: SwapAsset.usdc,
  depositAddress: 't1completed-deposit',
  accountUuid: 'account-1',
);

final _expiredPayIntent = SwapIntent(
  id: 'pay-mobile-expired',
  pair: 'ZEC -> USDC',
  sellAmount: '1.0000 ZEC',
  receiveEstimate: '70.00 USDC',
  provider: 'NEAR Intents',
  status: SwapIntentStatus.expired,
  nextAction: 'Start a fresh quote.',
  direction: SwapDirection.zecToExternal,
  externalAsset: SwapAsset.usdc,
  depositAddress: 't1expired-pay-deposit',
  oneClickRecipient: '0x1111111111111111111111111111111111111111',
  accountUuid: 'account-1',
  payMode: true,
);

void main() {
  setUp(() {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    binding.platformDispatcher.views.first
      ..physicalSize = const Size(390, 844)
      ..devicePixelRatio = 1.0;
  });

  testWidgets('completed mobile swap uses terminal header labels', (
    tester,
  ) async {
    final router = GoRouter(
      initialLocation: '/activity/swap/${_completedSwapIntent.id}',
      routes: [
        GoRoute(
          path: '/activity/swap/:swapId',
          builder: (_, state) => SwapActivityDetailSurface(
            intentId: state.pathParameters['swapId'] ?? '',
            returnTarget: SwapActivityReturnTarget.activity,
            layout: SwapActivityDetailLayout.mobile,
          ),
        ),
      ],
    );

    await tester.pumpWidget(
      _app(router, activityIntents: [_completedSwapIntent]),
    );
    await tester.pumpAndSettle();

    final header = find.byType(MobileSwapReviewHeader);
    expect(
      find.descendant(of: header, matching: find.text('You paid')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: header, matching: find.text('You received')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: header, matching: find.text("You're paying")),
      findsNothing,
    );
    expect(
      find.descendant(of: header, matching: find.text("You're receiving")),
      findsNothing,
    );
  });

  testWidgets('expired mobile Pay returns to the prepared Pay composer', (
    tester,
  ) async {
    PayComposerNavigationArgs? navigationArgs;
    final router = GoRouter(
      initialLocation: '/activity/swap/${_expiredPayIntent.id}',
      routes: [
        GoRoute(
          path: '/activity/swap/:swapId',
          builder: (_, state) => SwapActivityDetailSurface(
            intentId: state.pathParameters['swapId'] ?? '',
            returnTarget: SwapActivityReturnTarget.activity,
            layout: SwapActivityDetailLayout.mobile,
          ),
        ),
        GoRoute(
          path: '/pay',
          builder: (_, state) {
            final args = state.extra;
            navigationArgs = args is PayComposerNavigationArgs ? args : null;
            return Consumer(
              builder: (_, ref, _) => SizedBox(
                key: const ValueKey('prepared_mobile_pay_composer'),
                child: Text(ref.watch(swapStateProvider).receiveAmountText),
              ),
            );
          },
        ),
      ],
    );

    await tester.pumpWidget(_app(router, activityIntents: [_expiredPayIntent]));
    await tester.pumpAndSettle();

    expect(find.text('Restart swap'), findsOneWidget);
    await tester.tap(find.text('Restart swap'));
    await tester.pumpAndSettle();

    expect(router.routerDelegate.currentConfiguration.uri.path, '/pay');
    expect(
      find.byKey(const ValueKey('prepared_mobile_pay_composer')),
      findsOneWidget,
    );
    expect(navigationArgs?.preservePreparedComposer, isTrue);
    final container = ProviderScope.containerOf(
      tester.element(
        find.byKey(const ValueKey('prepared_mobile_pay_composer')),
      ),
      listen: false,
    );
    final state = container.read(swapStateProvider);
    expect(state.payMode, isTrue);
    expect(state.externalAsset, _expiredPayIntent.externalAsset);
    expect(state.receiveAmountText, '70.00');
    expect(state.destinationText, _expiredPayIntent.oneClickRecipient);
  });

  for (final payMode in [false, true]) {
    testWidgets('mobile hardware deposit page shows what is signed, with no '
        'address to pay (pay=$payMode)', (tester) async {
      final order = _hardwareIntent.copyWith(payMode: payMode);
      await tester.pumpWidget(_app(_depositRouter(), order: order));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('swap_zec_deposit_card')),
        findsOneWidget,
      );
      expect(find.text('Deposit ZEC'), findsOneWidget);
      for (final key in [
        'swap_activity_deposit_qr_panel',
        'swap_copy_deposit_address',
        'swap_copy_deposit_amount',
      ]) {
        expect(find.byKey(ValueKey(key)), findsNothing);
      }
    });
  }

  for (final ledger in [false, true]) {
    final device = ledger ? 'Ledger' : 'Keystone';
    final signRoute = ledger ? _ledgerRouteKey : _keystoneRouteKey;

    testWidgets('$device signing opens over the deposit page and cancelling '
        'returns to it, unsaved', (tester) async {
      final store = HardwareDepositActivityStore();
      final router = _depositRouter(autoSign: true);
      await tester.pumpWidget(
        _app(
          router,
          order: _hardwareIntent,
          store: store,
          bootstrap: ledger ? _ledgerBootstrap : null,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(signRoute), findsOneWidget);
      final container = _container(tester);

      router.pop();
      await tester.pumpAndSettle();
      expect(find.byKey(signRoute), findsNothing);
      expect(store.records, isEmpty);
      expect(
        container.read(swapStateProvider).pendingHardwareSigningIntent?.id,
        _hardwareIntent.id,
      );

      // It signs again only when asked to.
      await tester.tap(find.text('Deposit ZEC'));
      await tester.pumpAndSettle();
      expect(find.byKey(signRoute), findsOneWidget);
      router.pop();
      await tester.pumpAndSettle();

      // Leaving the page drops the order.
      router.go('/swap');
      await tester.pumpAndSettle();
      expect(
        container.read(swapStateProvider).pendingHardwareSigningIntent,
        isNull,
      );
      expect(container.read(swapStateProvider).intents, isEmpty);
      expect(store.records, isEmpty);
    });

    for (final payMode in [false, true]) {
      testWidgets('confirming a $device ${payMode ? 'payment' : 'swap'} opens '
          'its deposit page in place of the review', (tester) async {
        tester.view.physicalSize = const Size(430, 932);
        final composerPath = payMode ? '/pay' : '/swap';
        final router = _flowRouter(payMode: payMode);
        addTearDown(router.dispose);
        final order = _hardwareIntent.copyWith(payMode: payMode);
        await tester.pumpWidget(
          _app(
            router,
            bootstrap: ledger ? _ledgerBootstrap : null,
            swapNotifier: () => _ReviewStartSwapNotifier(order),
          ),
        );
        await tester.pumpAndSettle();
        unawaited(router.push<void>('$composerPath/review'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.text(payMode ? 'Confirm & pay' : 'Confirm & swap'),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(signRoute), findsOneWidget);
        expect(
          find.byType(MobileSwapReviewScreen, skipOffstage: false),
          findsNothing,
        );

        router.pop();
        await tester.pumpAndSettle();
        expect(find.byType(SwapActivityDetailSurface), findsOneWidget);
        expect(find.text('Deposit ZEC'), findsOneWidget);

        router.pop();
        await tester.pumpAndSettle();
        expect(find.text('Composer'), findsOneWidget);
        expect(router.canPop(), isFalse);
        expect(
          ProviderScope.containerOf(
            tester.element(find.text('Composer')),
          ).read(swapStateProvider).pendingHardwareSigningIntent,
          isNull,
        );
      });

      testWidgets('a sent $device ${payMode ? 'payment' : 'swap'} leaves only '
          'its receipt over the composer', (tester) async {
        final store = HardwareDepositActivityStore();
        final signing = _FakeSwapHardwareSigningService();
        final router = _flowRouter(payMode: payMode);
        addTearDown(router.dispose);
        final order = _hardwareIntent.copyWith(payMode: payMode);
        await tester.pumpWidget(
          _app(
            router,
            order: order,
            store: store,
            bootstrap: ledger ? _ledgerBootstrap : null,
            hardwareSigningService: signing,
          ),
        );
        await tester.pumpAndSettle();
        unawaited(
          router.push<void>(
            swapActivityDetailUri(
              intentId: order.id,
              returnTarget: payMode
                  ? SwapActivityReturnTarget.pay
                  : SwapActivityReturnTarget.swap,
              autoSignZecDeposit: true,
            ).toString(),
          ),
        );
        await tester.pumpAndSettle();
        if (ledger) {
          // Ledger's screen saves and sends the deposit itself.
          final notifier = _container(tester).read(swapStateProvider.notifier);
          const sent = SwapHardwareBroadcastResult(
            txHash: 'hardware-broadcast-txid',
            status: SwapDepositBroadcastStatus.broadcasted,
          );
          await notifier.saveHardwareDepositBeforeSending(
            intent: order,
            txid: sent.txHash,
          );
          await notifier.recordHardwareDepositBroadcast(
            intent: order,
            broadcast: sent,
          );
          router.pop(const MobileSwapLedgerSignSuccess(sent));
        } else {
          router.pop(_signedDeposit);
        }
        await tester.pumpAndSettle();

        expect(store.savedTxid(order.id), 'hardware-broadcast-txid');
        expect(
          find.text('Pay submitted'),
          payMode ? findsOneWidget : findsNothing,
        );
        expect(find.text('Deposit ZEC'), findsNothing);
        expect(
          router.routerDelegate.currentConfiguration.last.matchedLocation,
          payMode ? '/pay/submitted/${order.id}' : '/activity/swap/${order.id}',
        );
        router.pop();
        await tester.pumpAndSettle();
        expect(find.text('Composer'), findsOneWidget);
        expect(router.canPop(), isFalse);
        expect(tester.takeException(), isNull);
      });
    }
  }

  for (final payMode in [false, true]) {
    testWidgets('a starting ${payMode ? 'payment' : 'swap'} holds links and '
        'prompts until it ends', (tester) async {
      tester.view.physicalSize = const Size(430, 932);
      final router = _flowRouter(payMode: payMode);
      addTearDown(router.dispose);
      final notifier = _ReviewStartSwapNotifier(
        _hardwareIntent.copyWith(payMode: payMode),
      );
      await tester.pumpWidget(_app(router, swapNotifier: () => notifier));
      await tester.pumpAndSettle();
      unawaited(router.push<void>('${payMode ? '/pay' : '/swap'}/review'));
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(MobileSwapReviewScreen)),
      );
      Set<ExternalAction> blocked() =>
          container.read(externalActionGuardProvider).blockedActions;

      for (final succeeds in [false, true]) {
        expect(blocked(), isEmpty);
        final gate = notifier.gate = Completer<bool>();
        await tester.tap(
          find.text(payMode ? 'Confirm & pay' : 'Confirm & swap'),
        );
        await tester.pump();
        expect(blocked(), ExternalAction.values.toSet());
        gate.complete(succeeds);
        await tester.pumpAndSettle();
      }
      expect(find.byKey(_keystoneRouteKey), findsOneWidget);
      expect(blocked(), isEmpty);
    });
  }

  testWidgets('the Keystone screen hands its signatures to the deposit page, '
      'which saves the order before sending', (tester) async {
    ValueChanged<ScanResult>? completeScan;
    final store = HardwareDepositActivityStore();
    String? savedWhenSending;
    final signing = _FakeSwapHardwareSigningService(
      onBroadcast: () => savedWhenSending = store.savedTxid(_hardwareIntent.id),
    );
    final router = _depositRouter(
      autoSign: true,
      keystone: (state) => MobileSwapKeystoneSignScreen(
        args: state.extra! as MobileSwapKeystoneSignArgs,
        scannerBuilder: (_, onComplete, _, _) {
          completeScan = onComplete;
          return const SizedBox();
        },
        forceScannerActiveForTesting: true,
        signedPcztDecoder: (_) async => Uint8List.fromList([10, 11]),
      ),
    );
    await tester.pumpWidget(
      _app(
        router,
        order: _hardwareIntent,
        store: store,
        hardwareSigningService: signing,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(MobileSwapKeystoneSignScreen), findsOneWidget);
    await tester.tap(find.text('Next step'));
    await tester.pump();
    completeScan!(
      const ScanResult(urType: 'zcash-batch-sig-result', data: [1, 2, 3]),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();

    expect(find.byType(MobileSwapKeystoneSignScreen), findsNothing);
    expect(savedWhenSending, 'hardware-broadcast-txid');
    expect(signing.signatures, [
      [10, 11],
    ]);
    // The page owns the proposal now, so closing the screen released nothing.
    expect(signing.discardedDrafts, isEmpty);
    expect(store.savedTxid(_hardwareIntent.id), 'hardware-broadcast-txid');
    expect(find.text('Deposit ZEC'), findsNothing);
  });

  for (final payMode in [false, true]) {
    testWidgets('the mobile deposit page keeps its title and docked button '
        'until its time is up (pay=$payMode)', (tester) async {
      const bottomInset = 34.0;
      tester.view.padding = const FakeViewPadding(bottom: bottomInset);
      tester.view.viewPadding = const FakeViewPadding(bottom: bottomInset);
      addTearDown(tester.view.reset);
      final router = _screenRouter();
      await tester.pumpWidget(
        _app(
          router,
          order: _hardwareIntent.copyWith(
            payMode: payMode,
            depositDeadline: DateTime.now().add(const Duration(seconds: 2)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      unawaited(router.push<void>('/activity/swap/${_hardwareIntent.id}'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(_pageTitle(tester), testL10n.swapDepositTitle);
      final button = find.byKey(const ValueKey('swap_deposit_confirm_button'));
      final page = tester.getRect(find.byType(MobileSwapActivityDetailScreen));
      expect(
        tester.getRect(button).bottom,
        page.bottom - bottomInset - kMobileFooterGap,
      );
      expect(
        tester.getRect(find.byKey(const ValueKey('swap_zec_deposit_card'))).top,
        tester.getRect(find.byType(MobileTopNav)).bottom + AppSpacing.s,
      );

      // The deadline is on the wall clock.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 2100)),
      );
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(button, findsNothing);
      expect(
        _pageTitle(tester),
        payMode ? testL10n.commonPaymentFailed : testL10n.commonSwapFailed,
      );
      expect(find.text('Restart swap'), findsOneWidget);
    });
  }

  testWidgets('large text on a small phone scrolls the card, not the button', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final router = _screenRouter();
    await tester.pumpWidget(_app(router, order: _hardwareIntent));
    await tester.pumpAndSettle();
    unawaited(router.push<void>('/activity/swap/${_hardwareIntent.id}'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final button = find.byKey(const ValueKey('swap_deposit_confirm_button'));
    final before = tester.getRect(button);
    expect(button.hitTestable(), findsOneWidget);
    final card = find.byKey(const ValueKey('swap_zec_deposit_card'));
    final top = tester.getRect(card).top;
    await tester.drag(card, const Offset(0, -120));
    await tester.pumpAndSettle();
    expect(tester.getRect(card).top, lessThan(top));
    expect(tester.getRect(button), before);
  });

  testWidgets(
    'the deposit page stays locked while its signed deposit is sent',
    (tester) async {
      final sent = Completer<void>();
      final signing = _FakeSwapHardwareSigningService(broadcastGate: sent);
      final router = _screenRouter(autoSign: true);
      await tester.pumpWidget(
        _app(router, order: _hardwareIntent, hardwareSigningService: signing),
      );
      await tester.pumpAndSettle();
      unawaited(router.push<void>('/activity/swap/${_hardwareIntent.id}'));
      await tester.pumpAndSettle();
      router.pop(_signedDeposit);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(signing.signatures, hasLength(1));
      expect(_pageTitle(tester), testL10n.swapDepositTitle);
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
      final container = _container(tester);
      expect(
        container
            .read(externalActionGuardProvider)
            .blocks(ExternalAction.navigation),
        isTrue,
      );
      expect(
        tester.widget<MobileTopNav>(find.byType(MobileTopNav)).onBack,
        isNull,
      );
      await tester.binding.handlePopRoute();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Composer'), findsNothing);
      expect(
        find.byKey(const ValueKey('swap_zec_deposit_card')),
        findsOneWidget,
      );

      sent.complete();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('swap_zec_deposit_card')), findsNothing);
      expect(
        find.byKey(const ValueKey('swap_deposit_confirm_button')),
        findsNothing,
      );
      expect(_pageTitle(tester), 'Swap in progress...');
      expect(
        container
            .read(externalActionGuardProvider)
            .blocks(ExternalAction.navigation),
        isFalse,
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Composer'), findsOneWidget);
    },
  );

  testWidgets('a Keystone deposit that never left returns to its page with '
      'nothing saved', (tester) async {
    final store = HardwareDepositActivityStore();
    final provider = _FakeSwapProvider();
    final signing = _FakeSwapHardwareSigningService(
      broadcastError: StateError('Keystone signature could not be applied.'),
    );
    final router = _depositRouter(autoSign: true);
    await tester.pumpWidget(
      _app(
        router,
        order: _hardwareIntent,
        store: store,
        swapProvider: provider,
        hardwareSigningService: signing,
      ),
    );
    await tester.pumpAndSettle();
    router.pop(_signedDeposit);
    await tester.pumpAndSettle();

    expect(find.text(testL10n.swapKeystoneBroadcastFailed), findsOneWidget);
    expect(find.text('Deposit ZEC'), findsOneWidget);
    expect(store.records, isEmpty);
    expect(signing.discardedDrafts, [BigInt.one]);
    expect(provider.submitDepositTransactionCalls, 0);
  });
}

const _keystoneRouteKey = ValueKey('mobile_swap_keystone_sign_route');
const _ledgerRouteKey = ValueKey('mobile_swap_ledger_sign_route');

/// What the Keystone screen returns once the device signed.
final _signedDeposit = SwapSignedKeystoneDeposit(
  draft: SwapHardwarePcztDraft(
    accountUuid: 'account-1',
    pcztBytes: const [1, 2, 3],
    needsSaplingParams: false,
    feeZatoshi: BigInt.from(10000),
    proposalId: BigInt.one,
    sendFlowId: 'test-swap-hardware',
  ),
  pcztWithProofs: const [7, 8, 9],
  signatures: const [10, 11],
  saplingParams: null,
);

ProviderContainer _container(WidgetTester tester) => ProviderScope.containerOf(
  tester.element(find.byType(SwapActivityDetailSurface, skipOffstage: false)),
);

GoRoute _depositRoute({bool? autoSign}) => GoRoute(
  path: '/activity/swap/:swapId',
  builder: (_, state) => Material(
    child: AppToastHost(
      child: SwapActivityDetailSurface(
        intentId: state.pathParameters['swapId'] ?? '',
        returnTarget: SwapActivityReturnTarget.fromQueryValue(
          state.uri.queryParameters[swapActivityReturnQueryKey],
        ),
        autoSignZecDeposit:
            autoSign ??
            state.uri.queryParameters[swapActivitySignQueryKey] ==
                swapActivitySignZecDepositValue,
        layout: SwapActivityDetailLayout.mobile,
      ),
    ),
  ),
);

GoRoute _keystoneRoute([Widget Function(GoRouterState state)? builder]) =>
    GoRoute(
      path: '/swap/keystone-sign',
      builder: (_, state) {
        final args = state.extra! as MobileSwapKeystoneSignArgs;
        expect(args.intent.id, _hardwareIntent.id);
        return builder?.call(state) ?? const SizedBox(key: _keystoneRouteKey);
      },
    );

GoRoute _ledgerRoute() => GoRoute(
  path: '/swap/ledger-sign',
  builder: (_, state) {
    final args = state.extra! as MobileSwapLedgerSignArgs;
    expect(args.intent.id, _hardwareIntent.id);
    return const SizedBox(key: _ledgerRouteKey);
  },
);

String _pageTitle(WidgetTester tester) =>
    tester.widget<MobileTopNav>(find.byType(MobileTopNav)).title;

/// The production deposit screen over the composer.
GoRouter _screenRouter({bool autoSign = false}) {
  final router = GoRouter(
    initialLocation: '/swap',
    routes: [
      GoRoute(path: '/swap', builder: (_, _) => const Text('Composer')),
      GoRoute(
        path: '/activity/swap/:swapId',
        builder: (_, state) => MobileSwapActivityDetailScreen(
          swapIntentId: state.pathParameters['swapId']!,
          returnTarget: SwapActivityReturnTarget.swap,
          autoSignZecDeposit: autoSign,
        ),
      ),
      _keystoneRoute(),
    ],
  );
  addTearDown(router.dispose);
  return router;
}

/// Opens on the deposit page of [_hardwareIntent].
GoRouter _depositRouter({
  bool autoSign = false,
  Widget Function(GoRouterState state)? keystone,
}) {
  final router = GoRouter(
    initialLocation: '/activity/swap/${_hardwareIntent.id}',
    routes: [
      GoRoute(path: '/swap', builder: (_, _) => const Text('Composer')),
      _depositRoute(autoSign: autoSign),
      _keystoneRoute(keystone),
      _ledgerRoute(),
    ],
  );
  addTearDown(router.dispose);
  return router;
}

/// The composer, its review and what follows, as the app stacks them.
GoRouter _flowRouter({required bool payMode}) {
  final composerPath = payMode ? '/pay' : '/swap';
  return GoRouter(
    initialLocation: composerPath,
    routes: [
      GoRoute(path: composerPath, builder: (_, _) => const Text('Composer')),
      GoRoute(
        path: '$composerPath/review',
        builder: (_, _) => MobileSwapReviewScreen(payMode: payMode),
      ),
      _depositRoute(),
      _keystoneRoute(),
      _ledgerRoute(),
      GoRoute(
        path: '/pay/submitted/:intentId',
        builder: (_, _) => const Text('Pay submitted'),
      ),
    ],
  );
}

Widget _app(
  GoRouter router, {
  _FakeSwapProvider? swapProvider,
  SwapNotifier Function()? swapNotifier,
  SwapHardwareSigningService? hardwareSigningService,
  List<SwapIntent>? activityIntents,
  SwapIntent? order,
  HardwareDepositActivityStore? store,
  AppBootstrapState? bootstrap,
}) {
  final intents = activityIntents ?? const <SwapIntent>[];
  final activityStore = store ?? HardwareDepositActivityStore()
    ..records = [
      for (final intent in intents) SwapIntentRecord.fromIntent(intent),
    ];
  final preferencesStore = _FakeSwapComposerPreferencesStore();
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(bootstrap ?? _bootstrap),
      swapFeatureEnabledProvider.overrideWithValue(true),
      addressBookRepositoryProvider.overrideWithValue(
        _FakeAddressBookRepository(),
      ),
      if (swapNotifier != null)
        swapStateProvider.overrideWith(swapNotifier)
      else if (order != null)
        swapStateProvider.overrideWith(
          () => HardwareDepositSwapNotifier(order: order),
        ),
      swapActivityTrackerProvider.overrideWith(
        (ref) => SwapActivityTracker(
          activityStore: activityStore,
          swapProvider: ref.read(swapIntentProvider),
        ),
      ),
      swapInitialIntentsProvider.overrideWithValue(intents),
      swapActivityStoreProvider.overrideWithValue(activityStore),
      swapComposerPreferencesStoreProvider.overrideWithValue(preferencesStore),
      swapIntentProvider.overrideWithValue(swapProvider ?? _FakeSwapProvider()),
      swapDepositSenderProvider.overrideWithValue(_FakeSwapDepositSender()),
      swapHardwareSigningServiceProvider.overrideWithValue(
        hardwareSigningService ?? _FakeSwapHardwareSigningService(),
      ),
      swapStatusPollIntervalProvider.overrideWithValue(
        const Duration(hours: 1),
      ),
      swapPriceRefreshIntervalProvider.overrideWithValue(
        const Duration(hours: 1),
      ),
      syncProvider.overrideWith(
        () => FakeSyncNotifier(
          SyncState(
            accountUuid: 'account-1',
            hasAccountScopedData: true,
            spendableBalance: BigInt.from(100000000),
            totalBalance: BigInt.from(100000000),
          ),
        ),
      ),
    ],
    child: MaterialApp.router(
      localizationsDelegates: appLocalizationsDelegates,
      routerConfig: router,
      // A swap under way animates forever, and would never settle.
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: true),
        child: AppTheme(data: AppThemeData.light, child: child!),
      ),
    ),
  );
}

final _reviewQuote = SwapQuote(
  direction: SwapDirection.zecToExternal,
  sellAsset: SwapAsset.zec,
  receiveAsset: SwapAsset.usdc,
  externalAsset: SwapAsset.usdc,
  sellAmount: 0.003,
  receiveAmount: 0.21,
  minimumReceiveAmount: 0.20,
  providerLabel: 'NEAR Intents',
  feeLabel: 'Included in shown rate',
  expiryLabel: '07:12',
  sellAmountBaseUnits: BigInt.from(300000),
  depositInstruction: const SwapDepositInstruction(
    asset: SwapAsset.zec,
    address: 't1mobile-deposit',
    expiresInLabel: '07:12',
    reuseWarning: 'Do not reuse this address',
  ),
);

const _reviewAddressPlan = SwapAddressPlan(
  direction: SwapDirection.zecToExternal,
  externalAsset: SwapAsset.usdc,
  userExternalAddress: '0xrecipient',
  walletZecAddress: 'u1mobilehardware',
  oneClickRecipient: '0xrecipient',
  oneClickRefundTo: 'u1mobilehardware',
);

class _ReviewStartSwapNotifier extends SwapNotifier {
  _ReviewStartSwapNotifier(this.intent);

  final SwapIntent intent;

  /// Holds the start until completed with whether it succeeds.
  Completer<bool>? gate;

  @override
  SwapState build() {
    return const SwapState(
      direction: SwapDirection.zecToExternal,
      amountText: '0.003',
      receiveAmountText: '',
      destinationText: '0xrecipient',
      externalAsset: SwapAsset.usdc,
      reviewVisible: true,
      intents: [],
    ).copyWith(
      reviewQuote: _reviewQuote,
      reviewAddressPlan: _reviewAddressPlan,
      reviewAccountUuid: 'account-1',
    );
  }

  @override
  Future<SwapStartResult?> startIntent() async {
    if (gate case final gate? when !await gate.future) return null;
    state = state.copyWith(
      reviewVisible: false,
      pendingHardwareSigningIntent: intent,
      startSubmitting: false,
      clearReview: true,
      clearStatusError: true,
      clearSelectedIntent: true,
    );
    return SwapStartedHardwareSigning(intent.id);
  }
}

final _bootstrap = AppBootstrapState(
  initialLocation: '/activity/swap/${_hardwareIntent.id}',
  initialAccountState: const AccountState(
    accounts: [
      AccountInfo(
        uuid: 'account-1',
        name: 'Keystone',
        order: 0,
        profilePictureId: kDefaultProfilePictureId,
        isHardware: true,
      ),
    ],
    activeAccountUuid: 'account-1',
    activeAddress: 'u1mobilehardware',
  ),
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: 'main',
  rpcEndpointConfig: defaultRpcEndpointConfig('main'),
  themeMode: ThemeMode.system,
  privacyModeEnabled: false,
  isPasswordConfigured: true,
  isUnlocked: true,
  passwordRotationRecoveryFailed: false,
);

final _ledgerBootstrap = AppBootstrapState(
  initialLocation: '/activity/swap/${_hardwareIntent.id}',
  initialAccountState: const AccountState(
    accounts: [
      AccountInfo(
        uuid: 'account-1',
        name: 'Ledger',
        order: 0,
        profilePictureId: kDefaultProfilePictureId,
        isHardware: true,
        hardwareSignerKind: HardwareSignerKind.ledger,
      ),
    ],
    activeAccountUuid: 'account-1',
    activeAddress: 'u1mobilehardware',
  ),
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: 'main',
  rpcEndpointConfig: defaultRpcEndpointConfig('main'),
  themeMode: ThemeMode.system,
  privacyModeEnabled: false,
  isPasswordConfigured: true,
  isUnlocked: true,
  passwordRotationRecoveryFailed: false,
);

class _FakeSwapProvider implements SwapProvider {
  int submitDepositTransactionCalls = 0;

  @override
  String get providerLabel => 'NEAR Intents';

  @override
  Future<List<SwapAsset>> listSupportedExternalAssets() async {
    return const [SwapAsset.usdc];
  }

  @override
  Future<SwapQuote> quote(SwapQuoteRequest request) {
    throw UnimplementedError();
  }

  @override
  Future<SwapIntentSnapshot> startSwap(SwapQuote quote) {
    throw UnimplementedError();
  }

  @override
  Future<SwapIntentSnapshot> getStatus(String intentId, {String? depositMemo}) {
    throw UnimplementedError();
  }

  @override
  Future<SwapIntentSnapshot> submitDepositTransaction({
    required String depositAddress,
    required String txHash,
    String? depositMemo,
    String? nearSenderAccount,
  }) async {
    submitDepositTransactionCalls += 1;
    return SwapIntentSnapshot(
      id: _hardwareIntent.id,
      providerLabel: providerLabel,
      pairText: _hardwareIntent.pair,
      sellAmountText: _hardwareIntent.sellAmount,
      receiveEstimateText: _hardwareIntent.receiveEstimate,
      status: SwapIntentStatus.depositObserved,
      nextAction: 'Waiting for swap provider confirmation.',
      originChainTxHash: txHash,
      depositInstruction: const SwapDepositInstruction(
        asset: SwapAsset.zec,
        address: 't1mobile-deposit',
        expiresInLabel: '1 hour',
        reuseWarning: 'Use this deposit address only once.',
      ),
    );
  }
}

class _FakeSwapDepositSender implements SwapDepositSender {
  @override
  Future<BigInt> estimateZecDepositFee({
    required String accountUuid,
    required SwapQuote quote,
  }) async {
    return BigInt.from(10000);
  }

  @override
  Future<SwapDepositBroadcastResult> sendZecDeposit({
    required String accountUuid,
    required SwapQuote quote,
  }) async {
    return const SwapDepositBroadcastResult(
      txHash: 'mobile-zec-deposit-tx',
      status: SwapDepositBroadcastStatus.broadcasted,
    );
  }
}

class _FakeSwapHardwareSigningService implements SwapHardwareSigningService {
  _FakeSwapHardwareSigningService({
    this.broadcastError,
    this.broadcastGate,
    this.onBroadcast,
  });

  /// Thrown instead of a broadcast result.
  final Object? broadcastError;

  /// Holds the send open until completed.
  final Completer<void>? broadcastGate;

  /// Runs as the deposit is handed over to be sent.
  final VoidCallback? onBroadcast;
  final discardedDrafts = <BigInt>[];
  final signatures = <List<int>>[];

  @override
  Future<SwapHardwarePcztDraft> createZecDepositPczt({
    required String accountUuid,
    required SwapIntent intent,
  }) async {
    return SwapHardwarePcztDraft(
      accountUuid: accountUuid,
      pcztBytes: const [1, 2, 3],
      needsSaplingParams: false,
      feeZatoshi: BigInt.from(10000),
      proposalId: BigInt.one,
      sendFlowId: 'test-swap-hardware',
    );
  }

  @override
  Future<List<String>> encodeSigningUrParts({
    required SwapHardwarePcztDraft draft,
  }) async {
    return const ['ur:zcash-sign-batch/test'];
  }

  @override
  Future<List<int>> decodeSigningResponse({
    required SwapHardwarePcztDraft draft,
    required List<int> responseCbor,
  }) async {
    return const [10, 11];
  }

  @override
  Future<List<int>> addProofsForSigning({
    required SwapHardwarePcztDraft draft,
    String? spendParamsPath,
    String? outputParamsPath,
  }) async {
    return const [7, 8, 9];
  }

  @override
  String depositTxid(List<int> pcztWithProofsBytes) =>
      'hardware-broadcast-txid';

  @override
  Future<void> discardPcztDraft({required SwapHardwarePcztDraft draft}) async {
    discardedDrafts.add(draft.proposalId);
  }

  @override
  Future<void> settlePcztDraftAfterLedgerBroadcast({
    required SwapHardwarePcztDraft draft,
    required String? status,
  }) async {
    discardedDrafts.add(draft.proposalId);
  }

  @override
  Future<rust_sync.ExtractAndBroadcastPcztResult> broadcastSignedPczt({
    required SwapHardwarePcztDraft draft,
    required List<int> pcztWithProofsBytes,
    required List<int> pcztWithSignaturesBytes,
    String? spendParamsPath,
    String? outputParamsPath,
  }) async {
    signatures.add(pcztWithSignaturesBytes);
    onBroadcast?.call();
    await broadcastGate?.future;
    final error = broadcastError;
    if (error != null) throw error;
    return const rust_sync.ExtractAndBroadcastPcztResult(
      notices: [],
      txid: 'hardware-broadcast-txid',
      status: SwapDepositBroadcastStatus.broadcasted,
      message: null,
    );
  }
}

class _FakeAddressBookRepository implements AddressBookRepository {
  @override
  Future<List<AddressBookContact>> loadContacts() async {
    return const [];
  }

  @override
  Future<void> saveContacts(List<AddressBookContact> contacts) async {}
}

class _FakeSwapComposerPreferencesStore
    implements SwapComposerPreferencesStore {
  @override
  Future<SwapComposerPreferences?> loadPreferences({
    required String accountUuid,
  }) async {
    return null;
  }

  @override
  Future<void> savePreferences({
    required String accountUuid,
    required SwapComposerPreferences preferences,
  }) async {}
}
