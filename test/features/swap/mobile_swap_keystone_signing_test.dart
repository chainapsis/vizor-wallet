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
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/address_book/models/address_book_contact.dart';
import 'package:zcash_wallet/src/features/address_book/providers/address_book_provider.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_activity_navigation.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_deposit_broadcast_result.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_models.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_hardware_broadcast_result.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_activity_store.dart';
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

  for (final private in [false, true]) {
    testWidgets(
      'mobile Pay offers external funding only for public deposits (private=$private)',
      (tester) async {
        final intent = _hardwareIntent.copyWith(
          privateAddress: private,
          payMode: true,
        );
        final router = GoRouter(
          initialLocation: '/activity/swap/${intent.id}',
          routes: [
            GoRoute(
              path: '/activity/swap/:swapId',
              builder: (_, state) => SwapActivityDetailSurface(
                intentId: intent.id,
                returnTarget: SwapActivityReturnTarget.activity,
                layout: SwapActivityDetailLayout.mobile,
              ),
            ),
          ],
        );
        await tester.pumpWidget(_app(router, activityIntents: [intent]));
        await tester.pumpAndSettle();
        expect(find.text('Deposit ZEC'), findsOneWidget);
        for (final key in [
          'swap_activity_deposit_qr_panel',
          'swap_copy_deposit_address',
          'swap_copy_deposit_amount',
        ]) {
          expect(
            find.byKey(ValueKey(key)),
            private ? findsNothing : findsOneWidget,
          );
        }
      },
    );
  }

  testWidgets('hardware ZEC deposit opens mobile Keystone signing route', (
    tester,
  ) async {
    Object? capturedExtra;
    final router = GoRouter(
      initialLocation: '/activity/swap/${_hardwareIntent.id}',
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
          path: '/swap/keystone-sign',
          builder: (_, state) {
            capturedExtra = state.extra;
            return const SizedBox(
              key: ValueKey('mobile_swap_keystone_sign_route'),
            );
          },
        ),
      ],
    );

    await tester.pumpWidget(_app(router));
    await tester.pumpAndSettle();

    expect(find.text('Deposit ZEC'), findsOneWidget);
    expect(find.text('Get signature'), findsNothing);

    await tester.tap(find.text('Deposit ZEC'));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('mobile_swap_keystone_sign_route')),
      findsOneWidget,
    );
    expect(capturedExtra, isA<MobileSwapKeystoneSignArgs>());
    final args = capturedExtra! as MobileSwapKeystoneSignArgs;
    expect(args.intent.id, _hardwareIntent.id);
  });

  testWidgets('Ledger ZEC deposit opens its dedicated mobile signing route', (
    tester,
  ) async {
    Object? capturedExtra;
    final router = GoRouter(
      initialLocation: '/activity/swap/${_hardwareIntent.id}',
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
          path: '/swap/keystone-sign',
          builder: (_, _) =>
              const SizedBox(key: ValueKey('mobile_swap_keystone_sign_route')),
        ),
        GoRoute(
          path: '/swap/ledger-sign',
          builder: (_, state) {
            capturedExtra = state.extra;
            return const SizedBox(
              key: ValueKey('mobile_swap_ledger_sign_route'),
            );
          },
        ),
      ],
    );

    await tester.pumpWidget(_app(router, bootstrap: _ledgerBootstrap));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Deposit ZEC'));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('mobile_swap_ledger_sign_route')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('mobile_swap_keystone_sign_route')),
      findsNothing,
    );
    expect(capturedExtra, isA<MobileSwapLedgerSignArgs>());
  });

  testWidgets('auto-sign skips the mobile ZEC deposit page', (tester) async {
    Object? capturedExtra;
    final router = GoRouter(
      initialLocation:
          '/activity/swap/${_hardwareIntent.id}?$swapActivitySignQueryKey=$swapActivitySignZecDepositValue',
      routes: [
        GoRoute(
          path: '/activity/swap/:swapId',
          builder: (_, state) => SwapActivityDetailSurface(
            intentId: state.pathParameters['swapId'] ?? '',
            returnTarget: SwapActivityReturnTarget.activity,
            autoSignZecDeposit:
                state.uri.queryParameters[swapActivitySignQueryKey] ==
                swapActivitySignZecDepositValue,
            layout: SwapActivityDetailLayout.mobile,
          ),
        ),
        GoRoute(
          path: '/swap/keystone-sign',
          builder: (_, state) {
            capturedExtra = state.extra;
            return const SizedBox(
              key: ValueKey('mobile_swap_keystone_sign_route'),
            );
          },
        ),
      ],
    );

    await tester.pumpWidget(_app(router));
    await tester.pumpAndSettle();

    expect(find.text('Deposit ZEC'), findsNothing);
    expect(
      find.byKey(const ValueKey('mobile_swap_keystone_sign_route')),
      findsOneWidget,
    );
    expect(capturedExtra, isA<MobileSwapKeystoneSignArgs>());
    final args = capturedExtra! as MobileSwapKeystoneSignArgs;
    expect(args.intent.id, _hardwareIntent.id);
  });

  testWidgets('auto-sign resumes a pending Ledger deposit on Ledger route', (
    tester,
  ) async {
    Object? capturedExtra;
    final router = GoRouter(
      initialLocation:
          '/activity/swap/${_hardwareIntent.id}?$swapActivitySignQueryKey=$swapActivitySignZecDepositValue',
      routes: [
        GoRoute(
          path: '/activity/swap/:swapId',
          builder: (_, state) => SwapActivityDetailSurface(
            intentId: state.pathParameters['swapId'] ?? '',
            returnTarget: SwapActivityReturnTarget.activity,
            autoSignZecDeposit: true,
            layout: SwapActivityDetailLayout.mobile,
          ),
        ),
        GoRoute(
          path: '/swap/ledger-sign',
          builder: (_, state) {
            capturedExtra = state.extra;
            return const SizedBox(
              key: ValueKey('mobile_swap_ledger_sign_route'),
            );
          },
        ),
      ],
    );

    await tester.pumpWidget(_app(router, bootstrap: _ledgerBootstrap));
    await tester.pumpAndSettle();

    expect(find.text('Deposit ZEC'), findsNothing);
    expect(
      find.byKey(const ValueKey('mobile_swap_ledger_sign_route')),
      findsOneWidget,
    );
    expect(capturedExtra, isA<MobileSwapLedgerSignArgs>());
  });

  testWidgets('review-start Ledger swap never opens Keystone QR route', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(430, 932);
    Object? capturedExtra;
    final router = GoRouter(
      initialLocation: '/swap/review',
      routes: [
        GoRoute(
          path: '/swap/review',
          builder: (_, _) => const MobileSwapReviewScreen(),
        ),
        GoRoute(
          path: '/swap/ledger-sign',
          builder: (_, state) {
            capturedExtra = state.extra;
            return const SizedBox(
              key: ValueKey('mobile_swap_ledger_sign_route'),
            );
          },
        ),
        GoRoute(
          path: '/swap/keystone-sign',
          builder: (_, _) =>
              const SizedBox(key: ValueKey('mobile_swap_keystone_sign_route')),
        ),
      ],
    );

    await tester.pumpWidget(
      _app(
        router,
        bootstrap: _ledgerBootstrap,
        swapNotifier: () => _ReviewStartSwapNotifier(_hardwareIntent),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirm & swap'));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('mobile_swap_ledger_sign_route')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('mobile_swap_keystone_sign_route')),
      findsNothing,
    );
    final args = capturedExtra! as MobileSwapLedgerSignArgs;
    expect(args.startedFromReview, isTrue);
    expect(args.returnTarget, SwapActivityReturnTarget.swap);
  });

  testWidgets('review-start hardware ZEC swap goes directly to signing route', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(430, 932);
    Object? capturedExtra;
    final router = GoRouter(
      initialLocation: '/swap/review',
      routes: [
        GoRoute(
          path: '/swap/review',
          builder: (_, _) => const MobileSwapReviewScreen(),
        ),
        GoRoute(
          path: '/swap/keystone-sign',
          builder: (_, state) {
            capturedExtra = state.extra;
            return const SizedBox(
              key: ValueKey('mobile_swap_keystone_sign_route'),
            );
          },
        ),
        GoRoute(
          path: '/activity/swap/:swapId',
          builder: (_, _) => const SizedBox(
            key: ValueKey('mobile_swap_activity_detail_route'),
          ),
        ),
      ],
    );

    await tester.pumpWidget(
      _app(
        router,
        swapNotifier: () => _ReviewStartSwapNotifier(_hardwareIntent),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Confirm & swap'), findsOneWidget);

    await tester.tap(find.text('Confirm & swap'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(
      find.byKey(
        const ValueKey('mobile_swap_review_inactive_notice'),
        skipOffstage: false,
      ),
      findsNothing,
    );
    expect(
      find.byKey(
        const ValueKey('mobile_swap_review_content'),
        skipOffstage: false,
      ),
      findsOneWidget,
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('mobile_swap_keystone_sign_route')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('mobile_swap_activity_detail_route')),
      findsNothing,
    );
    expect(
      find.byType(MobileSwapReviewScreen, skipOffstage: false),
      findsOneWidget,
    );
    expect(
      find.byKey(
        const ValueKey('mobile_swap_review_content'),
        skipOffstage: false,
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(
        const ValueKey('mobile_swap_review_inactive_notice'),
        skipOffstage: false,
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(
        const ValueKey('swap_review_return_to_swap_button'),
        skipOffstage: false,
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('swap_start_button'), skipOffstage: false),
      findsNothing,
    );
    expect(capturedExtra, isA<MobileSwapKeystoneSignArgs>());
    final args = capturedExtra! as MobileSwapKeystoneSignArgs;
    expect(args.intent.id, _hardwareIntent.id);
    expect(args.startedFromReview, isTrue);
    expect(args.returnTarget, SwapActivityReturnTarget.swap);
    expect(router.canPop(), isTrue);
  });

  testWidgets('review-start signing cancel clears pending intent and returns', (
    tester,
  ) async {
    late _PendingSigningSwapNotifier swapNotifier;
    final hardwareSigningService = _FakeSwapHardwareSigningService();
    final router = GoRouter(
      initialLocation: '/swap/keystone-sign',
      routes: [
        GoRoute(
          path: '/swap/keystone-sign',
          builder: (_, _) => MobileSwapKeystoneSignScreen(
            args: MobileSwapKeystoneSignArgs.fromReview(
              intent: _hardwareIntent,
            ),
          ),
        ),
        GoRoute(
          path: '/swap',
          builder: (_, _) => const SizedBox(key: ValueKey('mobile_swap_route')),
        ),
      ],
    );

    await tester.pumpWidget(
      _app(
        router,
        swapNotifier: () {
          swapNotifier = _PendingSigningSwapNotifier(_hardwareIntent);
          return swapNotifier;
        },
        hardwareSigningService: hardwareSigningService,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Cancel'), findsOneWidget);

    final release = Completer<void>();
    hardwareSigningService.releaseCompleter = release;
    await tester.tap(find.text('Cancel'));
    await tester.pump();
    expect(find.byType(MobileSwapKeystoneSignScreen), findsOneWidget);
    release.complete();
    await tester.pumpAndSettle();

    expect(swapNotifier.pendingCleared, isTrue);
    expect(hardwareSigningService.discardedDrafts, [BigInt.one]);
    expect(find.byKey(const ValueKey('mobile_swap_route')), findsOneWidget);
    expect(router.routerDelegate.currentConfiguration.uri.toString(), '/swap');
  });

  testWidgets('review-start pushed signing back clears pending intent', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(430, 932);
    late _ReviewStartSwapNotifier swapNotifier;
    final router = GoRouter(
      initialLocation: '/swap/review',
      routes: [
        GoRoute(
          path: '/swap/review',
          builder: (_, _) => const MobileSwapReviewScreen(),
        ),
        GoRoute(
          path: '/swap/keystone-sign',
          builder: (_, state) => MobileSwapKeystoneSignScreen(
            args: state.extra! as MobileSwapKeystoneSignArgs,
          ),
        ),
        GoRoute(
          path: '/swap',
          builder: (_, _) => const SizedBox(key: ValueKey('mobile_swap_route')),
        ),
      ],
    );

    await tester.pumpWidget(
      _app(
        router,
        swapNotifier: () {
          swapNotifier = _ReviewStartSwapNotifier(_hardwareIntent);
          return swapNotifier;
        },
        hardwareSigningService: _FakeSwapHardwareSigningService(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Confirm & swap'));
    await tester.pumpAndSettle();

    expect(find.byType(MobileSwapKeystoneSignScreen), findsOneWidget);
    expect(router.canPop(), isTrue);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(swapNotifier.pendingCleared, isTrue);
    expect(
      find.byKey(const ValueKey('mobile_swap_review_inactive_notice')),
      findsNothing,
    );
    expect(router.routerDelegate.currentConfiguration.uri.toString(), '/swap');

    expect(find.byKey(const ValueKey('mobile_swap_route')), findsOneWidget);
    expect(router.routerDelegate.currentConfiguration.uri.toString(), '/swap');
  });

  testWidgets(
    'review-start signing success records activity and opens detail',
    (tester) async {
      ValueChanged<ScanResult>? completeScan;
      late _ReviewSuccessSwapNotifier swapNotifier;
      final router = GoRouter(
        initialLocation: '/swap/keystone-sign',
        routes: [
          GoRoute(
            path: '/swap/keystone-sign',
            builder: (_, _) => MobileSwapKeystoneSignScreen(
              args: MobileSwapKeystoneSignArgs.fromReview(
                intent: _hardwareIntent,
              ),
              scannerBuilder: (_, onComplete, _, _) {
                completeScan = onComplete;
                return const SizedBox(
                  key: ValueKey('fake_mobile_swap_keystone_scanner'),
                );
              },
              forceScannerActiveForTesting: true,
              signedPcztDecoder: (_) async =>
                  Uint8List.fromList(const [10, 11]),
            ),
          ),
          GoRoute(
            path: '/activity/swap/:swapId',
            builder: (_, state) => SizedBox(
              key: const ValueKey('mobile_swap_activity_detail_route'),
              child: Text(state.pathParameters['swapId'] ?? ''),
            ),
          ),
        ],
      );

      await tester.pumpWidget(
        _app(
          router,
          swapNotifier: () {
            swapNotifier = _ReviewSuccessSwapNotifier(_hardwareIntent);
            return swapNotifier;
          },
          hardwareSigningService: _FakeSwapHardwareSigningService(),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Next step'));
      await tester.pump();

      completeScan!(
        const ScanResult(urType: 'zcash-batch-sig-result', data: [1, 2, 3]),
      );
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();

      expect(swapNotifier.recordedBroadcast?.txHash, 'hardware-broadcast-txid');
      expect(swapNotifier.pendingCleared, isTrue);
      expect(
        find.byKey(const ValueKey('mobile_swap_activity_detail_route')),
        findsOneWidget,
      );
      expect(find.text(_hardwareIntent.id), findsOneWidget);
      expect(
        router.routerDelegate.currentConfiguration.uri.toString(),
        '/activity/swap/${_hardwareIntent.id}?from=swap',
      );
    },
  );

  testWidgets('review-start hardware pay routes signing with pay target', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(430, 932);
    Object? capturedExtra;
    final router = GoRouter(
      initialLocation: '/pay/review',
      routes: [
        GoRoute(
          path: '/pay/review',
          builder: (_, _) => const MobileSwapReviewScreen(payMode: true),
        ),
        GoRoute(
          path: '/swap/keystone-sign',
          builder: (_, state) {
            capturedExtra = state.extra;
            return const SizedBox(
              key: ValueKey('mobile_swap_keystone_sign_route'),
            );
          },
        ),
        GoRoute(
          path: '/pay/submitted/:intentId',
          builder: (_, _) =>
              const SizedBox(key: ValueKey('mobile_pay_submitted_route')),
        ),
      ],
    );

    late _DelayedReviewStartSwapNotifier swapNotifier;
    await tester.pumpWidget(
      _app(
        router,
        swapNotifier: () {
          swapNotifier = _DelayedReviewStartSwapNotifier(_hardwareIntent);
          return swapNotifier;
        },
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Confirm & pay'), findsOneWidget);

    await tester.tap(find.text('Confirm & pay'));
    await tester.pump();

    expect(
      find.byKey(const ValueKey('mobile_swap_keystone_sign_route')),
      findsNothing,
    );

    swapNotifier.completeStart();
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('mobile_swap_keystone_sign_route')),
      findsOneWidget,
    );
    expect(capturedExtra, isA<MobileSwapKeystoneSignArgs>());
    final args = capturedExtra! as MobileSwapKeystoneSignArgs;
    expect(args.intent.id, _hardwareIntent.id);
    expect(args.startedFromReview, isTrue);
    expect(args.returnTarget, SwapActivityReturnTarget.pay);
    // The pay review underneath went inactive with pay-branded actions, not
    // the swap fallback.
    expect(
      find.byKey(
        const ValueKey('mobile_pay_review_return_to_pay_button'),
        skipOffstage: false,
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(
        const ValueKey('mobile_pay_review_confirm_button'),
        skipOffstage: false,
      ),
      findsNothing,
    );
    expect(
      find.byKey(
        const ValueKey('mobile_pay_review_cancel_button'),
        skipOffstage: false,
      ),
      findsNothing,
    );
  });

  testWidgets('review-start Ledger pay uses Ledger route and pay target', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(430, 932);
    Object? capturedExtra;
    final router = GoRouter(
      initialLocation: '/pay/review',
      routes: [
        GoRoute(
          path: '/pay/review',
          builder: (_, _) => const MobileSwapReviewScreen(payMode: true),
        ),
        GoRoute(
          path: '/swap/ledger-sign',
          builder: (_, state) {
            capturedExtra = state.extra;
            return const SizedBox(
              key: ValueKey('mobile_swap_ledger_sign_route'),
            );
          },
        ),
      ],
    );

    await tester.pumpWidget(
      _app(
        router,
        bootstrap: _ledgerBootstrap,
        swapNotifier: () => _ReviewStartSwapNotifier(_hardwareIntent),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirm & pay'));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('mobile_swap_ledger_sign_route')),
      findsOneWidget,
    );
    final args = capturedExtra! as MobileSwapLedgerSignArgs;
    expect(args.startedFromReview, isTrue);
    expect(args.returnTarget, SwapActivityReturnTarget.pay);
  });

  for (final systemBack in [false, true]) {
    testWidgets(
      'review-start pay signing ${systemBack ? 'back' : 'cancel'} returns to the pay composer',
      (tester) async {
        late _PendingSigningSwapNotifier swapNotifier;
        final router = GoRouter(
          initialLocation: '/swap/keystone-sign',
          routes: [
            GoRoute(
              path: '/swap/keystone-sign',
              builder: (_, _) => MobileSwapKeystoneSignScreen(
                args: MobileSwapKeystoneSignArgs.fromReview(
                  intent: _hardwareIntent,
                  returnTarget: SwapActivityReturnTarget.pay,
                ),
              ),
            ),
            GoRoute(
              path: '/pay',
              builder: (_, _) =>
                  const SizedBox(key: ValueKey('mobile_pay_route')),
            ),
          ],
        );

        await tester.pumpWidget(
          _app(
            router,
            swapNotifier: () {
              swapNotifier = _PendingSigningSwapNotifier(_hardwareIntent);
              return swapNotifier;
            },
            hardwareSigningService: _FakeSwapHardwareSigningService(),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Cancel'), findsOneWidget);

        if (systemBack) {
          await tester.binding.handlePopRoute();
        } else {
          await tester.tap(find.text('Cancel'));
        }
        await tester.pumpAndSettle();

        expect(swapNotifier.pendingCleared, isTrue);
        expect(find.byKey(const ValueKey('mobile_pay_route')), findsOneWidget);
        expect(
          router.routerDelegate.currentConfiguration.uri.toString(),
          '/pay',
        );
      },
    );
  }

  testWidgets(
    'review-start pay signing success opens the pay submitted screen',
    (tester) async {
      ValueChanged<ScanResult>? completeScan;
      late _ReviewSuccessSwapNotifier swapNotifier;
      final router = GoRouter(
        initialLocation: '/swap/keystone-sign',
        routes: [
          GoRoute(
            path: '/swap/keystone-sign',
            builder: (_, _) => MobileSwapKeystoneSignScreen(
              args: MobileSwapKeystoneSignArgs.fromReview(
                intent: _hardwareIntent,
                returnTarget: SwapActivityReturnTarget.pay,
              ),
              scannerBuilder: (_, onComplete, _, _) {
                completeScan = onComplete;
                return const SizedBox(
                  key: ValueKey('fake_mobile_swap_keystone_scanner'),
                );
              },
              forceScannerActiveForTesting: true,
              signedPcztDecoder: (_) async =>
                  Uint8List.fromList(const [10, 11]),
            ),
          ),
          GoRoute(
            path: '/pay/submitted/:intentId',
            builder: (_, state) => SizedBox(
              key: const ValueKey('mobile_pay_submitted_route'),
              child: Text(state.pathParameters['intentId'] ?? ''),
            ),
          ),
          GoRoute(
            path: '/activity/swap/:swapId',
            builder: (_, _) => const SizedBox(
              key: ValueKey('mobile_swap_activity_detail_route'),
            ),
          ),
        ],
      );

      await tester.pumpWidget(
        _app(
          router,
          swapNotifier: () {
            swapNotifier = _ReviewSuccessSwapNotifier(_hardwareIntent);
            return swapNotifier;
          },
          hardwareSigningService: _FakeSwapHardwareSigningService(),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Next step'));
      await tester.pump();

      completeScan!(
        const ScanResult(urType: 'zcash-batch-sig-result', data: [1, 2, 3]),
      );
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();

      expect(swapNotifier.recordedBroadcast?.txHash, 'hardware-broadcast-txid');
      expect(swapNotifier.pendingCleared, isTrue);
      expect(
        find.byKey(const ValueKey('mobile_pay_submitted_route')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('mobile_swap_activity_detail_route')),
        findsNothing,
      );
      expect(find.text(_hardwareIntent.id), findsOneWidget);
      expect(
        router.routerDelegate.currentConfiguration.uri.toString(),
        '/pay/submitted/${_hardwareIntent.id}',
      );
    },
  );

  for (final payMode in [false, true]) {
    testWidgets(
      'pushed review receives saved Keystone result and replaces the flow '
      '(pay=$payMode)',
      (tester) async {
        tester.view.physicalSize = const Size(430, 932);
        ValueChanged<ScanResult>? completeScan;
        late _ReviewSuccessSwapNotifier swapNotifier;
        final composerPath = payMode ? '/pay' : '/swap';
        final router = GoRouter(
          initialLocation: composerPath,
          routes: [
            GoRoute(
              path: composerPath,
              builder: (_, _) => const Text('Composer'),
            ),
            GoRoute(
              path: '$composerPath/review',
              builder: (_, _) => MobileSwapReviewScreen(payMode: payMode),
            ),
            GoRoute(
              path: '/swap/keystone-sign',
              builder: (_, state) => MobileSwapKeystoneSignScreen(
                args: state.extra! as MobileSwapKeystoneSignArgs,
                scannerBuilder: (_, onComplete, _, _) {
                  completeScan = onComplete;
                  return const SizedBox();
                },
                forceScannerActiveForTesting: true,
                signedPcztDecoder: (_) async => Uint8List.fromList([10, 11]),
              ),
            ),
            GoRoute(
              path: payMode
                  ? '/pay/submitted/:intentId'
                  : '/activity/swap/:intentId',
              builder: (_, _) => const Text('Saved receipt'),
            ),
          ],
        );
        addTearDown(router.dispose);
        await tester.pumpWidget(
          _app(
            router,
            swapNotifier: () {
              swapNotifier = _ReviewSuccessSwapNotifier(_hardwareIntent);
              return swapNotifier;
            },
            hardwareSigningService: _FakeSwapHardwareSigningService(),
          ),
        );
        await tester.pumpAndSettle();
        unawaited(router.push<void>('$composerPath/review'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(
            ValueKey(
              payMode
                  ? 'mobile_pay_review_confirm_button'
                  : 'swap_start_button',
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(MobileSwapKeystoneSignScreen), findsOneWidget);
        await tester.tap(find.text('Next step'));
        await tester.pump();
        completeScan!(
          const ScanResult(urType: 'zcash-batch-sig-result', data: [1, 2, 3]),
        );
        await tester.pumpAndSettle();
        expect(
          swapNotifier.recordedBroadcast?.txHash,
          'hardware-broadcast-txid',
        );
        expect(swapNotifier.recordCount, 1);
        expect(swapNotifier.pendingCleared, isTrue);
        expect(find.text('Saved receipt'), findsOneWidget);
        expect(
          find.byType(MobileSwapReviewScreen, skipOffstage: false),
          findsNothing,
        );
        expect(
          find.byType(MobileSwapKeystoneSignScreen, skipOffstage: false),
          findsNothing,
        );
        expect(router.canPop(), isTrue);
        router.pop();
        await tester.pumpAndSettle();
        expect(find.text('Composer'), findsOneWidget);
        expect(router.canPop(), isFalse);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final payMode in [false, true]) {
    testWidgets('review replaces itself after Ledger returns its saved result '
        '(pay=$payMode)', (tester) async {
      tester.view.physicalSize = const Size(430, 932);
      final composerPath = payMode ? '/pay' : '/swap';
      final router = GoRouter(
        initialLocation: composerPath,
        routes: [
          GoRoute(
            path: composerPath,
            builder: (_, _) => const Text('Composer'),
          ),
          GoRoute(
            path: '$composerPath/review',
            builder: (_, _) => MobileSwapReviewScreen(payMode: payMode),
          ),
          GoRoute(
            path: '/swap/ledger-sign',
            builder: (context, _) => TextButton(
              onPressed: () => context.pop(
                const MobileSwapLedgerSignSuccess(
                  SwapHardwareBroadcastResult(
                    txHash: 'saved-txid',
                    status: 'broadcasted',
                  ),
                ),
              ),
              child: const Text('Return saved result'),
            ),
          ),
          GoRoute(
            path: payMode
                ? '/pay/submitted/:intentId'
                : '/activity/swap/:intentId',
            builder: (_, _) => const Text('Saved receipt'),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        _app(
          router,
          bootstrap: _ledgerBootstrap,
          swapNotifier: () => _ReviewStartSwapNotifier(_hardwareIntent),
        ),
      );
      await tester.pumpAndSettle();
      unawaited(router.push<void>('$composerPath/review'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(
          ValueKey(
            payMode ? 'mobile_pay_review_confirm_button' : 'swap_start_button',
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Return saved result'));
      await tester.pumpAndSettle();
      expect(find.text('Saved receipt'), findsOneWidget);
      expect(
        find.byType(MobileSwapReviewScreen, skipOffstage: false),
        findsNothing,
      );
      router.pop();
      await tester.pumpAndSettle();
      expect(find.text('Composer'), findsOneWidget);
      expect(router.canPop(), isFalse);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('mobile Keystone broadcast failure shows toast without submit', (
    tester,
  ) async {
    const failureMessage = 'Keystone signature could not be applied.';
    final swapProvider = _FakeSwapProvider();
    final router = GoRouter(
      initialLocation: '/activity/swap/${_hardwareIntent.id}',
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
          path: '/swap/keystone-sign',
          builder: (context, _) => Center(
            child: TextButton(
              key: const ValueKey('fail_mobile_swap_keystone_signing'),
              onPressed: () => context.pop(
                const MobileSwapKeystoneSignFailure(failureMessage),
              ),
              child: const Text('Fail signing'),
            ),
          ),
        ),
      ],
    );

    await tester.pumpWidget(_app(router, swapProvider: swapProvider));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Deposit ZEC'));
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('fail_mobile_swap_keystone_signing')),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text(failureMessage), findsOneWidget);
    expect(swapProvider.submitDepositTransactionCalls, 0);
  });
}

Widget _app(
  GoRouter router, {
  _FakeSwapProvider? swapProvider,
  SwapNotifier Function()? swapNotifier,
  SwapHardwareSigningService? hardwareSigningService,
  List<SwapIntent>? activityIntents,
  AppBootstrapState? bootstrap,
}) {
  final intents = activityIntents ?? [_hardwareIntent];
  final activityStore = _FakeSwapActivityStore(intents);
  final preferencesStore = _FakeSwapComposerPreferencesStore();
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(bootstrap ?? _bootstrap),
      swapFeatureEnabledProvider.overrideWithValue(true),
      addressBookRepositoryProvider.overrideWithValue(
        _FakeAddressBookRepository(),
      ),
      if (swapNotifier != null) swapStateProvider.overrideWith(swapNotifier),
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
      builder: (_, child) => AppTheme(data: AppThemeData.light, child: child!),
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
  bool pendingCleared = false;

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

  @override
  void clearPendingHardwareSigningIntent(String intentId) {
    if (intentId == intent.id) pendingCleared = true;
    state = state.copyWith(clearPendingHardwareSigningIntent: true);
  }
}

class _DelayedReviewStartSwapNotifier extends _ReviewStartSwapNotifier {
  _DelayedReviewStartSwapNotifier(super.intent);

  final _startCompleter = Completer<void>();

  void completeStart() => _startCompleter.complete();

  @override
  Future<SwapStartResult?> startIntent() async {
    await _startCompleter.future;
    return super.startIntent();
  }
}

class _PendingSigningSwapNotifier extends SwapNotifier {
  _PendingSigningSwapNotifier(this.intent);

  final SwapIntent intent;
  bool pendingCleared = false;

  @override
  SwapState build() {
    return const SwapState(
      direction: SwapDirection.zecToExternal,
      amountText: '',
      receiveAmountText: '',
      destinationText: '',
      externalAsset: SwapAsset.usdc,
      reviewVisible: false,
      intents: [],
    ).copyWith(pendingHardwareSigningIntent: intent);
  }

  @override
  void clearPendingHardwareSigningIntent(String intentId) {
    if (intentId == intent.id) pendingCleared = true;
    state = state.copyWith(clearPendingHardwareSigningIntent: true);
  }
}

class _ReviewSuccessSwapNotifier extends _ReviewStartSwapNotifier {
  _ReviewSuccessSwapNotifier(super.intent);

  SwapDepositBroadcastResult? recordedBroadcast;
  int recordCount = 0;

  @override
  Future<void> recordHardwareDepositBroadcast({
    required SwapIntent intent,
    required SwapDepositBroadcastResult broadcast,
  }) async {
    recordCount++;
    recordedBroadcast = broadcast;
    clearPendingHardwareSigningIntent(intent.id);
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
  final discardedDrafts = <BigInt>[];
  Completer<void>? releaseCompleter;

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
  Future<void> discardPcztDraft({required SwapHardwarePcztDraft draft}) async {
    discardedDrafts.add(draft.proposalId);
    await releaseCompleter?.future;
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

class _FakeSwapActivityStore implements SwapActivityStore {
  _FakeSwapActivityStore(List<SwapIntent> initialIntents)
    : _records = [
        for (final intent in initialIntents)
          SwapIntentRecord.fromIntent(intent),
      ];

  List<SwapIntentRecord> _records;

  @override
  Future<List<SwapIntentRecord>> loadRecords({
    required String accountUuid,
  }) async {
    return _records;
  }

  @override
  Future<void> saveRecords({
    required String accountUuid,
    required List<SwapIntentRecord> records,
  }) async {
    _records = records;
  }

  @override
  Future<void> deleteForAccount({required String accountUuid}) async {
    _records = [];
  }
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
