import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    as frb;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/app.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/config/swap_feature_config.dart';
import 'package:zcash_wallet/src/core/config/swap_navigation_config.dart';
import 'package:zcash_wallet/src/providers/swap_storefront_allowlist_provider.dart';
import 'package:zcash_wallet/src/features/activity/screens/activity_screen.dart';
import 'package:zcash_wallet/src/features/activity/screens/mobile/mobile_activity_screen.dart';
import 'package:zcash_wallet/src/features/activity/screens/swap_activity_detail_screen.dart';
import 'package:zcash_wallet/src/features/home/screens/home_screen.dart';
import 'package:zcash_wallet/src/features/migration/providers/ironwood_migration_announcement_provider.dart';
import 'package:zcash_wallet/src/features/migration/screens/ironwood_migration_flow_screen.dart';
import 'package:zcash_wallet/src/features/migration/screens/mobile/mobile_ironwood_migration_flow_screen.dart';
import 'package:zcash_wallet/src/features/pay/screens/pay_screen.dart';
import 'package:zcash_wallet/src/features/payment_links/screens/payment_links_screen.dart';
import 'package:zcash_wallet/src/features/receive/screens/receive_screen.dart';
import 'package:zcash_wallet/src/features/send/screens/mobile/mobile_send_screen.dart';
import 'package:zcash_wallet/src/features/send/screens/send_screen.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_models.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_activity_store.dart';
import 'package:zcash_wallet/src/features/swap/screens/swap_screen.dart';
import 'package:zcash_wallet/src/features/swap/screens/mobile/mobile_swap_screen.dart';
import 'package:zcash_wallet/src/features/pay/screens/mobile/mobile_pay_screen.dart';
import 'package:zcash_wallet/src/features/home/screens/mobile/mobile_home_screen.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_state_provider.dart';
import 'package:zcash_wallet/src/providers/account_models.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;

import 'fakes/fake_sync_notifier.dart';
import 'support/fake_swap_storefront_allowlist.dart';

final _swapFeatureToggleProvider =
    NotifierProvider<_SwapFeatureToggleNotifier, bool>(
      _SwapFeatureToggleNotifier.new,
    );
final _migrationFlowData = IronwoodMigrationFlowData(
  amountZatoshi: BigInt.from(10_000_000),
  accountName: 'Account 1',
  profilePictureId: 'pfp-03',
);

void main() {
  testWidgets(
    'app startup initializes the allowlist outside Home before StoreKit resolves',
    (tester) async {
      final allowlist = FakeSwapStorefrontAllowlist();
      await tester.pumpWidget(
        _appHarness(
          '/activity',
          extraOverrides: [
            iosSwapStorefrontRestrictionProvider.overrideWithValue(true),
            iosStorefrontCountryCodeProvider.overrideWith(
              (ref) => const Stream<String?>.empty(),
            ),
            swapStorefrontAllowlistProvider.overrideWith(() => allowlist),
          ],
        ),
      );
      await _pumpUntilPresent(tester, find.byType(ActivityScreen));
      expect(allowlist.builds, 1);
      expect(find.byType(ActivityScreen), findsOneWidget);
    },
  );

  testWidgets(
    'mobile mounted swap tab restores its session and home ends both sessions',
    (tester) async {
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(_appHarness('/swap', swapEnabled: true));
      await _pumpUntilPresent(tester, find.byType(MobileSwapScreen));
      await tester.pump(const Duration(milliseconds: 500));
      final originalTabState = tester.state(find.byType(MobileSwapScreen));
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ZcashWalletApp)),
        listen: false,
      );
      final notifier = container.read(swapStateProvider.notifier);
      final router = GoRouter.of(tester.element(find.byType(MobileSwapScreen)));
      notifier.updateQuoteSettings(slippageBps: 125, confidential: false);

      unawaited(router.push('/pay'));
      await _pumpUntilPresent(tester, find.byType(MobilePayScreen));
      await tester.pump(const Duration(milliseconds: 500));
      expect(container.read(swapStateProvider).slippageBps, 200);
      notifier.updateQuoteSettings(slippageBps: 300, confidential: false);

      router.pop();
      await _pumpUntilPresent(tester, find.byType(MobileSwapScreen));
      await tester.pump(const Duration(milliseconds: 500));
      expect(
        tester.state(find.byType(MobileSwapScreen)),
        same(originalTabState),
      );
      expect(container.read(swapStateProvider).payMode, isFalse);
      expect(container.read(swapStateProvider).slippageBps, 125);

      router.go('/home');
      await _pumpUntilPresent(tester, find.byType(MobileHomeScreen));
      await tester.pump(const Duration(milliseconds: 500));
      expect(container.read(swapStateProvider).slippageBps, 200);
      router.go('/pay');
      await _pumpUntilPresent(tester, find.byType(MobilePayScreen));
      await tester.pump(const Duration(milliseconds: 500));
      expect(container.read(swapStateProvider).slippageBps, 200);
    },
    tags: 'mobile',
  );

  for (final route in [
    (location: '/send', screenType: SendScreen),
    (location: '/receive', screenType: ReceiveScreen),
    (location: '/pay', screenType: PayScreen),
    (location: '/swap', screenType: SwapScreen),
  ]) {
    testWidgets(
      'required Ironwood migration leaves ${route.location} accessible',
      (tester) async {
        await tester.pumpWidget(
          _appHarness(
            route.location,
            ironwoodPostMigrationState:
                const IronwoodPostMigrationState.required(
                  network: 'main',
                  accountUuid: 'account-1',
                ),
            ironwoodHomeMigrationCtaState:
                const IronwoodHomeMigrationCtaState.start(
                  network: 'main',
                  accountUuid: 'account-1',
                ),
            ironwoodMigrationFlowData: _migrationFlowData,
            migrationReadyToStart: true,
          ),
        );

        await _pumpUntilPresent(tester, find.byType(route.screenType));

        expect(find.byType(route.screenType), findsOneWidget);
        expect(find.byType(IronwoodMigrationFlowScreen), findsNothing);
        expect(find.byType(HomeScreen), findsNothing);
      },
    );
  }

  testWidgets('mobile required migration presentation leaves send accessible', (
    tester,
  ) async {
    await tester.pumpWidget(
      _appHarness(
        '/send',
        ironwoodPostMigrationState:
            const IronwoodPostMigrationState.unavailable(),
        ironwoodHomeMigrationCtaState:
            const IronwoodHomeMigrationCtaState.start(
              network: 'main',
              accountUuid: 'account-1',
            ),
        ironwoodMigrationFlowData: _migrationFlowData,
      ),
    );

    await tester.pumpAndSettle();

    expect(find.byType(MobileSendScreen), findsOneWidget);
    expect(find.byType(MobileIronwoodMigrationFlowScreen), findsNothing);
  }, tags: 'mobile');

  testWidgets('completed Ironwood migration leaves swap route accessible', (
    tester,
  ) async {
    await tester.pumpWidget(
      _appHarness(
        '/swap',
        ironwoodPostMigrationState: const IronwoodPostMigrationState.complete(
          network: 'main',
          accountUuid: 'account-1',
        ),
      ),
    );

    await _pumpUntilPresent(tester, find.byType(SwapScreen));

    expect(find.byType(SwapScreen), findsOneWidget);
    expect(find.byType(IronwoodMigrationFlowScreen), findsNothing);
  });

  testWidgets('disabled swap route redirects to home', (tester) async {
    await tester.pumpWidget(_appHarness('/swap', swapEnabled: false));
    await tester.pumpAndSettle();

    expect(find.byType(SwapScreen), findsNothing);
    expect(find.byType(HomeScreen), findsOneWidget);
  });

  testWidgets('disabled swap leaves payment links accessible', (tester) async {
    await tester.pumpWidget(_appHarness('/payment-links', swapEnabled: false));
    await _pumpUntilPresent(tester, find.byType(PaymentLinksScreen));

    expect(find.byType(PaymentLinksScreen), findsOneWidget);
    expect(find.byType(HomeScreen), findsNothing);
  });

  testWidgets('disabled swap activity detail redirects to home', (
    tester,
  ) async {
    await tester.pumpWidget(
      _appHarness(
        '/activity/swap/swap-disabled',
        swapEnabled: false,
        swapActivityStore: _FakeSwapActivityStore([
          _swapActivityRecord(id: 'swap-disabled'),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(SwapActivityDetailScreen), findsNothing);
    expect(find.byType(HomeScreen), findsOneWidget);
  });

  testWidgets('enabling swap preserves the current route', (tester) async {
    await tester.pumpWidget(
      _appHarness(
        '/home',
        swapFeatureOverride: swapFeatureEnabledProvider.overrideWith(
          (ref) => ref.watch(_swapFeatureToggleProvider),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Activity').first);
    await tester.pumpAndSettle();
    expect(find.byType(ActivityScreen), findsOneWidget);
    expect(find.byType(HomeScreen), findsNothing);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(ZcashWalletApp)),
      listen: false,
    );
    container.read(_swapFeatureToggleProvider.notifier).setEnabled(true);
    await tester.pumpAndSettle();

    expect(find.byType(ActivityScreen), findsOneWidget);
    expect(find.byType(HomeScreen), findsNothing);
  });

  testWidgets('disabled swap hides home swap activity surface', (tester) async {
    final store = _CountingSwapActivityStore([
      _swapActivityRecord(id: 'swap-hidden-home'),
    ]);

    await tester.pumpWidget(
      _appHarness('/home', swapEnabled: false, swapActivityStore: store),
    );
    await tester.pumpAndSettle();

    expect(store.loadCount, 0);
    expect(find.text('Swapping...'), findsNothing);
  });

  testWidgets('disabled swap hides activity swap surface', (tester) async {
    final store = _CountingSwapActivityStore([
      _swapActivityRecord(id: 'swap-hidden-activity'),
    ]);

    await tester.pumpWidget(
      _appHarness('/activity', swapEnabled: false, swapActivityStore: store),
    );
    await tester.pumpAndSettle();

    expect(store.loadCount, 0);
    expect(find.text('Swapping...'), findsNothing);
  });

  for (final network in ['main', 'test']) {
    testWidgets('mobile $network Activity does not load disabled swaps', (
      tester,
    ) async {
      final store = _CountingSwapActivityStore([
        _swapActivityRecord(id: 'swap-hidden-mobile'),
      ]);
      await tester.pumpWidget(
        _appHarness(
          '/activity',
          network: network,
          swapEnabled: network == 'main' ? false : null,
          swapActivityStore: store,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(MobileActivityScreen), findsOneWidget);
      expect(store.loadCount, 0);
      expect(find.text('Swapping...'), findsNothing);

      final container = ProviderScope.containerOf(
        tester.element(find.byType(MobileActivityScreen)),
      );
      (container.read(syncProvider.notifier) as FakeSyncNotifier)
          .reportFollowupUpdated();
      await tester.pumpAndSettle();
      expect(store.loadCount, 0);
    }, tags: 'mobile');
  }

  testWidgets('testnet wallet disables swap route and activity loading', (
    tester,
  ) async {
    final store = _CountingSwapActivityStore([
      _swapActivityRecord(id: 'swap-hidden-testnet'),
    ]);

    await tester.pumpWidget(
      _appHarness(
        '/activity/swap/swap-hidden-testnet',
        network: 'test',
        swapActivityStore: store,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(SwapActivityDetailScreen), findsNothing);
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(store.loadCount, 0);
  });

  testWidgets('home recent activity includes persisted swap activity', (
    tester,
  ) async {
    await tester.pumpWidget(
      _appHarness(
        '/home',
        swapEnabled: true,
        swapActivityStore: _FakeSwapActivityStore([
          _swapActivityRecord(id: 'swap-home-1'),
        ]),
      ),
    );
    await _pumpUntilPresent(tester, find.text('Swapping...'));

    expect(find.text('Recent activity'), findsOneWidget);
    expect(find.text('Swapping...'), findsOneWidget);
    expect(find.text('-1.0000 ZEC'), findsOneWidget);

    await tester.tap(find.text('Swapping...'));
    await _pumpUntilPresent(tester, find.byType(SwapActivityDetailScreen));

    expect(
      find.byKey(const ValueKey('swap_activity_detail_page')),
      findsOneWidget,
    );
    expect(find.text('Swap in progress...'), findsOneWidget);

    await tester.tap(find.bySemanticsLabel('Back to Home'));
    await _pumpUntilAbsent(tester, find.byType(SwapActivityDetailScreen));

    expect(find.byType(HomeScreen), findsOneWidget);
    expect(find.byType(SwapActivityDetailScreen), findsNothing);
  });

  testWidgets('activity swap detail back returns to activity', (tester) async {
    await tester.pumpWidget(
      _appHarness(
        '/activity',
        swapEnabled: true,
        swapActivityStore: _FakeSwapActivityStore([
          _swapActivityRecord(id: 'swap-activity-1'),
        ]),
      ),
    );
    await _pumpUntilPresent(tester, find.text('Swapping...'));

    await tester.tap(find.text('Swapping...'));
    await _pumpUntilPresent(tester, find.byType(SwapActivityDetailScreen));

    await tester.tap(find.bySemanticsLabel('Back to Activity'));
    await _pumpUntilAbsent(tester, find.byType(SwapActivityDetailScreen));

    expect(find.byType(ActivityScreen), findsOneWidget);
    expect(find.byType(SwapActivityDetailScreen), findsNothing);
  });
}

SwapIntentRecord _swapActivityRecord({required String id}) {
  return SwapIntentRecord(
    id: id,
    providerLabel: 'NEAR Intents',
    pairText: 'ZEC -> USDC',
    sellAmountText: '1.0000 ZEC',
    receiveEstimateText: '70.170000 USDC',
    status: SwapIntentStatus.processing,
    nextAction: 'Swap is processing',
    direction: SwapDirection.zecToExternal,
    externalAsset: SwapAsset.usdc,
    depositAddress: 't1home-deposit',
    providerQuoteId: 'quote-$id',
    accountUuid: 'account-1',
    createdAt: DateTime.utc(2026, 5, 22, 10),
    updatedAt: DateTime.utc(2026, 5, 22, 10),
  );
}

Widget _appHarness(
  String initialLocation, {
  bool? swapEnabled,
  Override? swapFeatureOverride,
  String network = 'main',
  SwapActivityStore? swapActivityStore,
  IronwoodHomeMigrationCtaState ironwoodHomeMigrationCtaState =
      const IronwoodHomeMigrationCtaState.hidden(),
  IronwoodPostMigrationState ironwoodPostMigrationState =
      const IronwoodPostMigrationState.inactive(),
  IronwoodMigrationFlowData? ironwoodMigrationFlowData,
  bool migrationReadyToStart = false,
  List<Override> extraOverrides = const [],
}) {
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(
        _bootstrap(initialLocation, network: network),
      ),
      syncProvider.overrideWith(() => FakeSyncNotifier(_syncedSyncState)),
      // The coin bob loops forever, which would break pumpAndSettle here;
      if (swapFeatureOverride != null)
        swapFeatureOverride
      else if (swapEnabled != null)
        swapFeatureEnabledProvider.overrideWithValue(swapEnabled),
      swapIntentProvider.overrideWithValue(const _FakeSwapProvider()),
      if (swapActivityStore != null)
        swapActivityStoreProvider.overrideWithValue(swapActivityStore),
      ironwoodHomeMigrationCtaProvider.overrideWith((ref) {
        return ironwoodHomeMigrationCtaState;
      }),
      ironwoodHomeMigrationPresentationProvider.overrideWithValue(
        ironwoodHomeMigrationCtaState,
      ),
      ironwoodMigrationRouteCtaProvider.overrideWith((ref) {
        return ironwoodHomeMigrationCtaState;
      }),
      ironwoodPostMigrationStateProvider.overrideWith((ref) {
        return ironwoodPostMigrationState;
      }),
      if (ironwoodMigrationFlowData != null)
        ironwoodMigrationFlowDataProvider.overrideWith((ref) {
          return ironwoodMigrationFlowData;
        }),
      if (migrationReadyToStart) ...[
        ironwoodMigrationInputsProvider.overrideWithValue(
          _readyMigrationInputs,
        ),
        walletDbPathGetterProvider.overrideWithValue(
          () async => '/tmp/wallet.db',
        ),
        orchardMigrationStatusGetterProvider.overrideWithValue(
          ({required dbPath, required network, required accountUuid}) async =>
              _readyMigrationStatus,
        ),
      ],
      ...extraOverrides,
    ],
    child: const ZcashWalletApp(),
  );
}

class _SwapFeatureToggleNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void setEnabled(bool enabled) {
    state = enabled;
  }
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

AppBootstrapState _bootstrap(
  String initialLocation, {
  required String network,
}) {
  return AppBootstrapState(
    initialLocation: initialLocation,
    initialAccountState: const AccountState(
      accounts: [AccountInfo(uuid: 'account-1', name: 'Account 1', order: 0)],
      activeAccountUuid: 'account-1',
      activeAddress: 'u1testaddress',
    ),
    initialSyncSnapshot: AppSyncSnapshot.empty,
    network: network,
    rpcEndpointConfig: defaultRpcEndpointConfig(network),
    themeMode: ThemeMode.system,
    privacyModeEnabled: false,
    isPasswordConfigured: true,
    isUnlocked: true,
    passwordRotationRecoveryFailed: false,
  );
}

final _syncedSyncState = SyncState(
  accountUuid: 'account-1',
  hasAccountScopedData: true,
);

final _readyMigrationInputs = IronwoodMigrationInputs(
  ironwoodActiveAtTip: true,
  network: 'main',
  accountUuid: 'account-1',
  accountName: 'Account 1',
  profilePictureId: 'pfp-03',
  hasAccountScopedData: true,
  isSyncing: false,
  isBackgroundMode: false,
  isSyncComplete: true,
  hasSyncFailure: false,
  orchardBalance: BigInt.from(10_000_000),
  orchardPendingBalance: BigInt.zero,
  ironwoodBalance: BigInt.zero,
  ironwoodPendingBalance: BigInt.zero,
);

final _readyMigrationStatus = rust_sync.MigrationStatus(
  phase: kIronwoodMigrationReadyPhase,
  targetValuesZatoshi: frb.Uint64List.fromList(const []),
  preparedNoteCount: 0,
  denominationConfirmationCount: 0,
  denominationConfirmationTarget: 0,
  denominationSplitCompletedCount: 0,
  denominationSplitTotalCount: 0,
  pendingTxCount: 0,
  broadcastedTxCount: 0,
  confirmedTxCount: 0,
  totalCount: 0,
  signedChildPcztCount: 0,
  pendingSplitStageCount: 0,
  canAbandon: false,
  signingBatchLimit: 40,
  scheduleMeanDelayBlocks: 144,
  scheduleMaxDelayBlocks: 576,
  scheduledBroadcasts: const [],
  parts: const [],
);

class _FakeSwapActivityStore implements SwapActivityStore {
  const _FakeSwapActivityStore(this.records);

  final List<SwapIntentRecord> records;

  @override
  Future<List<SwapIntentRecord>> loadRecords({
    required String accountUuid,
  }) async {
    return [
      for (final record in records)
        if (record.accountUuid == accountUuid) record,
    ];
  }

  @override
  Future<void> saveRecords({
    required String accountUuid,
    required List<SwapIntentRecord> records,
  }) async {}

  @override
  Future<void> deleteForAccount({required String accountUuid}) async {}
}

class _CountingSwapActivityStore extends _FakeSwapActivityStore {
  _CountingSwapActivityStore(super.records);

  int loadCount = 0;

  @override
  Future<List<SwapIntentRecord>> loadRecords({required String accountUuid}) {
    loadCount++;
    return super.loadRecords(accountUuid: accountUuid);
  }
}

class _FakeSwapProvider implements SwapProvider {
  const _FakeSwapProvider();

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
  }) {
    throw UnimplementedError();
  }
}
