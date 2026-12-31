@Tags(['mobile'])
library;

import '../../support/vault_ui_capture.dart';
import 'package:zcash_wallet/src/features/onboarding/vault/vault_new_keys_provider.dart';
import 'package:zcash_wallet/src/features/send/widgets/vault_sign_dialog.dart'
    show VaultSigningPage;
import 'dart:async';
import '../../support/pool_migration_harness.dart';
import '../../support/home_initialization_checks.dart';
import '../../support/home_keystone_address_checks.dart';
import 'package:zcash_wallet/src/features/keystone/widgets/keystone_bonsai_keys_dialog.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:zcash_wallet/src/features/home/widgets/home_activity_skeleton.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zcash_wallet/src/features/home/providers/nu9_preparation_provider.dart';
import 'package:zcash_wallet/src/features/home/services/nu9_preparation_dismissal.dart';
import 'package:zcash_wallet/src/features/activity/swap_activity_row_items_provider.dart';
import 'dart:convert';

import 'package:zcash_wallet/src/providers/voting/voting_home_cache_provider.dart';
import 'package:zcash_wallet/src/services/voting/voting_models.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_provider.dart';
import 'package:zcash_wallet/src/providers/voting/voting_home_entry_provider.dart';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    as frb;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/zcash/block_spacing.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/providers/voting/voting_participation_provider.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_received_store.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/privacy/privacy_mask.dart';
import 'package:zcash_wallet/src/core/profile_pictures.dart';
import 'package:zcash_wallet/src/core/layout/mobile/mobile_tab_root_scroll_fades.dart';
import 'package:zcash_wallet/src/core/layout/mobile/mobile_top_nav.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/config/swap_feature_config.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/core/widgets/app_toast.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/core/widgets/mobile/mobile_action_card.dart';
import 'package:zcash_wallet/src/features/receive/widgets/mobile/receive_options_sheet.dart';
import 'package:zcash_wallet/src/features/home/screens/mobile/mobile_home_screen.dart';
import 'package:zcash_wallet/src/core/navigation/mobile_sidebar_route_observer.dart';
import 'package:zcash_wallet/src/features/activity/gift_card_activity_index.dart';
import 'package:zcash_wallet/src/features/activity/widgets/activity_feed.dart';
import 'package:zcash_wallet/src/features/activity/screens/mobile/mobile_transaction_status_screen.dart';
import 'package:zcash_wallet/src/features/migration/models/mobile_ironwood_migration_attention_state.dart';
import 'package:zcash_wallet/src/features/migration/models/pool_crossing.dart';
import 'package:zcash_wallet/src/features/migration/providers/ironwood_migration_announcement_provider.dart';
import 'package:zcash_wallet/src/features/migration/providers/pool_migration_provider.dart';
import 'package:zcash_wallet/src/features/migration/providers/ironwood_migration_coordinator_provider.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_models.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_activity_store.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_payout_discovery_provider.dart';
import 'package:zcash_wallet/src/features/swap/providers/pay_selected_asset_store.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_state_provider.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/privacy_mode_provider.dart';
import 'package:zcash_wallet/src/providers/sync_failure.dart';
import 'package:zcash_wallet/src/providers/sync_keep_awake_provider.dart';
import 'package:zcash_wallet/src/providers/enhance_pir_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/providers/post_quantum_activation_provider.dart';
import 'package:zcash_wallet/src/core/storage/wallet_balance_cache.dart';
import 'package:zcash_wallet/src/features/home/widgets/post_quantum_home.dart';
import 'package:zcash_wallet/src/features/send/models/send_prefill_args.dart';
import 'package:zcash_wallet/src/features/activity/activity_eta_provider.dart';
import 'package:zcash_wallet/src/providers/zec_price_change_provider.dart';
import 'package:zcash_wallet/src/core/widgets/app_tooltip.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;
import 'package:zcash_wallet/src/core/l10n/app_language.dart';

import '../../fakes/fake_enhance_pir_notifier.dart';
import '../../fakes/fake_sync_notifier.dart';
import '../../support/app_test_fonts.dart';
import '../../support/wallet_path_read_blocker.dart';
import '../../fakes/fake_zec_market_data_cache.dart';
import 'package:zcash_wallet/src/providers/pending_activity_evidence_provider.dart';
import '../../support/test_l10n.dart';
import 'package:zcash_wallet/src/core/widgets/mobile/mobile_surface_card.dart';

/// Skips the secure-storage write so toggling works without a platform
/// channel in widget tests.
class _FakePrivacyModeNotifier extends PrivacyModeNotifier {
  @override
  Future<void> set(bool enabled) async {
    state = enabled;
  }
}

class _FakeMarketDataSource implements ZecMarketDataSource {
  const _FakeMarketDataSource(this.data);

  final ZecMarketData? data;

  @override
  Future<ZecMarketData?> fetchMarketData() async => data;
}

class _FakePaySelectedAssetStore implements PaySelectedAssetStore {
  const _FakePaySelectedAssetStore();

  @override
  Future<SwapAsset?> loadSelectedAsset({required String accountUuid}) async {
    return null;
  }

  @override
  Future<void> saveSelectedAsset({
    required String accountUuid,
    required SwapAsset asset,
  }) async {}
}

class _ResumeGateMigrationCoordinator extends IronwoodMigrationCoordinator {
  final Completer<void> refresh = Completer<void>();
  int refreshCount = 0;

  @override
  IronwoodMigrationCoordinatorState build() =>
      const IronwoodMigrationCoordinatorState();

  @override
  Future<void> synchronizeAndReconcileAfterReentry() async {
    refreshCount++;
    await refresh.future;
  }
}

class _SeededMigrationAttentionSession
    extends MobileIronwoodMigrationAttentionSession {
  _SeededMigrationAttentionSession(this.fingerprints);

  final Set<String> fingerprints;

  @override
  Set<String> build() => fingerprints;
}

class _FakeSyncKeepAwakeNotifier extends SyncKeepAwakeNotifier {
  @override
  SyncKeepAwakeSettings build() =>
      const SyncKeepAwakeSettings(enabled: false, promptSeen: false);

  @override
  Future<void> markPromptSeen() async {
    state = state.copyWith(promptSeen: true);
  }
}

class _CountingSwapActivityStore extends _FakeSwapActivityStore {
  _CountingSwapActivityStore(super.records);

  int loads = 0;

  @override
  Future<List<SwapIntentRecord>> loadRecords({required String accountUuid}) {
    loads++;
    return super.loadRecords(accountUuid: accountUuid);
  }
}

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

TextStyle _effectiveTextStyle(WidgetTester tester, Finder finder) {
  final text = tester.widget<Text>(finder);
  final defaultStyle = DefaultTextStyle.of(tester.element(finder)).style;
  return defaultStyle.merge(text.style);
}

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
  activeAddress: 'u1homeaddress',
);

AppBootstrapState _bootstrap({AccountState accountState = _accountState}) =>
    AppBootstrapState(
      initialLocation: '/home',
      initialAccountState: accountState,
      initialSyncSnapshot: AppSyncSnapshot.empty,
      network: 'main',
      rpcEndpointConfig: defaultRpcEndpointConfig('main'),
      themeMode: ThemeMode.dark,
      privacyModeEnabled: false,
      isPasswordConfigured: true,
      isUnlocked: true,
      passwordRotationRecoveryFailed: false,
    );

class _VotingRpcNotifier extends RpcEndpointNotifier {
  @override
  RpcEndpointConfig build() => defaultRpcEndpointConfig('main');
  void useTestnet() => state = defaultRpcEndpointConfig('test');
}

class _HomeParticipationRecorder extends VotingParticipationCoordinator {
  _HomeParticipationRecorder(super.ref, this.guards);
  final List<bool Function()> guards;
  @override
  Future<void> checkHomeCandidates({bool Function()? isHomeCurrent}) async {
    guards.add(isHomeCurrent!);
  }
}

Widget _app(
  SyncState syncState, {
  Map<String, ActivityEta>? etaLabels,
  ZecMarketData? marketData = const ZecMarketData(
    usdPrice: 70,
    change24hPct: 13.12,
  ),
  FakeSyncNotifier? syncNotifier,
  SyncKeepAwakeNotifier? syncKeepAwakeNotifier,
  bool? swapEnabled,
  bool showVoting = true,
  VotingHomeCacheStore? deferredVotingStore,
  DateTime Function()? votingNow,
  Future<void> Function()? refreshVoting,
  List<bool Function()>? participationGuards,
  RpcEndpointNotifier? rpcNotifier,
  IronwoodHomeMigrationCtaState? migrationCta =
      const IronwoodHomeMigrationCtaState.hidden(),
  IronwoodHomeMigrationCtaState? migrationPresentationCta,
  AsyncValue<IronwoodMigrationCompletionState>? migrationCompletion,
  Future<IronwoodMigrationCompletionState>? migrationCompletionFuture,
  bool useShellRouter = false,
  Widget home = const MobileHomeScreen(),
  IronwoodMigrationCoordinator Function()? migrationCoordinator,
  Set<String> seenMigrationAttentionFingerprints = const {},
  SwapActivityStore? swapActivityStore,
  SwapPayoutRowsLoader? payoutRowsLoader,
  GiftCardActivityIndex? giftCardActivityIndex,
  Future<GiftCardActivityIndex>? giftCardActivityFuture,
  AppThemeData theme = AppThemeData.dark,
  AccountState accountState = _accountState,
  Widget Function(GoRouterState)? receiptBuilder,
  bool privateQueriesEnabled = false,
  bool quantumSafe = false,
  List<Override> overrides = const [],
}) {
  final effectiveSyncNotifier = syncNotifier ?? FakeSyncNotifier(syncState);
  final popupObserver = MobileSidebarRouteObserver();
  final router = GoRouter(
    initialLocation: '/home',
    observers: [popupObserver],
    routes: [
      if (useShellRouter)
        // The production mobile shell keeps every branch mounted, so a widget
        // on the home branch keeps reporting its own /home route after the user
        // moves elsewhere. Route checks have to survive that.
        StatefulShellRoute.indexedStack(
          builder: (_, _, shell) => shell,
          branches: [
            StatefulShellBranch(
              routes: [
                GoRoute(
                  path: '/home',
                  builder: (_, _) => const MobileHomeScreen(),
                ),
              ],
            ),
            StatefulShellBranch(
              routes: [
                GoRoute(
                  path: '/shell-activity',
                  builder: (_, _) => const Text('shell activity route'),
                ),
              ],
            ),
          ],
        )
      else
        GoRoute(path: '/home', builder: (_, _) => home),
      GoRoute(
        path: '/setup/backup',
        builder: (_, state) => Text('backup route ${state.extra}'),
      ),
      GoRoute(
        path: '/send',
        builder: (_, state) => Text(switch (state.extra) {
          SendPrefillArgs(fromVault: true) => 'vault send route',
          _ => 'send route',
        }),
      ),
      GoRoute(
        path: '/keystone/share-keys',
        builder: (_, state) {
          final args = state.extra! as KeystoneKeyRequestArgs;
          return KeystoneBonsaiKeysDialog(
            accountUuid: args.accountUuid,
            first: args.first,
          );
        },
      ),
      GoRoute(
        path: '/onboarding/vault/scan',
        builder: (_, state) =>
            Text('Vault scan ${state.uri.queryParameters['entry']}'),
      ),
      GoRoute(path: '/receive', builder: (_, _) => const Text('receive route')),
      GoRoute(
        path: '/payment-links',
        builder: (_, state) => Text('payment links route ${state.uri.query}'),
      ),
      GoRoute(
        path: '/settings',
        builder: (_, _) => const Text(
          'settings route',
          key: ValueKey('mobile_settings_route'),
        ),
      ),
      GoRoute(
        path: '/home/ledger-shield',
        builder: (_, _) => const Text(
          'ledger shield route',
          key: ValueKey('mobile_ledger_shield_route'),
        ),
      ),
      GoRoute(
        path: '/activity',
        builder: (_, _) => const Text('activity route'),
      ),
      GoRoute(path: '/voting', builder: (_, _) => const Text('voting route')),
      GoRoute(
        path: '/activity/tx/:txid',
        builder: (_, state) =>
            receiptBuilder?.call(state) ??
            Text('activity tx route ${state.pathParameters['txid']}'),
      ),
      GoRoute(
        path: '/pay',
        builder: (_, _) => Consumer(
          builder: (_, ref, _) {
            final state = ref.watch(swapStateProvider);
            return Text(
              'pay route ${state.direction.name} ${state.quoteMode.name}',
            );
          },
        ),
      ),
      GoRoute(
        path: PoolCrossing.orchardToIronwood.reviewRoute,
        builder: (_, _) => const Text('immediate review route'),
      ),
      GoRoute(
        path: '/migration/intro',
        builder: (_, _) => const Text('migration intro route'),
      ),
      GoRoute(
        path: poolMigrationTestCrossing.introRoute,
        builder: (_, _) => const Text('sapling intro route'),
      ),
      GoRoute(
        path: '/migration/complete',
        builder: (_, _) => const Text('migration complete route'),
      ),
      GoRoute(
        path: '/migration/private/status',
        builder: (_, _) => const Text('migration status route'),
      ),
    ],
  );

  return ProviderScope(
    overrides: [
      ...overrides,
      if (etaLabels != null)
        activityEtaLabelsProvider.overrideWithValue(etaLabels),
      if (participationGuards != null)
        votingParticipationProvider.overrideWith(
          (ref) => _HomeParticipationRecorder(ref, participationGuards),
        ),
      if (rpcNotifier != null)
        rpcEndpointProvider.overrideWith(() => rpcNotifier),
      if (deferredVotingStore == null)
        votingHomeEntryVisibleProvider.overrideWithValue(showVoting)
      else ...[
        votingHomeCacheStoreProvider.overrideWithValue(deferredVotingStore),
        votingHomeEntryVisibleProvider.overrideWith((ref) {
          ref.watch(votingHomeCacheProvider);
          return ref
              .read(votingHomeCacheProvider.notifier)
              .shouldShow(
                listKey: votingHomeListKey('main', 'source'),
                network: 'main',
                accountUuid: 'account',
                showTestRounds: false,
                now: (votingNow ?? DateTime.now)(),
              );
        }),
      ],
      if (deferredVotingStore == null)
        votingHomeRefreshActionProvider.overrideWithValue(
          refreshVoting ?? () async {},
        )
      else
        votingHomeRefreshActionProvider.overrideWith(
          (ref) =>
              () => ref.read(votingHomeCacheProvider.notifier).ensureLoaded(),
        ),
      appBootstrapProvider.overrideWithValue(
        _bootstrap(accountState: accountState),
      ),
      if (migrationCompletion != null || migrationCompletionFuture != null)
        ironwoodMigrationCompletionProvider.overrideWith(
          (ref) =>
              migrationCompletionFuture ??
              switch (migrationCompletion) {
                AsyncData(:final value) => Future.value(value),
                _ => Completer<IronwoodMigrationCompletionState>().future,
              },
        ),
      accountProvider.overrideWith(AccountNotifier.new),
      syncProvider.overrideWith(() => effectiveSyncNotifier),
      if (quantumSafe) postQuantumActiveProvider.overrideWithValue(true),
      if (privateQueriesEnabled)
        enhancePirProvider.overrideWith(() => FakeEnhancePirNotifier(true)),
      if (syncKeepAwakeNotifier != null)
        syncKeepAwakeProvider.overrideWith(() => syncKeepAwakeNotifier),
      privacyModeProvider.overrideWith(_FakePrivacyModeNotifier.new),
      zecMarketDataSourceProvider.overrideWithValue(
        _FakeMarketDataSource(marketData),
      ),
      zecMarketDataCacheProvider.overrideWithValue(FakeZecMarketDataCache()),
      paySelectedAssetStoreProvider.overrideWithValue(
        const _FakePaySelectedAssetStore(),
      ),
      if (swapEnabled != null)
        swapFeatureEnabledProvider.overrideWithValue(swapEnabled),
      if (migrationCta != null) ...[
        ironwoodHomeMigrationCtaProvider.overrideWith(
          (ref) async => migrationCta,
        ),
        ironwoodHomeMigrationPresentationProvider.overrideWithValue(
          migrationPresentationCta ?? migrationCta,
        ),
      ],
      mobileSidebarRouteObserverProvider.overrideWithValue(popupObserver),
      if (migrationCoordinator != null)
        ironwoodMigrationCoordinatorProvider.overrideWith(migrationCoordinator),
      mobileIronwoodMigrationAttentionSessionProvider.overrideWith(
        () => _SeededMigrationAttentionSession(
          seenMigrationAttentionFingerprints,
        ),
      ),
      if (swapActivityStore != null)
        swapActivityStoreProvider.overrideWithValue(swapActivityStore),
      if (payoutRowsLoader != null)
        swapPayoutRowsLoaderProvider.overrideWithValue(payoutRowsLoader),
      giftCardActivityIndexProvider.overrideWith(
        (ref, accountUuid) async =>
            giftCardActivityFuture ??
            giftCardActivityIndex ??
            GiftCardActivityIndex.empty,
      ),
      if (swapActivityStore == null)
        swapActivityRowItemsProvider.overrideWith(
          (ref, accountUuid) async => const [],
        ),
    ],
    child: MaterialApp.router(
      debugShowCheckedModeBanner: false,
      localizationsDelegates: appLocalizationsDelegates,
      routerConfig: router,
      builder: (_, child) => AppTheme(data: theme, child: child!),
    ),
  );
}

/// 4.8 ZEC in the vault.
final _vaultSnapshot = QuantumSafeBalanceSnapshot(
  total: BigInt.from(480000000),
  spendable: BigInt.from(480000000),
  tipHeight: 0,
);

SyncState _syncedState({
  BigInt? orchardBalance,
  BigInt? orchardLockedBalance,
  BigInt? ironwoodBalance,
  BigInt? ironwoodPendingBalance,
  BigInt? transparentBalance,
  int scannedHeight = 0,
  int chainTipHeight = 0,
  bool canShieldTransparentBalance = false,
}) => SyncState(
  accountUuid: 'account-1',
  hasAccountScopedData: true,
  percentage: 1.0,
  orchardBalance: orchardBalance ?? BigInt.zero,
  orchardLockedBalance: orchardLockedBalance ?? BigInt.zero,
  ironwoodBalance: ironwoodBalance ?? BigInt.zero,
  ironwoodPendingBalance: ironwoodPendingBalance ?? BigInt.zero,
  transparentBalance: transparentBalance ?? BigInt.zero,
  scannedHeight: scannedHeight,
  chainTipHeight: chainTipHeight,
  canShieldTransparentBalance: canShieldTransparentBalance,
);

rust_sync.MigrationStatus _migrationStatusForPhase(String phase) {
  return rust_sync.MigrationStatus(
    phase: phase,
    activeRunId: 'run-1',
    targetValuesZatoshi: frb.Uint64List.fromList([200_000_000]),
    preparedNoteCount: 1,
    denominationConfirmationCount: 3,
    denominationConfirmationTarget: 3,
    denominationSplitCompletedCount: 1,
    denominationSplitTotalCount: 1,
    pendingTxCount: 1,
    broadcastedTxCount: 1,
    confirmedTxCount: 0,
    totalCount: 1,
    signedChildPcztCount: 0,
    pendingSplitStageCount: 0,
    canAbandon: false,
    signingBatchLimit: 50,
    scheduleMeanDelayBlocks: 144,
    scheduleMaxDelayBlocks: 576,
    scheduledBroadcasts: const [],
    parts: const [],
  );
}

rust_sync.MigrationStatus _lateMigrationStatus() {
  return rust_sync.MigrationStatus(
    phase: kIronwoodMigrationBroadcastScheduledPhase,
    activeRunId: 'run-1',
    targetValuesZatoshi: frb.Uint64List.fromList([100000000]),
    preparedNoteCount: 1,
    denominationConfirmationCount: 3,
    denominationConfirmationTarget: 3,
    denominationSplitCompletedCount: 1,
    denominationSplitTotalCount: 1,
    pendingTxCount: 1,
    broadcastedTxCount: 0,
    confirmedTxCount: 0,
    totalCount: 1,
    signedChildPcztCount: 0,
    pendingSplitStageCount: 0,
    canAbandon: false,
    signingBatchLimit: 50,
    scheduleMeanDelayBlocks: 144,
    scheduleMaxDelayBlocks: 576,
    scheduledBroadcasts: [
      rust_sync.MigrationScheduledBroadcast(
        txidHex: 'overdue',
        valueZatoshi: BigInt.from(100000000),
        scheduledAtMs: DateTime.now()
            .subtract(const Duration(hours: 3))
            .millisecondsSinceEpoch,
        scheduledHeight: 3000000,
        status: 'scheduled',
      ),
    ],
    parts: const [],
  );
}

rust_sync.MigrationStatus _proofReadyMigrationStatus({
  bool needsInput = false,
  String phase = kIronwoodMigrationReadyToMigratePhase,
  int nextActionHeight = 3000000,
  bool? proofReady = true,
  List<rust_sync.MigrationScheduledBroadcast> scheduledBroadcasts = const [],
}) {
  return rust_sync.MigrationStatus(
    phase: phase,
    activeRunId: 'run-proof-ready',
    targetValuesZatoshi: frb.Uint64List.fromList([100000000]),
    preparedNoteCount: 1,
    denominationConfirmationCount: 3,
    denominationConfirmationTarget: 3,
    denominationSplitCompletedCount: 1,
    denominationSplitTotalCount: 1,
    pendingTxCount: 1,
    broadcastedTxCount: 0,
    confirmedTxCount: 0,
    totalCount: 1,
    signedChildPcztCount: 1,
    pendingSplitStageCount: 0,
    canAbandon: false,
    signingBatchLimit: 50,
    scheduleMeanDelayBlocks: 144,
    scheduleMaxDelayBlocks: 576,
    nextActionHeight: nextActionHeight,
    proofReady: proofReady,
    scheduledBroadcasts: scheduledBroadcasts,
    parts: [
      rust_sync.MigrationPartStatus(
        partIndex: 0,
        valueZatoshi: BigInt.one,
        state: needsInput
            ? rust_sync.MigrationPartState.needsInput
            : rust_sync.MigrationPartState.preparing,
        confirmationCount: 0,
        confirmationTarget: 3,
      ),
    ],
  );
}

rust_sync.TransactionInfo _tx(int index, {bool provisional = false}) {
  final seconds = BigInt.from(1800000000 + index);
  return rust_sync.TransactionInfo(
    txidHex: 'tx-$index',
    minedHeight: BigInt.from(index),
    expiredUnmined: false,
    accountBalanceDelta: 0,
    fee: BigInt.zero,
    feeState: rust_sync.TransactionFeeState.notApplicable,
    detailsComplete: true,
    provisional: provisional,
    awaitsPrivateCheck: provisional,
    amountIncludesFee: false,
    blockTime: seconds,
    isTransparent: false,
    txKind: 'received',
    displayAmount: BigInt.from(index) * BigInt.from(100000000),
    displayPool: 'shielded',
    createdTime: seconds,
  );
}

rust_sync.TransactionInfo _sentZecTx({required String txidHex}) {
  return rust_sync.TransactionInfo(
    txidHex: txidHex,
    minedHeight: BigInt.zero,
    expiredUnmined: false,
    accountBalanceDelta: -19540000,
    fee: BigInt.from(15000),
    feeState: rust_sync.TransactionFeeState.known,
    detailsComplete: true,
    provisional: false,
    amountIncludesFee: false,
    blockTime: BigInt.from(1800000000),
    isTransparent: false,
    txKind: 'sent',
    displayAmount: BigInt.from(19540000),
    displayPool: 'transparent',
    createdTime: BigInt.from(1800000000),
  );
}

SwapIntentRecord _payActivityRecord({
  required String id,
  required String depositTxHash,
}) {
  return SwapIntentRecord(
    id: id,
    providerLabel: 'NEAR Intents',
    pairText: 'ZEC -> USDC',
    sellAmountText: '0.1954 ZEC',
    receiveEstimateText: '100 USDC',
    status: SwapIntentStatus.processing,
    nextAction: 'Payment in progress',
    direction: SwapDirection.zecToExternal,
    externalAsset: SwapAsset.usdc,
    depositAddress: 't1paydeposit',
    depositTxHash: depositTxHash,
    providerQuoteId: 'quote-$id',
    accountUuid: 'account-1',
    payMode: true,
    lastStatusCheckedAt: DateTime.now().toUtc(),
    createdAt: DateTime.utc(2026, 7, 20, 10),
    updatedAt: DateTime.utc(2026, 7, 20, 10),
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

SwapIntentRecord _externalToZecActivityRecord({
  required String id,
  required String destinationChainTxHash,
}) {
  return SwapIntentRecord(
    id: id,
    providerLabel: 'NEAR Intents',
    pairText: 'USDC -> ZEC',
    sellAmountText: '101.23 USDC',
    receiveEstimateText: '4.12 ZEC',
    status: SwapIntentStatus.complete,
    nextAction: 'Payment complete',
    direction: SwapDirection.externalToZec,
    externalAsset: SwapAsset.usdc,
    depositAddress: 'near-staging-address',
    providerQuoteId: 'quote-$id',
    destinationChainTxHash: destinationChainTxHash,
    accountUuid: 'account-1',
    createdAt: DateTime.utc(2026, 7, 20, 10),
    updatedAt: DateTime.utc(2026, 7, 20, 10),
    completedAt: DateTime.utc(2026, 7, 20, 10, 5),
  );
}

class _DeferredVotingStore implements VotingHomeCacheStore {
  final readGate = Completer<String?>();
  int reads = 0;
  @override
  Future<String?> read() {
    reads++;
    return readGate.future;
  }

  @override
  Future<void> write(String value) async {}
}

void main() {
  testWidgets('Home offers Update Vault keys for missing NU9 keys', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final state = _syncedState().copyWith(
      oldKeys: rust_sync.OldKeysBalance(
        spendable: BigInt.zero,
        pending: BigInt.zero,
        switched: false,
      ),
    );
    final overrides = [
      vaultShieldedKeysMissingProvider(
        'account-1',
      ).overrideWith((_) async => true),
    ];
    const capture = ValueKey('vault_home_capture');
    await tester.pumpWidget(
      RepaintBoundary(
        key: capture,
        child: _app(
          state,
          home: Material(
            color: AppThemeData.dark.colors.background.window,
            child: const MobileHomeScreen(),
          ),
          accountState: _accountState.copyWith(
            accounts: [
              const AccountInfo(
                uuid: 'account-1',
                name: 'Vault',
                order: 0,
                isHardware: true,
                hardwareSignerKind: HardwareSignerKind.vault,
              ),
            ],
          ),
          showVoting: false,
          overrides: overrides,
        ),
      ),
    );
    // The migration banner pulses continuously.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Update Vault keys'), findsOneWidget);
    await saveVaultUiCapture(
      tester,
      find.byKey(capture),
      'home-mobile',
      settle: false,
    );
    await tester.tap(find.text('Update Vault keys'));
    await tester.pumpAndSettle();
    expect(find.text('Vault scan home'), findsOneWidget);
  });

  registerHomeKeystoneAddressChecks(
    (signer, active, funded, overrides) => _app(
      _syncedState(orchardBalance: funded ? BigInt.one : BigInt.zero),
      quantumSafe: active,
      accountState: signer == null
          ? _accountState
          : _accountState.copyWith(
              accounts: [
                AccountInfo(
                  uuid: 'account-1',
                  name: 'Device',
                  order: 0,
                  isHardware: true,
                  hardwareSignerKind: signer,
                ),
              ],
            ),
      overrides: overrides,
    ),
  );
  registerHomeInitializationChecks(
    mobile: true,
    app: (state, notifier, cards) => _app(
      state,
      syncNotifier: notifier,
      giftCardActivityFuture: cards,
      showVoting: false,
    ),
    home: () => find.byType(MobileHomeScreen),
    importing: () =>
        find.byKey(const ValueKey('mobile_home_importing_background')),
  );

  setUpAll(loadAppTestFonts);

  List<Object?> recordHaptics(WidgetTester tester) {
    final feedback = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'HapticFeedback.vibrate') {
          feedback.add(call.arguments);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    return feedback;
  }

  testWidgets('Home displays ETA in place of the pool subtitle', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(393, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final pending = rust_sync.TransactionInfo(
      amountIncludesFee: false,
      detailsComplete: true,
      feeState: rust_sync.TransactionFeeState.known,
      provisional: false,
      txidHex: 'pending-receive',
      minedHeight: BigInt.zero,
      expiredUnmined: false,
      accountBalanceDelta: 100000000,
      fee: BigInt.zero,
      blockTime: BigInt.zero,
      isTransparent: false,
      txKind: 'receiving',
      displayAmount: BigInt.from(100000000),
      displayPool: 'shielded',
      createdTime: BigInt.zero,
    );
    await tester.pumpWidget(
      _app(
        _syncedState(
          orchardBalance: BigInt.from(100000000),
        ).copyWith(recentTransactions: [pending]),
        showVoting: false,
        etaLabels: const {'pending-receive': ActivityEta.standard},
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Receiving...'), findsOneWidget);
    expect(find.text('Est. 1–3 min'), findsOneWidget);
    expect(find.text('Shielded'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final blocked in [false, true]) {
    testWidgets(
      'NU9 coexists only with an unmovable hardware balance (paused: $blocked)',
      (tester) async {
        await tester.pumpWidget(
          _app(
            _syncedState(),
            showVoting: false,
            overrides: [
              poolMigrationOfferProvider(
                poolMigrationTestCrossing,
              ).overrideWithValue(
                blocked
                    ? PoolMigrationOffer(
                        amount: BigInt.one,
                        plan: null,
                        paused: true,
                      )
                    : null,
              ),
              unmovablePoolBalanceProvider(
                poolMigrationTestCrossing,
              ).overrideWithValue(BigInt.one),
              nu9PreparationReminderProvider.overrideWith(
                (ref) async => (
                  accountUuid: 'account-1',
                  dismissal: Nu9PreparationDismissal('main', 'account-1'),
                ),
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(
            const ValueKey('pool_migration_banner_sapling_to_ironwood'),
          ),
          findsOneWidget,
        );
        expect(
          find.text(testL10n.homeNu9Title),
          blocked ? findsNothing : findsOneWidget,
        );
      },
    );
  }

  testWidgets('software Home skips the NU9 check and keeps backup', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    var checks = 0;
    await tester.pumpWidget(
      _app(
        _syncedState(
          scannedHeight: 100,
          chainTipHeight: 100,
          ironwoodBalance: BigInt.from(200000000),
        ).copyWith(isSyncComplete: true),
        accountState: _accountState.copyWith(
          accounts: [_accountState.accounts.first.copyWith(setupPending: true)],
        ),
        showVoting: false,
        overrides: [
          nu9PreparationWindowProvider.overrideWith((ref) async {
            checks++;
            return true;
          }),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('mobile_home_backup')), findsOneWidget);
    expect(find.byKey(const ValueKey('home_nu9_open')), findsNothing);
    expect(checks, 0);
  });

  testWidgets('NU9 guidance and action wrap at mobile text sizes', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    tester.platformDispatcher.textScaleFactorTestValue = 1.4;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      _app(
        _syncedState(),
        showVoting: false,
        overrides: [
          nu9PreparationReminderProvider.overrideWith(
            (ref) async => (
              accountUuid: 'account-1',
              dismissal: Nu9PreparationDismissal('main', 'account-1'),
            ),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    final card = find.byKey(const ValueKey('home_nu9_preparation'));
    for (final (label, style) in [
      (testL10n.homeNu9HardwareBody, AppTypography.bodyMedium),
      (testL10n.homeNu9Review, AppTypography.labelLarge),
    ]) {
      final text = find.descendant(of: card, matching: find.text(label));
      final paragraph = tester.renderObject<RenderParagraph>(text);
      expect(paragraph.text.style?.fontSize, style.fontSize, reason: label);
      expect(paragraph.didExceedMaxLines, isFalse, reason: label);
      final bounds = tester.getRect(text);
      expect(tester.getRect(card).intersect(bounds), bounds, reason: label);
    }
  });

  testWidgets('NU9 silently hides the Home suggestion', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final dismissal = Nu9PreparationDismissal('main', 'account-1');
    await tester.pumpWidget(
      _app(
        _syncedState(),
        showVoting: false,
        overrides: [
          nu9PreparationReminderProvider.overrideWith(
            (ref) async => await dismissal.isDismissed()
                ? null
                : (accountUuid: 'account-1', dismissal: dismissal),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    final hide = find.byKey(const ValueKey('home_nu9_dismiss'));
    await tester.ensureVisible(hide);
    await tester.tap(hide);
    await tester.pumpAndSettle();
    expect(await dismissal.isDismissed(), isTrue);
    expect(find.byKey(const ValueKey('home_nu9_preparation')), findsNothing);
    expect(find.byType(AppToast), findsNothing);
  });

  testWidgets('NU9 only opens one hardware review at a time', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final dismissal = Nu9PreparationDismissal('main', 'account-1');
    final status = Completer<bool>();
    var opens = 0;
    await tester.pumpWidget(
      _app(
        _syncedState(
          ironwoodBalance: BigInt.from(200000000),
          scannedHeight: 100,
          chainTipHeight: 100,
        ).copyWith(isSyncComplete: true),
        accountState: _accountState.copyWith(
          accounts: const [
            AccountInfo(
              uuid: 'account-1',
              name: 'Keystone',
              order: 0,
              isHardware: true,
            ),
          ],
        ),
        showVoting: false,
        overrides: [
          nu9PreparationReminderProvider.overrideWith(
            (ref) async => (accountUuid: 'account-1', dismissal: dismissal),
          ),
          nu9PreparationWindowProvider.overrideWith((ref) {
            opens++;
            return status.future;
          }),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(testL10n.homeNu9HardwareBody), findsOneWidget);
    final card = find.byKey(const ValueKey('home_nu9_preparation'));
    expect(tester.widget(card), isA<MobileSurfaceCard>());
    final open = find.byKey(const ValueKey('home_nu9_open'));
    await Scrollable.ensureVisible(tester.element(open), alignment: 0.5);
    await tester.pumpAndSettle();
    final repeat = tester.widget<AppButton>(open).onPressed!;
    await tester.tap(open);
    // A second event already queued when the sheet appeared.
    repeat();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(opens, 1);
    final cancel = find.byKey(const ValueKey('consolidate_cancel_button'));
    expect(cancel, findsOneWidget);
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    expect(cancel, findsNothing);
    status.complete(true);
    await tester.pumpAndSettle();
    expect(await dismissal.isDismissed(), isFalse);
  });

  testWidgets('Home offers only pending backup and opens its account route', (
    tester,
  ) async {
    final pending = _accountState.copyWith(
      accounts: [_accountState.accounts.first.copyWith(setupPending: true)],
    );
    await tester.pumpWidget(
      _app(_syncedState(), accountState: pending, showVoting: false),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(
      find.byKey(const ValueKey('mobile_home_backup')),
    );
    await tester.tap(find.byKey(const ValueKey('mobile_home_backup')));
    await tester.pumpAndSettle();
    expect(find.text('backup route account-1'), findsOneWidget);
  });

  testWidgets('Home hides snoozed backup without marking it complete', (
    tester,
  ) async {
    final snoozed = _accountState.copyWith(
      accounts: [
        _accountState.accounts.first.copyWith(
          setupPending: true,
          backupReminderSnoozedUntilUtc: DateTime.now().toUtc().add(
            const Duration(days: 2),
          ),
        ),
      ],
    );
    await tester.pumpWidget(
      _app(_syncedState(), accountState: snoozed, showVoting: false),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('mobile_home_backup')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('private status coverage notice opens settings', (tester) async {
    await tester.pumpWidget(
      _app(
        _syncedState().copyWith(
          failure: classifySyncFailure('private status coverage incomplete'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('mobile_private_status_coverage_notice')),
      findsOneWidget,
    );
    expect(
      find.text(
        "Private transaction lookup couldn't determine a transaction's "
        'status. Turn off experimental private queries in Settings to continue '
        'syncing.',
      ),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(const ValueKey('mobile_private_status_coverage_settings')),
    );
    await tester.pumpAndSettle();

    final settings = find.byKey(const ValueKey('mobile_settings_route'));
    expect(settings, findsOneWidget);
    expect(GoRouter.of(tester.element(settings)).canPop(), isFalse);
  });

  testWidgets(
    'Home renders before cache read and restores the card during sync',
    (tester) async {
      final store = _DeferredVotingStore();
      final round = 'a' * 64;
      var now = DateTime.utc(2026, 9, 10);
      final end = now.add(const Duration(hours: 1));
      final guards = <bool Function()>[];
      await tester.pumpWidget(
        _app(
          _syncedState().copyWith(isSyncing: true, scannedHeight: 0),
          deferredVotingStore: store,
          votingNow: () => now,
          participationGuards: guards,
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 500));
      final card = find.byKey(const ValueKey('mobile_home_coinholder_voting'));
      expect(store.reads, 1);
      expect(store.readGate.isCompleted, false);
      expect(find.byKey(const ValueKey('mobile_home_receive')), findsOneWidget);
      expect(card, findsNothing);
      store.readGate.complete(
        jsonEncode({
          'lists': {
            votingHomeListKey('main', 'source'): VotingHomeRoundList(
              checkedAt: DateTime.now(),
              fingerprint: 'config',
              rounds: [
                VotingRoundSummary.fromJson({
                  'vote_round_id': round,
                  'title': 'Vote',
                  'status': '1',
                  'vote_end_time': end.toIso8601String(),
                }),
              ],
            ).toJson(),
          },
          'facts': {
            votingHomeFactKey(
              'main',
              'config',
              'account',
              round,
            ): const VotingHomeFact(
              decision: VotingHomeDecision.show,
            ).toJson(),
          },
        }),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 500));
      expect(card, findsOneWidget);
      // Returning to Home reuses the loaded state instead of reading again.
      final router = GoRouter.of(tester.element(card));
      router.go('/voting');
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 500));
      router.go('/home');
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 500));
      expect(card, findsOneWidget);
      expect(store.reads, 1);
      final checks = guards.length;
      now = end;
      await tester.pump(const Duration(minutes: 1));
      await tester.pump();
      expect(card, findsNothing);
      expect(guards, hasLength(checks));
      expect(store.reads, 1);
    },
  );

  testWidgets('a wallet with funds only in Sapling is not a new one', (
    tester,
  ) async {
    // A refused move holds the notes, so no balance counts them for a while.
    for (final (sapling, held) in [(0, 0), (300000000, 0), (0, 300000000)]) {
      await tester.pumpWidget(
        _app(
          _syncedState().copyWith(saplingBalance: BigInt.from(sapling)),
          showVoting: false,
          overrides: [
            poolMigrationOfferProvider(
              poolMigrationTestCrossing,
            ).overrideWithValue(
              held == 0
                  ? null
                  : PoolMigrationOffer(amount: BigInt.from(held), plan: null),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('mobile_home_send')),
        sapling + held == 0 ? findsNothing : findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('hides the voting card when no actionable rounds are cached', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        _syncedState(ironwoodBalance: BigInt.from(100000000)),
        showVoting: false,
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('mobile_home_coinholder_voting')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('mobile_home_receive')), findsOneWidget);
  });

  testWidgets(
    'voting discovery refreshes when the wallet network changes on Home',
    (tester) async {
      final rpc = _VotingRpcNotifier();
      var refreshes = 0;
      await tester.pumpWidget(
        _app(
          _syncedState(ironwoodBalance: BigInt.from(100000000)),
          rpcNotifier: rpc,
          refreshVoting: () async {
            refreshes++;
          },
        ),
      );
      await tester.pumpAndSettle();
      final before = refreshes;
      rpc.useTestnet();
      await tester.pumpAndSettle();
      expect(refreshes, greaterThan(before));
    },
  );

  testWidgets('voting discovery pauses on other tabs and in background', (
    tester,
  ) async {
    var refreshes = 0;
    final guards = <bool Function()>[];
    await tester.pumpWidget(
      _app(
        _syncedState(ironwoodBalance: BigInt.from(100000000)),
        useShellRouter: true,
        participationGuards: guards,
        refreshVoting: () async {
          refreshes++;
        },
      ),
    );
    await tester.pumpAndSettle();
    final router = GoRouter.of(tester.element(find.byType(MobileHomeScreen)));
    final initial = refreshes;
    expect(initial, greaterThan(0));
    final initialChecks = guards.length;
    expect(initialChecks, greaterThan(0));
    await tester.pump(const Duration(minutes: 2));
    expect(refreshes, initial); // The minute timer must stay local on Home too.
    expect(guards, hasLength(initialChecks));
    final firstVisit = guards.last;
    expect(firstVisit(), isTrue);
    router.go('/shell-activity');
    await tester.pumpAndSettle();
    await tester.pump(const Duration(minutes: 1));
    expect(refreshes, initial);
    expect(firstVisit(), isFalse);
    router.go('/home');
    await tester.pumpAndSettle();
    expect(refreshes, greaterThan(initial));
    expect(guards.length, greaterThan(initialChecks));
    expect(firstVisit(), isFalse);
    final secondVisit = guards.last;
    expect(secondVisit(), isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    expect(secondVisit(), isFalse);
    final beforeBackground = refreshes;
    await tester.pump(const Duration(minutes: 1));
    expect(refreshes, beforeBackground);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(refreshes, greaterThan(beforeBackground));
    expect(secondVisit(), isFalse);
    expect(guards.last(), isTrue);
  });

  testWidgets('shows coinholder voting below actions and opens the flow', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    await tester.pumpWidget(
      _app(_syncedState(ironwoodBalance: BigInt.from(100000000))),
    );
    await tester.pumpAndSettle();

    final entry = find.byKey(const ValueKey('mobile_home_coinholder_voting'));
    expect(entry, findsOneWidget);
    expect(find.text('Coinholder voting'), findsOneWidget);
    expect(find.text('Help to shape the network'), findsOneWidget);
    expect(
      tester.getTopLeft(entry).dy,
      greaterThan(
        tester.getBottomLeft(find.byKey(const ValueKey('mobile_home_send'))).dy,
      ),
    );
    final votingSurface = tester.widget<Container>(
      find.descendant(of: entry, matching: find.byType(Container)).first,
    );
    final votingDecoration = votingSurface.decoration! as BoxDecoration;
    // The entry shares the soft lift of the mobile surfaces.
    expect(
      votingDecoration.boxShadow,
      mobileSurfaceShadows(AppThemeData.dark.colors),
    );
    expect(votingDecoration.color, AppThemeData.dark.colors.background.ground);
    expect(
      votingDecoration.borderRadius,
      BorderRadius.circular(AppRadii.large),
    );
    final votingForegroundDecoration =
        votingSurface.foregroundDecoration! as BoxDecoration;
    expect(
      votingForegroundDecoration.borderRadius,
      BorderRadius.circular(AppRadii.large),
    );
    final votingBorder = votingForegroundDecoration.border! as Border;
    expect(votingBorder.top.width, 1.5);
    expect(votingBorder.top.color, const Color(0x12FFFFFF));
    expect(tester.getSize(entry).height, 77);
    expect(
      find.descendant(
        of: entry,
        matching: find.byWidgetPredicate(
          (widget) => widget is AppIcon && widget.name == AppIcons.vote,
        ),
      ),
      findsOneWidget,
    );
    final darkIcons = tester.widgetList<AppIcon>(
      find.descendant(of: entry, matching: find.byType(AppIcon)),
    );
    expect(
      darkIcons.every(
        (icon) => icon.color == AppThemeData.dark.colors.icon.accent,
      ),
      isTrue,
    );

    await tester.ensureVisible(entry);
    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(find.text('voting route'), findsOneWidget);
  });

  testWidgets('Checking never prompts to keep the screen awake', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final initial = SyncState(
      accountUuid: 'account-1',
      hasAccountScopedData: true,
      isSyncing: true,
      percentage: 1,
      scannedHeight: 200,
      chainTipHeight: 200,
      remainingScanBlocks: 1000,
      lastSyncStartedAt: DateTime.now().subtract(const Duration(minutes: 10)),
      checking: const SyncCheckingProgress(
        cycle: 1,
        percentage: 0.25,
        displayTargetPercentage: 0.5,
      ),
    );
    final notifier = FakeSyncNotifier(initial);
    await tester.pumpWidget(
      _app(
        initial,
        syncNotifier: notifier,
        syncKeepAwakeNotifier: _FakeSyncKeepAwakeNotifier(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Stay awake to sync?'), findsNothing);
    notifier.emit(
      initial.copyWith(
        checking: const SyncCheckingProgress(
          cycle: 2,
          percentage: 0.05,
          displayTargetPercentage: 0.1,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Stay awake to sync?'), findsNothing);
  });

  testWidgets('shows the Figma sync keep-awake prompt copy', (tester) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    await tester.pumpWidget(
      _app(
        SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          isSyncing: true,
          percentage: 0.25,
          scannedHeight: 50,
          chainTipHeight: 200,
          lastSyncStartedAt: DateTime.now().subtract(
            const Duration(minutes: 2),
          ),
        ),
        syncKeepAwakeNotifier: _FakeSyncKeepAwakeNotifier(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    const lockCopy =
        'The app locks after 1 minute of inactivity. Syncing continues behind '
        'the lock.';
    const settingsCopy = 'You can change this anytime in the Settings.';
    expect(find.text('Stay awake to sync?'), findsOneWidget);
    expect(
      find.text(
        'Your phone pauses syncing when screen is off. This allows sync to '
        'finish faster.',
      ),
      findsOneWidget,
    );
    expect(find.text(lockCopy), findsOneWidget);
    expect(find.text(settingsCopy), findsOneWidget);
    expect(
      tester.getTopLeft(find.text(lockCopy)).dy,
      lessThan(tester.getTopLeft(find.text(settingsCopy)).dy),
    );
    expect(find.text('Keep screen awake'), findsOneWidget);
    expect(find.text('Maybe later'), findsOneWidget);

    await tester.tap(find.text('Maybe later'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  });

  testWidgets('voting entry grows instead of overflowing with larger text', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    tester.platformDispatcher.textScaleFactorTestValue = 1.45;
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    await tester.pumpWidget(
      _app(
        _syncedState(ironwoodBalance: BigInt.from(100000000)),
        swapEnabled: false,
      ),
    );
    await tester.pumpAndSettle();

    final entry = find.byKey(const ValueKey('mobile_home_coinholder_voting'));
    expect(tester.takeException(), isNull);
    expect(tester.getSize(entry).height, greaterThan(77));
  });

  testWidgets('voting entry resolves the light theme semantic colors', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      _app(
        _syncedState(ironwoodBalance: BigInt.from(100000000)),
        theme: AppThemeData.light,
      ),
    );
    await tester.pumpAndSettle();

    final entry = find.byKey(const ValueKey('mobile_home_coinholder_voting'));
    final votingSurface = tester.widget<Container>(
      find.descendant(of: entry, matching: find.byType(Container)).first,
    );
    final votingDecoration = votingSurface.decoration! as BoxDecoration;
    expect(votingDecoration.color, AppThemeData.light.colors.background.ground);

    final title = tester.widget<Text>(
      find.descendant(of: entry, matching: find.text('Coinholder voting')),
    );
    final description = tester.widget<Text>(
      find.descendant(
        of: entry,
        matching: find.text('Help to shape the network'),
      ),
    );
    expect(title.style?.color, AppThemeData.light.colors.text.accent);
    expect(description.style?.color, AppThemeData.light.colors.text.secondary);
    expect(title.style?.fontSize, 16);
    expect(title.style?.height, 17 / 16);
    expect(description.style?.fontSize, 16);
    expect(description.style?.height, 17 / 16);

    final icons = tester.widgetList<AppIcon>(
      find.descendant(of: entry, matching: find.byType(AppIcon)),
    );
    expect(icons, hasLength(2));
    expect(
      icons.every(
        (icon) => icon.color == AppThemeData.light.colors.icon.accent,
      ),
      isTrue,
    );
  });

  testWidgets(
    'cache miss keeps Home visible with an unloaded balance and activity',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(393, 852));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(_app(SyncState(accountUuid: 'account-1')));
      await tester.pump();
      final amount = tester.widget<Text>(
        find.byKey(const ValueKey('mobile_home_shielded_balance')),
      );
      expect(amount.textSpan!.toPlainText(), contains('—'));
      expect(find.byType(HomeActivitySkeletonRow), findsNWidgets(5));
      expect(
        find.byKey(const ValueKey('mobile_home_importing_background')),
        findsNothing,
      );
    },
  );

  testWidgets('cached balance is visible while activity is still loading', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _app(
        SyncState(
          accountUuid: 'account-1',
          hasCachedBalance: true,
          displayShieldedBalance: BigInt.from(250000000),
        ),
      ),
    );
    await tester.pump();
    final amount = tester.widget<Text>(
      find.byKey(const ValueKey('mobile_home_shielded_balance')),
    );
    expect(amount.textSpan!.toPlainText(), contains('2.5'));
    expect(find.byType(HomeActivitySkeletonRow), findsNWidgets(5));
    expect(find.text('No activity, yet...'), findsNothing);
  });

  for (final width in [320.0, 393.0, 440.0]) {
    testWidgets('five skeleton rows match loaded mobile geometry at $width', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(Size(width, 852));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final initial = _syncedState(
        orchardBalance: BigInt.from(250000000),
      ).copyWith(hasRecentTransactionsData: false);
      final sync = FakeSyncNotifier(initial);
      await tester.pumpWidget(
        _app(initial, syncNotifier: sync, showVoting: false),
      );
      await tester.pumpAndSettle();
      final list = find.byKey(const ValueKey('mobile_home_activity_list'));
      final before = tester.getRect(list);
      final rows = [
        for (var i = 0; i < 5; i++)
          tester.getRect(
            find.byKey(ValueKey('mobile_home_activity_skeleton_$i')),
          ),
      ];
      final header = tester.getRect(find.text('Recent activity'));
      final seeAll = tester.getRect(find.text('See all'));
      final balance = tester.getRect(
        find.byKey(const ValueKey('mobile_home_shielded_balance')),
      );
      sync.emit(
        initial.copyWith(
          hasRecentTransactionsData: true,
          recentTransactions: [for (var i = 0; i < 5; i++) _tx(i + 1)],
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.getRect(list), before);
      expect(tester.getRect(find.text('Recent activity')), header);
      expect(tester.getRect(find.text('See all')), seeAll);
      expect(
        tester.getRect(
          find.byKey(const ValueKey('mobile_home_shielded_balance')),
        ),
        balance,
      );
      for (var i = 0; i < 5; i++) {
        expect(
          tester.getRect(find.byKey(ValueKey('mobile_home_activity_row_$i'))),
          rows[i],
        );
      }
      // Mobile still displays ten real rows. Loading reserves five, and
      // later rows extend below the prefix without moving its existing rows.
      sync.emit(
        initial.copyWith(
          hasRecentTransactionsData: true,
          recentTransactions: [for (var i = 0; i < 10; i++) _tx(i + 1)],
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.getRect(find.text('Recent activity')), header);
      expect(tester.getRect(find.text('See all')), seeAll);
      for (var i = 0; i < 5; i++) {
        expect(
          tester.getRect(find.byKey(ValueKey('mobile_home_activity_row_$i'))),
          rows[i],
        );
      }
      expect(tester.getRect(list).topLeft, before.topLeft);
      expect(
        tester.getRect(list).height,
        before.height + 5 * (44 + AppSpacing.sm),
      );
      expect(find.byType(HomeActivitySkeletonRow), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('local card records finish before mobile empty illustration', (
    tester,
  ) async {
    final cards = Completer<GiftCardActivityIndex>();
    await tester.pumpWidget(
      _app(_syncedState(), giftCardActivityFuture: cards.future),
    );
    await tester.pumpAndSettle();
    expect(find.byType(HomeActivitySkeletonRow), findsNWidgets(5));
    expect(find.text('No activity, yet...'), findsNothing);
    cards.complete(GiftCardActivityIndex.empty);
    await tester.pumpAndSettle();
    expect(find.byType(HomeActivitySkeletonRow), findsNothing);
    expect(find.text('No activity, yet...'), findsOneWidget);
  });

  testWidgets('mobile keeps real rows while card metadata loads', (
    tester,
  ) async {
    final cards = Completer<GiftCardActivityIndex>();
    await tester.pumpWidget(
      _app(
        _syncedState().copyWith(recentTransactions: [_tx(1)]),
        giftCardActivityFuture: cards.future,
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('mobile_home_activity_row_0')),
      findsOneWidget,
    );
    expect(find.byType(HomeActivitySkeletonRow), findsNothing);
    cards.complete(GiftCardActivityIndex.empty);
    await tester.pumpAndSettle();
  });

  testWidgets('shows the importing state before account data exists', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    await tester.pumpWidget(
      _app(
        SyncState(
          accountUuid: 'account-1',
          isSyncing: true,
          percentage: 0.32,
          remainingScanBlocks: 68,
        ),
      ),
    );
    await tester.pump();

    expect(find.text('32%'), findsOneWidget);
    expect(find.textContaining("importing"), findsOneWidget);
    expect(find.text('Send'), findsNothing);

    final background = tester.widget<Image>(
      find.byKey(const ValueKey('mobile_home_importing_background')),
    );
    expect(background.width, isNull);
    expect(background.height, isNull);
    expect(background.fit, BoxFit.cover);
    expect(background.alignment, Alignment.topCenter);

    final canvasRect = tester.getRect(
      find.byKey(const ValueKey('mobile_home_rest_canvas')),
    );
    final imageRect = tester.getRect(
      find.byKey(const ValueKey('mobile_home_rest_image')),
    );

    expect(canvasRect.size, const Size(340, 220));
    expect(imageRect.size, const Size(246, 192));
    // Clears the 60px tab bar.
    expect(canvasRect.bottom, moreOrLessEquals(748));

    for (final size in const [
      Size(360, 800),
      Size(412, 915),
      Size(430, 932),
      Size(690, 829),
      Size(829, 690),
    ]) {
      await tester.binding.setSurfaceSize(size);
      await tester.pump();
      expect(
        tester.getSize(
          find.byKey(const ValueKey('mobile_home_importing_background')),
        ),
        size,
      );
      for (final key in ['mobile_home_rest_canvas', 'mobile_home_rest_image']) {
        expect(
          tester.getCenter(find.byKey(ValueKey(key))).dx,
          moreOrLessEquals(size.width / 2, epsilon: 0.1),
        );
      }
    }
  });

  testWidgets('shows balance, actions, and empty activity when funded', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(_syncedState(orchardBalance: BigInt.from(14312000000))),
    );
    await tester.pump();
    await tester.pump();

    expect(find.textContaining('143.12', findRichText: true), findsOneWidget);
    expect(find.text(r'$10,018.40'), findsOneWidget);
    expect(find.text('+ 13.12% (24h)'), findsOneWidget);
    expect(find.text('Send'), findsOneWidget);
    expect(find.text('Receive'), findsOneWidget);
    expect(find.text('No activity, yet...'), findsOneWidget);
  });

  testWidgets('content starts where the other tab roots start theirs', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(_syncedState(orchardBalance: BigInt.from(14312000000))),
    );
    await tester.pump();
    await tester.pump();

    // Swap, Activity and Settings put the top nav at the safe-area top and
    // their first card 12px under it; Home matches, so switching tabs moves
    // neither the header nor the first card.
    expect(
      tester.getRect(find.byKey(const ValueKey('mobile_top_nav_account'))).top,
      moreOrLessEquals(0),
    );
    final list = find
        .descendant(
          of: find.byType(MobileTabRootScrollFades),
          matching: find.byType(ListView),
        )
        .first;
    expect(
      tester
          .getRect(
            find.descendant(of: list, matching: find.byType(Column)).first,
          )
          .top,
      moreOrLessEquals(kMobileTopNavHeight + AppSpacing.s),
    );
  });

  testWidgets('a short catch-up reads as syncing without a percentage', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final synced = SyncState(
      accountUuid: 'account-1',
      hasAccountScopedData: true,
      isSyncComplete: true,
      percentage: 1,
      scannedHeight: 3000000,
      chainTipHeight: 3000000,
    );
    final notifier = FakeSyncNotifier(synced);
    await tester.pumpWidget(_app(synced, syncNotifier: notifier));
    await tester.pump();
    await tester.pump();
    expect(find.text('Vizor is synced'), findsOneWidget);

    final startedAt = DateTime.now();
    SyncState catchUp(int remainingScanBlocks) => SyncState(
      accountUuid: 'account-1',
      hasAccountScopedData: true,
      isSyncing: true,
      phase: 'scan',
      scannedHeight: 3000000,
      chainTipHeight: 3000000 + remainingScanBlocks,
      remainingScanBlocks: remainingScanBlocks,
      lastSyncStartedAt: startedAt,
      startedFromCompletedSync: true,
    );
    final nav = find.byType(MobileTopNav);
    final slot = find.byKey(const ValueKey('mobile_top_nav_sync_label_slot'));
    final syncedSlot = tester.getRect(slot);
    final syncedColor = tester
        .widget<Text>(find.text('Vizor is synced'))
        .style
        ?.color;
    final colors = AppThemeData.dark.colors;
    bool navBarIs(Color color) => tester
        .widgetList<Container>(
          find.descendant(of: nav, matching: find.byType(Container)),
        )
        .any(
          (c) =>
              c.decoration is BoxDecoration &&
              (c.decoration as BoxDecoration).color == color,
        );
    expect(navBarIs(colors.sync.lightSuccess), isTrue);

    notifier.emit(catchUp(3));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Syncing\u2026'), findsOneWidget);
    expect(find.bySemanticsLabel('Syncing'), findsOneWidget);
    expect(find.text('Vizor is synced'), findsNothing);
    expect(find.textContaining('% Syncing'), findsNothing);
    // The synced look stays: color, bar, no shimmer, and the label's slot.
    expect(
      tester.widget<Text>(find.text('Syncing\u2026')).style?.color,
      syncedColor,
    );
    expect(navBarIs(colors.sync.lightSuccess), isTrue);
    expect(
      find.descendant(of: nav, matching: find.byType(ShaderMask)),
      findsNothing,
    );
    expect(tester.getRect(slot), syncedSlot);

    // The catch-up turns out large: its percentage shows, as syncing.
    notifier.emit(catchUp(5000));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Syncing\u2026'), findsNothing);
    expect(find.textContaining('% Syncing\u2026'), findsOneWidget);
    expect(navBarIs(colors.text.muted), isTrue);
    expect(
      find.descendant(of: nav, matching: find.byType(ShaderMask)),
      findsOneWidget,
    );
    expect(tester.getRect(slot), syncedSlot);
    expect(find.bySemanticsLabel(RegExp(r'^\d+% Syncing$')), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('empty activity is centered with the original vertical spacing', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(_app(_syncedState()));
    await tester.pump();

    final receiveRect = tester.getRect(
      find.byKey(const ValueKey('mobile_home_receive')),
    );
    final votingRect = tester.getRect(
      find.byKey(const ValueKey('mobile_home_coinholder_voting')),
    );
    final canvasRect = tester.getRect(
      find.byKey(const ValueKey('mobile_home_rest_canvas')),
    );
    final titleRect = tester.getRect(find.text('No activity, yet...'));
    final bodyRect = tester.getRect(
      find.text('How about running your\nfirst ZEC tx?'),
    );

    expect(
      canvasRect.center.dx,
      moreOrLessEquals(receiveRect.center.dx, epsilon: 0.1),
    );
    expect(
      titleRect.top,
      moreOrLessEquals(votingRect.bottom + 36, epsilon: 0.1),
    );
    expect(
      bodyRect.top - titleRect.bottom,
      moreOrLessEquals(AppSpacing.xxs, epsilon: 0.1),
    );
    expect(
      canvasRect.top - bodyRect.bottom,
      moreOrLessEquals(AppSpacing.xxs, epsilon: 0.1),
    );
  });

  for (final width in [320.0, 393.0, 440.0, 690.0, 829.0]) {
    for (final funded in [false, true]) {
      testWidgets(
        'empty activity stays centered at $width width (funded: $funded)',
        (tester) async {
          await tester.binding.setSurfaceSize(Size(width, 1200));
          addTearDown(() => tester.binding.setSurfaceSize(null));
          await tester.pumpWidget(
            _app(
              _syncedState(
                orchardBalance: funded ? BigInt.from(14312000000) : BigInt.zero,
              ),
            ),
          );
          await tester.pump();

          // The full-width voting card shares the balance card's center,
          // including when Send and Receive split the action row.
          final contentCenter = tester
              .getCenter(
                find.byKey(const ValueKey('mobile_home_coinholder_voting')),
              )
              .dx;
          for (final finder in [
            find.text('No activity, yet...'),
            find.text('How about running your\nfirst ZEC tx?'),
            find.byKey(const ValueKey('mobile_home_rest_canvas')),
            find.byKey(const ValueKey('mobile_home_rest_image')),
          ]) {
            expect(
              tester.getCenter(finder).dx,
              moreOrLessEquals(contentCenter, epsilon: 0.1),
            );
          }
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('empty activity keeps its illustration visible at 320 width', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 568));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(_app(_syncedState()));
    await tester.pump();

    final canvasRect = tester.getRect(
      find.byKey(const ValueKey('mobile_home_rest_canvas')),
    );
    final imageRect = tester.getRect(
      find.byKey(const ValueKey('mobile_home_rest_image')),
    );

    expect(imageRect.left, greaterThanOrEqualTo(canvasRect.left));
    expect(imageRect.right, lessThanOrEqualTo(canvasRect.right));
  });

  testWidgets('includes Ironwood funds in the mobile shielded balance', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        _syncedState(
          orchardBalance: BigInt.from(100000000),
          ironwoodBalance: BigInt.from(200000000),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.textContaining('3 ZEC', findRichText: true), findsOneWidget);
  });

  testWidgets('opens the move out of Sapling, next to the one out of Orchard', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _app(
        _syncedState(orchardBalance: BigInt.from(211200000)),
        migrationCta: IronwoodHomeMigrationCtaState.start(
          network: 'main',
          accountUuid: 'account-1',
        ),
        overrides: [
          poolMigrationOfferProvider(
            poolMigrationTestCrossing,
          ).overrideWithValue(
            PoolMigrationOffer.of(poolMigrationTestPlan([300004000])),
          ),
        ],
      ),
    );
    await tester.pump();
    await tester.pump();
    final sapling = find.text('Migrate 3.00004 ZEC from Sapling');
    expect(
      tester.getTopLeft(sapling).dy,
      lessThan(
        tester.getTopLeft(find.text('Migrate 2.112 ZEC from Orchard')).dy,
      ),
    );
    await tester.ensureVisible(sapling);
    await tester.tap(sapling);
    await tester.pumpAndSettle();
    expect(find.text('sapling intro route'), findsOneWidget);
  });

  testWidgets('a small Orchard remainder keeps the regular Home card', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _app(
        _syncedState(
          orchardBalance: BigInt.from(500000),
          ironwoodBalance: BigInt.from(30000000),
        ),
        migrationCta: null,
        overrides: [
          ironwoodPostMigrationStateProvider.overrideWith(
            (ref) async => IronwoodPostMigrationState.complete(
              network: 'main',
              accountUuid: 'account-1',
              status: _migrationStatusForPhase(
                kIronwoodMigrationReadyImmediatePhase,
              ),
            ),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Migration required'), findsNothing);
    expect(
      find.byKey(const ValueKey('mobile_home_ironwood_migration_banner')),
      findsNothing,
    );
    expect(find.text('Send'), findsOneWidget);
  });

  testWidgets('shows the Ironwood home card state without hiding actions', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      _app(
        _syncedState(orchardBalance: BigInt.from(211200000)),
        marketData: const ZecMarketData(
          usdPrice: 568.2386363,
          change24hPct: 13.12,
        ),
        migrationCta: IronwoodHomeMigrationCtaState.start(
          network: 'main',
          accountUuid: 'account-1',
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('Migration required'), findsOneWidget);
    expect(
      tester
          .getSize(
            find.byKey(
              const ValueKey('mobile_home_ironwood_migration_required_pill'),
            ),
          )
          .height,
      40,
    );
    expect(find.text(r'$1,200.12'), findsOneWidget);
    expect(
      find.byKey(
        const ValueKey('mobile_home_ironwood_migration_banner_background'),
      ),
      findsOneWidget,
    );
    final migrationPill = find.byKey(
      const ValueKey('mobile_home_ironwood_migration_required_pill'),
    );
    final migrationPillIcon = find.descendant(
      of: migrationPill,
      matching: find.byType(AppIcon),
    );
    final migrationPillLabel = find.descendant(
      of: migrationPill,
      matching: find.text('Migration required'),
    );
    expect(
      tester.getTopLeft(migrationPillLabel).dx -
          tester.getTopRight(migrationPillIcon).dx,
      8,
    );
    expect(
      tester
          .widget<Image>(
            find.byKey(
              const ValueKey(
                'mobile_home_ironwood_migration_banner_background',
              ),
            ),
          )
          .fit,
      BoxFit.fill,
    );
    final imageMask = tester.widget<ShaderMask>(
      find.byKey(
        const ValueKey('mobile_home_ironwood_migration_banner_image_mask'),
      ),
    );
    expect(imageMask.blendMode, BlendMode.dstIn);
    final maskShader = imageMask.shaderCallback(
      const Rect.fromLTWH(0, 0, 361, 52),
    );
    expect(maskShader, isA<Shader>());
    final blinkRipple = find.byKey(
      const ValueKey('mobile_home_ironwood_migration_blink_ripple'),
    );
    expect(tester.widget<Opacity>(blinkRipple).opacity, 1);
    expect(tester.getSize(blinkRipple), const Size.square(8));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.widget<Opacity>(blinkRipple).opacity, closeTo(0.5, 0.001));
    expect(tester.getSize(blinkRipple), const Size.square(32));
    final rippleDecoration =
        tester
                .widget<DecoratedBox>(
                  find.descendant(
                    of: blinkRipple,
                    matching: find.byType(DecoratedBox),
                  ),
                )
                .decoration
            as BoxDecoration;
    expect((rippleDecoration.border! as Border).top.width, 2);
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.widget<Opacity>(blinkRipple).opacity, 0);
    expect(tester.getSize(blinkRipple), const Size.square(56));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.widget<Opacity>(blinkRipple).opacity, 1);
    expect(tester.getSize(blinkRipple), const Size.square(8));
    expect(find.text('Send'), findsOneWidget);
    expect(
      tester
          .widget<AppButton>(find.byKey(const ValueKey('mobile_home_send')))
          .onPressed,
      isNotNull,
    );
    expect(find.text('Receive'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_home_ironwood_migration_banner')),
      findsOneWidget,
    );
    expect(
      tester
          .getSize(
            find.byKey(const ValueKey('mobile_home_ironwood_migration_banner')),
          )
          .height,
      52,
    );

    await tester.tap(find.text('Migration required'));
    await tester.pumpAndSettle();
    expect(find.text('migration intro route'), findsOneWidget);
  });

  testWidgets('routes to a finished migration once per session', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        _syncedState(orchardBalance: BigInt.zero),
        migrationCompletion: AsyncData(
          IronwoodMigrationCompletionState.visible(
            network: 'main',
            accountUuid: 'account-1',
            completionId: 'completion-1',
            transferredZatoshi: BigInt.from(14_212_300_000),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('migration complete route'), findsOneWidget);

    // Leaving the completion screen unmounts the host. Returning home must not
    // route back into a completion the user was already shown.
    GoRouter.of(
      tester.element(find.text('migration complete route')),
    ).go('/home');
    await tester.pumpAndSettle();

    expect(find.text('migration complete route'), findsNothing);
  });

  testWidgets('does not route away from the tab the user switched to', (
    tester,
  ) async {
    // The host stays mounted on the home branch of the shell, where
    // `GoRouterState.of` keeps reporting /home after the user switches tabs.
    // Reading that instead of the router's location let a finished migration
    // pull the user off whatever they were doing.
    final completion = Completer<IronwoodMigrationCompletionState>();
    await tester.pumpWidget(
      _app(
        _syncedState(orchardBalance: BigInt.zero),
        migrationCompletionFuture: completion.future,
        useShellRouter: true,
      ),
    );
    await tester.pumpAndSettle();

    GoRouter.of(
      tester.element(find.byType(MobileHomeScreen)),
    ).go('/shell-activity');
    await tester.pumpAndSettle();
    expect(find.text('shell activity route'), findsOneWidget);

    completion.complete(
      IronwoodMigrationCompletionState.visible(
        network: 'main',
        accountUuid: 'account-1',
        completionId: 'completion-1',
        transferredZatoshi: BigInt.from(14_212_300_000),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('migration complete route'), findsNothing);
    expect(find.text('shell activity route'), findsOneWidget);
  });

  testWidgets('does not route to another account\'s completion', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        _syncedState(orchardBalance: BigInt.zero),
        migrationCompletion: AsyncData(
          IronwoodMigrationCompletionState.visible(
            network: 'main',
            accountUuid: 'another-account',
            completionId: 'completion-2',
            transferredZatoshi: BigInt.from(14_212_300_000),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('migration complete route'), findsNothing);
  });

  testWidgets('does not route while the completion state is unsettled', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        _syncedState(orchardBalance: BigInt.zero),
        migrationCompletion: const AsyncLoading(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('migration complete route'), findsNothing);
  });

  testWidgets('keeps wallet actions available while migration is required', (
    tester,
  ) async {
    final feedback = recordHaptics(tester);
    const requiredCta = IronwoodHomeMigrationCtaState.start(
      network: 'main',
      accountUuid: 'account-1',
    );
    await tester.pumpWidget(
      _app(
        _syncedState(orchardBalance: BigInt.from(100000000)),
        migrationPresentationCta: requiredCta,
      ),
    );
    await tester.pump();

    expect(find.text('Migration required'), findsOneWidget);
    expect(
      tester
          .widget<AppButton>(find.byKey(const ValueKey('mobile_home_send')))
          .onPressed,
      isNotNull,
    );
    expect(find.byKey(const ValueKey('mobile_home_pay')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('mobile_home_send')));
    await tester.pumpAndSettle();
    expect(find.text('send route'), findsOneWidget);
    expect(feedback, ['HapticFeedbackType.lightImpact']);
  });

  testWidgets('shows total balance and remaining amount while migrating', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final now = DateTime.now().millisecondsSinceEpoch;
    final status = rust_sync.MigrationStatus(
      phase: kIronwoodMigrationWaitingConfirmationsPhase,
      activeRunId: 'run-1',
      targetValuesZatoshi: frb.Uint64List.fromList([100000000, 200000000]),
      preparedNoteCount: 2,
      denominationConfirmationCount: 3,
      denominationConfirmationTarget: 3,
      denominationSplitCompletedCount: 1,
      denominationSplitTotalCount: 1,
      pendingTxCount: 1,
      broadcastedTxCount: 2,
      confirmedTxCount: 1,
      totalCount: 2,
      signedChildPcztCount: 0,
      pendingSplitStageCount: 0,
      canAbandon: false,
      signingBatchLimit: 50,
      scheduleMeanDelayBlocks: 144,
      scheduleMaxDelayBlocks: 576,
      scheduledBroadcasts: [
        rust_sync.MigrationScheduledBroadcast(
          txidHex: 'confirmed',
          valueZatoshi: BigInt.from(100000000),
          scheduledAtMs: now,
          scheduledHeight: 3000000,
          status: 'confirmed',
        ),
        rust_sync.MigrationScheduledBroadcast(
          txidHex: 'scheduled',
          valueZatoshi: BigInt.from(200000000),
          scheduledAtMs: now,
          scheduledHeight: 3000144,
          status: 'scheduled',
        ),
      ],
      parts: const [],
    );

    await tester.pumpWidget(
      _app(
        _syncedState(
          orchardBalance: BigInt.from(200000000),
          ironwoodBalance: BigInt.from(150000000),
          ironwoodPendingBalance: BigInt.from(50000000),
        ),
        migrationCta: IronwoodHomeMigrationCtaState.resume(
          network: 'main',
          accountUuid: 'account-1',
          status: status,
        ),
        swapEnabled: true,
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(
      tester
          .widget<Text>(
            find.byKey(const ValueKey('mobile_home_shielded_balance')),
          )
          .textSpan
          ?.toPlainText(),
      '4 ZEC',
    );
    expect(find.text('2 ZEC still migrating'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_home_ironwood_migration_loader')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<AppButton>(find.byKey(const ValueKey('mobile_home_send')))
          .onPressed,
      isNotNull,
    );
    expect(find.byKey(const ValueKey('mobile_home_pay')), findsOneWidget);
  });

  testWidgets('includes locked Orchard holdings in the migrating amount', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        _syncedState(
          orchardBalance: BigInt.from(50_000_000),
          orchardLockedBalance: BigInt.from(150_000_000),
          ironwoodBalance: BigInt.from(200_000_000),
        ),
        migrationCta: IronwoodHomeMigrationCtaState.resume(
          network: 'main',
          accountUuid: 'account-1',
          status: _migrationStatusForPhase(
            kIronwoodMigrationBroadcastScheduledPhase,
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('2 ZEC still migrating'), findsOneWidget);
  });

  testWidgets('privacy mode masks the migrating amount in the banner', (
    tester,
  ) async {
    tester.view.physicalSize =
        const Size(393, 852) * tester.view.devicePixelRatio;
    addTearDown(tester.view.resetPhysicalSize);
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      _app(
        _syncedState(
          orchardBalance: BigInt.from(200_000_000),
          ironwoodBalance: BigInt.from(200_000_000),
        ),
        migrationCta: IronwoodHomeMigrationCtaState.resume(
          network: 'main',
          accountUuid: 'account-1',
          status: _migrationStatusForPhase(
            kIronwoodMigrationBroadcastScheduledPhase,
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('2 ZEC still migrating'), findsOneWidget);
    expect(
      find.bySemanticsLabel(RegExp('2 ZEC still migrating')),
      findsOneWidget,
    );

    await tester.tap(find.bySemanticsLabel('Hide balance'));
    await tester.pump();

    expect(find.text('•••••• ZEC still migrating'), findsOneWidget);
    expect(
      find.bySemanticsLabel(RegExp(r'•{6} ZEC still migrating')),
      findsOneWidget,
    );
    expect(find.text('2 ZEC still migrating'), findsNothing);
    expect(
      find.bySemanticsLabel(RegExp('2 ZEC still migrating')),
      findsNothing,
    );
    expect(find.textContaining('ZEC ZEC', findRichText: true), findsNothing);
    expect(find.bySemanticsLabel(RegExp('ZEC ZEC')), findsNothing);
    semantics.dispose();
  });

  testWidgets('waits for confirmation after Orchard holdings reach zero', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        _syncedState(ironwoodBalance: BigInt.from(200_000_000)),
        migrationCta: IronwoodHomeMigrationCtaState.resume(
          network: 'main',
          accountUuid: 'account-1',
          status: _migrationStatusForPhase(
            kIronwoodMigrationWaitingConfirmationsPhase,
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Waiting for confirmation...'), findsOneWidget);
    expect(find.text('Migration in progress'), findsNothing);
  });

  testWidgets(
    'keeps the Orchard balance visible before any Ironwood funds arrive',
    (tester) async {
      final status = rust_sync.MigrationStatus(
        phase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
        activeRunId: 'run-1',
        targetValuesZatoshi: frb.Uint64List.fromList([500000000, 200000000]),
        preparedNoteCount: 2,
        denominationConfirmationCount: 1,
        denominationConfirmationTarget: 3,
        denominationSplitCompletedCount: 0,
        denominationSplitTotalCount: 1,
        pendingTxCount: 0,
        broadcastedTxCount: 0,
        confirmedTxCount: 0,
        totalCount: 2,
        signedChildPcztCount: 0,
        pendingSplitStageCount: 1,
        canAbandon: false,
        signingBatchLimit: 50,
        scheduleMeanDelayBlocks: 144,
        scheduleMaxDelayBlocks: 576,
        scheduledBroadcasts: const [],
        parts: [
          rust_sync.MigrationPartStatus(
            partIndex: 0,
            valueZatoshi: BigInt.from(500000000),
            state: rust_sync.MigrationPartState.completed,
            confirmationCount: 3,
            confirmationTarget: 3,
          ),
          rust_sync.MigrationPartStatus(
            partIndex: 1,
            valueZatoshi: BigInt.from(200000000),
            state: rust_sync.MigrationPartState.migrating,
            confirmationCount: 0,
            confirmationTarget: 3,
          ),
        ],
      );

      await tester.pumpWidget(
        _app(
          _syncedState(orchardBalance: BigInt.from(700000000)),
          migrationCta: IronwoodHomeMigrationCtaState.resume(
            network: 'main',
            accountUuid: 'account-1',
            status: status,
          ),
          swapEnabled: true,
        ),
      );
      await tester.pump();

      expect(
        tester
            .widget<Text>(
              find.byKey(const ValueKey('mobile_home_shielded_balance')),
            )
            .textSpan
            ?.toPlainText(),
        '7 ZEC',
      );
      expect(find.text('Receive your first ZEC'), findsNothing);
      expect(find.text('Preparing migration'), findsOneWidget);
      expect(find.text('2 ZEC still migrating'), findsNothing);
      expect(
        tester
            .widget<AppButton>(find.byKey(const ValueKey('mobile_home_send')))
            .onPressed,
        isNull,
      );
      expect(find.byKey(const ValueKey('mobile_home_pay')), findsNothing);
    },
  );

  testWidgets('stops calling a run that is ready to migrate preparation', (
    tester,
  ) async {
    final status = rust_sync.MigrationStatus(
      phase: kIronwoodMigrationReadyToMigratePhase,
      activeRunId: 'run-1',
      targetValuesZatoshi: frb.Uint64List.fromList([500000000, 200000000]),
      preparedNoteCount: 2,
      denominationConfirmationCount: 3,
      denominationConfirmationTarget: 3,
      denominationSplitCompletedCount: 1,
      denominationSplitTotalCount: 1,
      pendingTxCount: 0,
      broadcastedTxCount: 0,
      confirmedTxCount: 0,
      totalCount: 2,
      signedChildPcztCount: 2,
      pendingSplitStageCount: 0,
      canAbandon: false,
      signingBatchLimit: 50,
      scheduleMeanDelayBlocks: 144,
      scheduleMaxDelayBlocks: 576,
      scheduledBroadcasts: const [],
      parts: [
        rust_sync.MigrationPartStatus(
          partIndex: 0,
          valueZatoshi: BigInt.from(500000000),
          state: rust_sync.MigrationPartState.scheduled,
          confirmationCount: 0,
          confirmationTarget: 3,
        ),
        rust_sync.MigrationPartStatus(
          partIndex: 1,
          valueZatoshi: BigInt.from(200000000),
          state: rust_sync.MigrationPartState.scheduled,
          confirmationCount: 0,
          confirmationTarget: 3,
        ),
      ],
    );

    await tester.pumpWidget(
      _app(
        _syncedState(orchardBalance: BigInt.from(700000000)),
        migrationCta: IronwoodHomeMigrationCtaState.resume(
          network: 'main',
          accountUuid: 'account-1',
          status: status,
        ),
      ),
    );
    await tester.pump();

    // Preparation is done for this run; the status screen already shows batch
    // progress, so home must not describe it as still preparing.
    expect(find.text('Preparing migration'), findsNothing);
    expect(find.text('7 ZEC still migrating'), findsOneWidget);
  });

  testWidgets('uses Orchard holdings instead of incomplete part amounts', (
    tester,
  ) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final status = rust_sync.MigrationStatus(
      phase: kIronwoodMigrationWaitingConfirmationsPhase,
      activeRunId: 'run-1',
      targetValuesZatoshi: frb.Uint64List.fromList([
        100000000,
        200000000,
        300000000,
      ]),
      preparedNoteCount: 3,
      denominationConfirmationCount: 3,
      denominationConfirmationTarget: 3,
      denominationSplitCompletedCount: 1,
      denominationSplitTotalCount: 1,
      pendingTxCount: 2,
      broadcastedTxCount: 0,
      confirmedTxCount: 1,
      totalCount: 3,
      signedChildPcztCount: 0,
      pendingSplitStageCount: 0,
      canAbandon: false,
      signingBatchLimit: 50,
      scheduleMeanDelayBlocks: 144,
      scheduleMaxDelayBlocks: 576,
      scheduledBroadcasts: [
        rust_sync.MigrationScheduledBroadcast(
          txidHex: 'incomplete-broadcast-subset',
          valueZatoshi: BigInt.from(300000000),
          scheduledAtMs: now,
          scheduledHeight: 3000144,
          status: 'scheduled',
        ),
      ],
      parts: [
        rust_sync.MigrationPartStatus(
          partIndex: 0,
          valueZatoshi: BigInt.from(100000000),
          state: rust_sync.MigrationPartState.completed,
          confirmationCount: 3,
          confirmationTarget: 3,
        ),
        rust_sync.MigrationPartStatus(
          partIndex: 1,
          valueZatoshi: BigInt.from(200000000),
          state: rust_sync.MigrationPartState.migrating,
          confirmationCount: 0,
          confirmationTarget: 3,
        ),
        rust_sync.MigrationPartStatus(
          partIndex: 2,
          valueZatoshi: BigInt.from(300000000),
          state: rust_sync.MigrationPartState.scheduled,
          confirmationCount: 0,
          confirmationTarget: 3,
        ),
      ],
    );

    await tester.pumpWidget(
      _app(
        _syncedState(
          orchardBalance: BigInt.from(500000000),
          ironwoodBalance: BigInt.from(100000000),
        ),
        migrationCta: IronwoodHomeMigrationCtaState.resume(
          network: 'main',
          accountUuid: 'account-1',
          status: status,
        ),
      ),
    );
    await tester.pump();

    expect(find.text('5 ZEC still migrating'), findsOneWidget);
    expect(find.text('3 ZEC still migrating'), findsNothing);
  });

  testWidgets('marks a migration that is more than two hours late', (
    tester,
  ) async {
    final status = _lateMigrationStatus();

    await tester.pumpWidget(
      _app(
        _syncedState(
          orchardBalance: BigInt.from(100000000),
          chainTipHeight: 3000096,
        ),
        migrationCta: IronwoodHomeMigrationCtaState.resume(
          network: 'main',
          accountUuid: 'account-1',
          status: status,
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Migration needs attention'), findsOneWidget);
    expect(
      find.text('A migration transaction needs attention'),
      findsOneWidget,
    );
    expect(find.textContaining('ready for signing'), findsNothing);
    expect(
      find.byKey(const ValueKey('mobile_home_ironwood_migration_attention')),
      findsNothing,
    );
    expect(
      find.byKey(
        const ValueKey('mobile_home_ironwood_migration_banner_background'),
      ),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('mobile_home_ironwood_migration_loader')),
      findsNothing,
    );
  });

  testWidgets('labels proof-ready work without calling it signing', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        _syncedState(
          orchardBalance: BigInt.from(100000000),
          scannedHeight: 3000000,
          chainTipHeight: 3000000,
        ),
        migrationCta: IronwoodHomeMigrationCtaState.resume(
          network: 'main',
          accountUuid: 'account-1',
          status: _proofReadyMigrationStatus(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Next migration batch is ready'), findsOneWidget);
    expect(find.text('Your next migration batch is ready'), findsOneWidget);
    expect(find.textContaining('sign'), findsNothing);
  });

  testWidgets('does not request a signed batch before its proof window', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        _syncedState(
          orchardBalance: BigInt.from(100000000),
          scannedHeight: 3000000,
          chainTipHeight: 3000000,
        ),
        migrationCta: IronwoodHomeMigrationCtaState.resume(
          network: 'main',
          accountUuid: 'account-1',
          status: _proofReadyMigrationStatus(nextActionHeight: 3000020),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Next migration batch is ready'), findsNothing);
    expect(find.text('Your next migration batch is ready'), findsNothing);
    expect(
      find.byKey(const ValueKey('mobile_home_ironwood_migration_banner')),
      findsOneWidget,
    );
  });

  testWidgets(
    'does not request proof when height is due but preflight is not',
    (tester) async {
      await tester.pumpWidget(
        _app(
          _syncedState(
            orchardBalance: BigInt.from(100000000),
            scannedHeight: 3000000,
            chainTipHeight: 3000000,
          ),
          migrationCta: IronwoodHomeMigrationCtaState.resume(
            network: 'main',
            accountUuid: 'account-1',
            status: _proofReadyMigrationStatus(proofReady: false),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Next migration batch is ready'), findsNothing);
      expect(find.text('Your next migration batch is ready'), findsNothing);
    },
  );

  testWidgets('does not request proof before migration height is known', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        _syncedState(
          orchardBalance: BigInt.from(100000000),
          scannedHeight: 0,
          chainTipHeight: 3000020,
        ),
        migrationCta: IronwoodHomeMigrationCtaState.resume(
          network: 'main',
          accountUuid: 'account-1',
          status: _proofReadyMigrationStatus(nextActionHeight: 3000020),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Next migration batch is ready'), findsNothing);
    expect(find.text('Your next migration batch is ready'), findsNothing);
  });

  testWidgets(
    'recognizes a due proof batch before a later scheduled broadcast',
    (tester) async {
      final status = _proofReadyMigrationStatus(
        phase: kIronwoodMigrationBroadcastScheduledPhase,
        scheduledBroadcasts: [
          rust_sync.MigrationScheduledBroadcast(
            txidHex: 'future',
            valueZatoshi: BigInt.from(100000000),
            scheduledAtMs: DateTime.now()
                .add(const Duration(hours: 3))
                .millisecondsSinceEpoch,
            scheduledHeight: 3000100,
            status: 'scheduled',
          ),
        ],
      );

      await tester.pumpWidget(
        _app(
          _syncedState(
            orchardBalance: BigInt.from(100000000),
            scannedHeight: 3000000,
            chainTipHeight: 3000000,
          ),
          migrationCta: IronwoodHomeMigrationCtaState.resume(
            network: 'main',
            accountUuid: 'account-1',
            status: status,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Next migration batch is ready'), findsOneWidget);
      expect(find.text('Your next migration batch is ready'), findsOneWidget);
      expect(find.text('Migration needs attention'), findsNothing);
      expect(
        find.text('A migration transaction needs attention'),
        findsNothing,
      );
    },
  );

  testWidgets('does not mistake an overdue broadcast for a proof batch', (
    tester,
  ) async {
    final status = _proofReadyMigrationStatus(
      phase: kIronwoodMigrationBroadcastScheduledPhase,
      nextActionHeight: 2999904,
      scheduledBroadcasts: [
        rust_sync.MigrationScheduledBroadcast(
          txidHex: 'overdue',
          valueZatoshi: BigInt.from(100000000),
          scheduledAtMs: DateTime.now()
              .subtract(const Duration(hours: 3))
              .millisecondsSinceEpoch,
          scheduledHeight: 2999904,
          status: 'scheduled',
        ),
      ],
    );

    await tester.pumpWidget(
      _app(
        _syncedState(
          orchardBalance: BigInt.from(100000000),
          scannedHeight: 3000000,
          chainTipHeight: 3000000,
        ),
        migrationCta: IronwoodHomeMigrationCtaState.resume(
          network: 'main',
          accountUuid: 'account-1',
          status: status,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Migration needs attention'), findsOneWidget);
    expect(find.text('Next migration batch is ready'), findsNothing);
  });

  testWidgets('labels software needs-input work as continue', (tester) async {
    await tester.pumpWidget(
      _app(
        _syncedState(orchardBalance: BigInt.from(100000000)),
        migrationCta: IronwoodHomeMigrationCtaState.resume(
          network: 'main',
          accountUuid: 'account-1',
          status: _proofReadyMigrationStatus(needsInput: true),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Continue your migration'), findsNWidgets(2));
    expect(find.textContaining('sign'), findsNothing);
  });

  testWidgets(
    'does not mark a migration late before scanned height catches up',
    (tester) async {
      await tester.pumpWidget(
        _app(
          _syncedState(
            orchardBalance: BigInt.from(100000000),
            scannedHeight: 2999999,
            chainTipHeight: 3000096,
          ),
          migrationCta: IronwoodHomeMigrationCtaState.resume(
            network: 'main',
            accountUuid: 'account-1',
            status: _lateMigrationStatus(),
          ),
        ),
      );
      await tester.pump();

      expect(
        find.byKey(const ValueKey('mobile_home_ironwood_migration_attention')),
        findsNothing,
      );
      expect(find.text('Go to migration page'), findsNothing);
    },
  );

  testWidgets(
    'does not present migration attention just because sync advances',
    (tester) async {
      final syncNotifier = FakeSyncNotifier(
        _syncedState(
          orchardBalance: BigInt.from(100000000),
          scannedHeight: 2999999,
          chainTipHeight: 3000096,
        ),
      );
      await tester.pumpWidget(
        _app(
          syncNotifier.initialState!,
          syncNotifier: syncNotifier,
          migrationCta: IronwoodHomeMigrationCtaState.resume(
            network: 'main',
            accountUuid: 'account-1',
            status: _lateMigrationStatus(),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Go to migration page'), findsNothing);

      syncNotifier.setSyncState(
        _syncedState(
          orchardBalance: BigInt.from(100000000),
          scannedHeight: 3000096,
          chainTipHeight: 3000096,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('Go to migration page'), findsNothing);
    },
  );

  testWidgets('unmounts migration attention outside the Home route', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(_syncedState(orchardBalance: BigInt.from(100000000))),
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey('mobile_home_migration_attention_host')),
      findsOneWidget,
    );

    final homeContext = tester.element(find.byType(MobileHomeScreen));
    homeContext.push('/send');
    await tester.pumpAndSettle();

    expect(find.text('send route'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_home_migration_attention_host')),
      findsNothing,
    );
  });

  testWidgets(
    'does not repeat the same migration attention after resume reconciliation',
    (tester) async {
      final coordinator = _ResumeGateMigrationCoordinator();
      await tester.pumpWidget(
        _app(
          _syncedState(
            orchardBalance: BigInt.from(100000000),
            scannedHeight: 3000096,
            chainTipHeight: 3000096,
          ),
          migrationCta: IronwoodHomeMigrationCtaState.resume(
            network: 'main',
            accountUuid: 'account-1',
            status: _lateMigrationStatus(),
          ),
          migrationCoordinator: () => coordinator,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Go to migration page'), findsOneWidget);
      await tester.tap(find.text('I’ll visit later'));
      await tester.pumpAndSettle();
      expect(find.text('Go to migration page'), findsNothing);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();

      expect(coordinator.refreshCount, 1);
      expect(find.text('Go to migration page'), findsNothing);

      coordinator.refresh.complete();
      await tester.pumpAndSettle();

      expect(find.text('Go to migration page'), findsNothing);
    },
  );

  testWidgets(
    'does not present an action already seen on the migration status screen',
    (tester) async {
      final status = _lateMigrationStatus();
      const currentHeight = 3000096;
      final attention = mobileIronwoodMigrationAttention(
        status,
        currentHeight: currentHeight,
        broadcastHeight: currentHeight,
        isKeystone: false,
        blockSpacing: BlockSpacing.preNu7,
      )!;
      final fingerprint = mobileIronwoodMigrationAttentionFingerprint(
        accountUuid: 'account-1',
        runId: status.activeRunId!,
        status: status,
        attention: attention,
      );

      await tester.pumpWidget(
        _app(
          _syncedState(
            orchardBalance: BigInt.from(100000000),
            scannedHeight: currentHeight,
            chainTipHeight: currentHeight,
          ),
          migrationCta: IronwoodHomeMigrationCtaState.resume(
            network: 'main',
            accountUuid: 'account-1',
            status: status,
          ),
          seenMigrationAttentionFingerprints: {fingerprint},
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Go to migration page'), findsNothing);
      expect(find.text('Migration needs attention'), findsOneWidget);
    },
  );

  testWidgets('Ironwood home surfaces do not overflow at 320 by 568', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 568));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      _app(
        _syncedState(orchardBalance: BigInt.from(14312000000)),
        migrationCta: IronwoodHomeMigrationCtaState.start(
          network: 'main',
          accountUuid: 'account-1',
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    expect(tester.takeException(), isNull);
    final banner = find.byKey(
      const ValueKey('mobile_home_ironwood_migration_banner'),
    );
    await tester.ensureVisible(banner);
    await tester.pump();
    expect(banner.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('uses compact balance precision for long decimals', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        _syncedState(
          orchardBalance: BigInt.from(44_291_641),
          transparentBalance: BigInt.from(12_345_678),
          canShieldTransparentBalance: true,
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(
      tester
          .widget<Text>(
            find.byKey(const ValueKey('mobile_home_shielded_balance')),
          )
          .textSpan
          ?.toPlainText(),
      '0.44291 ZEC',
    );
    expect(find.textContaining('0.44291641', findRichText: true), findsNothing);
    expect(find.text('Transparent: 0.12345 ZEC'), findsOneWidget);
  });

  testWidgets('shows transparent balance tray with shield action', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        _syncedState(
          orchardBalance: BigInt.from(14312000000),
          transparentBalance: BigInt.from(242000000),
          canShieldTransparentBalance: true,
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(
      find.byKey(const ValueKey('mobile_home_transparent_balance_strip')),
      findsOneWidget,
    );
    expect(find.text('Transparent: 2.42 ZEC'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_home_shield_balance_button')),
      findsOneWidget,
    );
    expect(find.text('Shield'), findsOneWidget);
  });

  testWidgets('keeps transparent funds a pending spend holds in the tray', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        _syncedState(
          orchardBalance: BigInt.from(14312000000),
        ).copyWith(transparentLockedBalance: BigInt.from(242000000)),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(
      find.byKey(const ValueKey('mobile_home_transparent_balance_strip')),
      findsOneWidget,
    );
    expect(find.text('Transparent: 2.42 ZEC'), findsOneWidget);
  });

  testWidgets(
    'shows a missing swap and a failed first transparent check together',
    (tester) async {
      await tester.pumpWidget(
        _app(
          SyncState(
            accountUuid: 'account-1',
            hasAccountScopedData: true,
            percentage: 1,
            transparentAuthority:
                rust_sync.TransparentBalanceAuthority.lastKnown,
            transparentLastKnownBalance: BigInt.zero,
            transparentPrivate: true,
            transparentCheck: rust_sync.PaymentCheck.failed,
            swapCheck: rust_sync.PaymentCheck.failed,
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      final warning = find.text('A swap payment or refund may be missing.');
      expect(warning, findsOneWidget);
      expect(
        tester.widget<Text>(warning).style?.fontSize,
        AppTypography.bodyMedium.fontSize,
      );
      expect(
        find.byKey(const ValueKey('mobile_home_transparent_balance_hint')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('mobile_home_shield_balance_button')),
        findsNothing,
      );
    },
  );

  testWidgets('shows a stopped recovery with its reason on tap', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          percentage: 1.0,
          orchardBalance: BigInt.from(14312000000),
          transparentAuthority: rust_sync.TransparentBalanceAuthority.stopped,
          transparentLastKnownBalance: BigInt.from(242000000),
          transparentStop: rust_sync.TransparentStopReason.legacyDiscrepancy,
          transparentPrivate: true,
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(
      find.text('Transparent: 2.42 (last known, recovery stopped) ZEC'),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('mobile_home_shield_balance_button')),
      findsNothing,
    );
    final hint = tester.widget<AppTooltip>(
      find.byKey(const ValueKey('mobile_home_transparent_balance_hint')),
    );
    expect(
      hint.message,
      contains("Earlier public records don't match private recovery"),
    );
    expect(hint.tapToShow, isTrue);
  });

  testWidgets('Vizor Vault shielding opens the QR signing page', (
    tester,
  ) async {
    final syncNotifier = FakeSyncNotifier(
      _syncedState(
        orchardBalance: BigInt.from(1492000000),
        transparentBalance: BigInt.from(1412000000),
        canShieldTransparentBalance: true,
      ),
    );
    await tester.pumpWidget(
      _app(
        syncNotifier.initialState!,
        syncNotifier: syncNotifier,
        accountState: const AccountState(
          accounts: [
            AccountInfo(
              uuid: 'account-1',
              name: 'Vault',
              zip32AccountIndex: 0,
              order: 0,
              isHardware: true,
              hardwareSignerKind: HardwareSignerKind.vault,
            ),
          ],
          activeAccountUuid: 'account-1',
          activeAddress: 'u1homeaddress',
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    // The transparent tray enters when the asynchronous balance arrives.
    await tester.pump(const Duration(milliseconds: 500));

    await tester.tap(
      find.byKey(const ValueKey('mobile_home_shield_balance_button')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byType(VaultSigningPage), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('Ledger shielding returns Home with immediate balance updates', (
    tester,
  ) async {
    final syncNotifier = FakeSyncNotifier(
      _syncedState(
        orchardBalance: BigInt.from(1492000000),
        transparentBalance: BigInt.from(1412000000),
        canShieldTransparentBalance: true,
      ),
    );
    await tester.pumpWidget(
      _app(
        syncNotifier.initialState!,
        syncNotifier: syncNotifier,
        accountState: const AccountState(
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
          activeAddress: 'u1homeaddress',
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    // The transparent tray enters when the asynchronous balance arrives.
    await tester.pump(const Duration(milliseconds: 500));

    await tester.tap(
      find.byKey(const ValueKey('mobile_home_shield_balance_button')),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('mobile_ledger_shield_route')),
      findsOneWidget,
    );

    syncNotifier.setSyncState(
      _syncedState(orchardBalance: BigInt.from(2904000000)),
    );
    GoRouter.of(
      tester.element(find.byKey(const ValueKey('mobile_ledger_shield_route'))),
    ).pop();
    await tester.pump();
    await tester.pump();

    expect(
      find.text('29.04 ZEC', findRichText: true, skipOffstage: false),
      findsOneWidget,
    );
    await tester.pumpAndSettle();

    syncNotifier.setSyncState(
      _syncedState(orchardBalance: BigInt.from(3004000000)),
    );
    await tester.pump();
    expect(find.text('30.04 ZEC', findRichText: true), findsOneWidget);
  });

  testWidgets('animates transparent balance tray away before removal', (
    tester,
  ) async {
    final syncNotifier = FakeSyncNotifier(
      _syncedState(
        orchardBalance: BigInt.from(14312000000),
        transparentBalance: BigInt.from(242000000),
        canShieldTransparentBalance: true,
      ),
    );
    await tester.pumpWidget(
      _app(syncNotifier.initialState!, syncNotifier: syncNotifier),
    );
    await tester.pump();
    await tester.pump();
    // The transparent tray enters when the asynchronous balance arrives.
    await tester.pump(const Duration(milliseconds: 500));

    final stripFinder = find.byKey(
      const ValueKey('mobile_home_transparent_balance_strip'),
    );
    expect(stripFinder, findsOneWidget);
    final expandedHeight = tester.getSize(stripFinder).height;
    expect(expandedHeight, moreOrLessEquals(57));

    syncNotifier.setSyncState(
      _syncedState(orchardBalance: BigInt.from(14312000000)),
    );
    await tester.pump();
    expect(stripFinder, findsOneWidget);

    await tester.pump(const Duration(milliseconds: 70));
    expect(tester.getSize(stripFinder).height, lessThan(expandedHeight));

    // The fading tray still shows the last amount, but hiding is immediate.
    expect(find.textContaining('2.42'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp(r'2\.42')), findsWidgets);
    await tester.tap(find.bySemanticsLabel('Hide balance'));
    await tester.pump();
    expect(find.textContaining('2.42'), findsNothing);
    expect(find.bySemanticsLabel(RegExp(r'2\.42')), findsNothing);
    expect(find.text('Transparent: •••••• ZEC'), findsOneWidget);

    await tester.pumpAndSettle();
    expect(stripFinder, findsNothing);
  });

  for (final isLight in [true, false]) {
    testWidgets(
      'Home secondary action fills in ${isLight ? 'light' : 'dark'} mode',
      (tester) async {
        await tester.pumpWidget(
          _app(
            _syncedState(orchardBalance: BigInt.from(14312000000)),
            theme: isLight ? AppThemeData.light : AppThemeData.dark,
          ),
        );
        await tester.pump();
        await tester.pump();

        final colors = AppThemeData.dark.colors;
        final expected = isLight
            ? colors.text.homeCard.withValues(alpha: 0.08)
            : colors.button.secondary.bg;
        for (final action in ['receive', 'pay']) {
          final pill = tester.widget<AnimatedContainer>(
            find.descendant(
              of: find.byKey(ValueKey('mobile_home_$action')),
              matching: find.byType(AnimatedContainer),
            ),
          );
          expect(
            (pill.decoration! as ShapeDecoration).color,
            expected,
            reason: action,
          );
        }
      },
    );
  }

  for (final (width, scale, stacked) in [
    (360.0, 1.0, false),
    (360.0, 1.15, false),
    (360.0, 1.3, false),
    (412.0, 1.3, false),
    (320.0, 1.0, false),
    (320.0, 1.4, true),
  ]) {
    testWidgets('balance actions fit at width $width and scale $scale', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(Size(width, 852));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(
        _app(_syncedState(orchardBalance: BigInt.from(100000000))),
      );
      await tester.pumpAndSettle();

      final rects = <Rect>[];
      for (final action in ['send', 'receive', 'pay']) {
        final button = find.byKey(ValueKey('mobile_home_$action'));
        final label = tester.renderObject<RenderParagraph>(
          find.descendant(of: button, matching: find.byType(RichText)),
        );
        expect(label.didExceedMaxLines, isFalse, reason: action);
        expect(
          label.size.width,
          greaterThanOrEqualTo(
            label.getMaxIntrinsicWidth(double.infinity) - 0.01,
          ),
          reason: action,
        );
        rects.add(tester.getRect(button));
      }
      final [send, receive, pay] = rects;
      expect(send.left, 2 * AppSpacing.sm);
      expect(pay.right, closeTo(width - 2 * AppSpacing.sm, 0.01));
      if (stacked) {
        expect(receive.top, greaterThan(send.bottom));
        expect(pay.top, greaterThan(receive.bottom));
      } else {
        expect(receive.top, send.top);
        expect(pay.top, send.top);
        expect(pay.width, lessThan(send.width));
        expect(pay.width, lessThan(receive.width));
        if (width == 412 || (width == 360 && scale == 1)) {
          expect(receive.width, closeTo(send.width, 0.01));
          final payIcon = find.descendant(
            of: find.byKey(const ValueKey('mobile_home_pay')),
            matching: find.byType(AppIcon),
          );
          expect(
            tester.getTopLeft(payIcon).dx - pay.left,
            closeTo(AppSpacing.xs, 0.01),
          );
        } else {
          expect(receive.width, greaterThan(send.width));
        }
        expect(receive.left - send.right, closeTo(AppSpacing.xs, 0.01));
        expect(pay.left - receive.right, closeTo(AppSpacing.xs, 0.01));
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'Pay grows after Send and Receive have room, up to equal widths',
    (tester) async {
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        _app(_syncedState(orchardBalance: BigInt.from(100000000))),
      );
      await tester.pumpAndSettle();

      final receiveButton = find.byKey(const ValueKey('mobile_home_receive'));
      final receiveIcon = find.descendant(
        of: receiveButton,
        matching: find.byType(AppIcon),
      );
      double? previousPay;
      for (final width in [360.0, 393.0, 412.0, 432.0]) {
        await tester.binding.setSurfaceSize(Size(width, 852));
        await tester.pump();
        final send = tester.getRect(
          find.byKey(const ValueKey('mobile_home_send')),
        );
        final receive = tester.getRect(receiveButton);
        final pay = tester.getRect(
          find.byKey(const ValueKey('mobile_home_pay')),
        );
        expect(send.width, closeTo(receive.width, 0.01));
        if (previousPay != null) expect(pay.width, greaterThan(previousPay));
        previousPay = pay.width;
        if (width == 393 || width == 412) {
          expect(
            tester.getTopLeft(receiveIcon).dx - receive.left,
            closeTo(AppSpacing.xs + AppSpacing.xxs, 0.01),
          );
          expect(pay.width, lessThan(receive.width));
        }
        if (width == 432) expect(pay.width, closeTo(receive.width, 0.01));
      }
    },
  );

  testWidgets('balance actions fit on the first frame after narrowing', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 852));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _app(_syncedState(orchardBalance: BigInt.from(100000000))),
    );
    await tester.pumpAndSettle();

    for (final width in [335.0, 320.0]) {
      await tester.binding.setSurfaceSize(Size(width, 852));
      await tester.pump();
      for (final action in ['send', 'receive', 'pay']) {
        final button = find.byKey(ValueKey('mobile_home_$action'));
        final label = tester.renderObject<RenderParagraph>(
          find.descendant(of: button, matching: find.byType(RichText)),
        );
        expect(
          label.size.width,
          closeTo(label.getMaxIntrinsicWidth(double.infinity), 0.01),
          reason: action,
        );
        // Only Pay needs tighter padding on the first resize.
        expect(
          tester.widget<AppButton>(button).contentPadding?.left,
          action == 'pay' || width == 320 ? AppSpacing.xxs : AppSpacing.xs,
        );
      }
    }
  });

  testWidgets('matches the Figma balance card controls and action labels', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(_syncedState(orchardBalance: BigInt.from(14312000000))),
    );
    await tester.pump();
    await tester.pump();

    final privacyButtonRect = tester.getRect(
      find.byKey(const ValueKey('mobile_home_privacy_button')),
    );
    final privacyIcon = tester.widget<AppIcon>(
      find.descendant(
        of: find.byKey(const ValueKey('mobile_home_privacy_button')),
        matching: find.byType(AppIcon),
      ),
    );
    final sendRect = tester.getRect(
      find.byKey(const ValueKey('mobile_home_send')),
    );
    final receiveRect = tester.getRect(
      find.byKey(const ValueKey('mobile_home_receive')),
    );
    final payRect = tester.getRect(
      find.byKey(const ValueKey('mobile_home_pay')),
    );
    final payIcon = tester.widget<AppIcon>(
      find.descendant(
        of: find.byKey(const ValueKey('mobile_home_pay')),
        matching: find.byType(AppIcon),
      ),
    );
    final sendLabelStyle = _effectiveTextStyle(tester, find.text('Send'));
    final receiveLabelStyle = _effectiveTextStyle(tester, find.text('Receive'));
    final shieldedLabel = tester.widget<Text>(find.text('Shielded'));
    final fiatLabel = tester.widget<Text>(
      find.byKey(const ValueKey('mobile_home_balance_fiat_text')),
    );
    final balanceText = tester.widget<Text>(
      find.byKey(const ValueKey('mobile_home_shielded_balance')),
    );
    final balanceSpan = balanceText.textSpan! as TextSpan;
    final amountSpan = balanceSpan.children![0] as TextSpan;
    final tickerSpan = balanceSpan.children![1] as TextSpan;

    expect(privacyButtonRect.size, const Size(40, 40));
    expect(privacyIcon.size, 16);
    expect(payIcon.name, AppIcons.paid);
    expect(payIcon.size, 20);
    expect(find.bySemanticsLabel('Pay'), findsOneWidget);
    expect(payRect.top, moreOrLessEquals(sendRect.top, epsilon: 0.1));
    expect(payRect.bottom, moreOrLessEquals(sendRect.bottom, epsilon: 0.1));
    expect(payRect.height, 36);
    expect(payRect.width, closeTo(sendRect.width, 0.1));
    expect(receiveRect.width, closeTo(sendRect.width, 0.1));
    expect(receiveRect.left, greaterThan(sendRect.right));
    expect(payRect.left, greaterThan(receiveRect.right));
    expect(find.text('NEW'), findsNothing);
    expect(find.bySemanticsLabel('New: Pay in USDC'), findsNothing);
    expect(sendRect.height, 36);
    expect(sendLabelStyle.fontSize, AppTypography.labelLarge.fontSize);
    expect(sendLabelStyle.height, AppTypography.labelLarge.height);
    expect(sendLabelStyle.fontWeight, AppTypography.labelLarge.fontWeight);
    expect(
      sendLabelStyle.letterSpacing,
      AppTypography.labelLarge.letterSpacing,
    );
    expect(receiveLabelStyle.fontSize, AppTypography.labelLarge.fontSize);
    expect(receiveLabelStyle.height, AppTypography.labelLarge.height);
    expect(receiveLabelStyle.fontWeight, AppTypography.labelLarge.fontWeight);
    expect(
      receiveLabelStyle.letterSpacing,
      AppTypography.labelLarge.letterSpacing,
    );
    expect(shieldedLabel.style?.fontSize, 16);
    expect(shieldedLabel.style?.height, 17 / 16);
    expect(fiatLabel.style?.fontSize, 16);
    expect(amountSpan.style?.fontSize, 36);
    expect(amountSpan.style?.height, 1);
    expect(tickerSpan.style?.fontSize, 28);
    expect(tickerSpan.style?.height, 30 / 28);
  });

  testWidgets('a wallet with funds only in the vault offers Send', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        _syncedState().copyWith(
          quantumSafeSnapshot: QuantumSafeBalanceSnapshot(
            total: BigInt.from(480000000),
            spendable: BigInt.from(480000000),
            tipHeight: 0,
          ),
        ),
        quantumSafe: true,
      ),
    );
    await tester.pump();

    expect(find.byType(PostQuantumHomeRow), findsOneWidget);
    expect(find.text('Send'), findsOneWidget);
    expect(find.text('Receive your first ZEC'), findsNothing);
  });

  testWidgets('Send on a vault-only wallet opens the vault Send', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        _syncedState().copyWith(quantumSafeSnapshot: _vaultSnapshot),
        quantumSafe: true,
      ),
    );
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('mobile_home_send')));
    await tester.pumpAndSettle();
    expect(find.text('vault send route'), findsOneWidget);
  });

  testWidgets('Send with Shielded and vault funds opens the ordinary Send', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        _syncedState(
          orchardBalance: BigInt.from(100000000),
        ).copyWith(quantumSafeSnapshot: _vaultSnapshot),
        quantumSafe: true,
      ),
    );
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('mobile_home_send')));
    await tester.pumpAndSettle();
    expect(find.text('send route'), findsOneWidget);
  });

  testWidgets('zero balance offers the first-receive action', (tester) async {
    final feedback = recordHaptics(tester);
    await tester.pumpWidget(_app(_syncedState()));
    await tester.pump();

    expect(find.text('Receive your first ZEC'), findsOneWidget);
    expect(find.text('Send'), findsNothing);

    await tester.tap(find.text('Receive your first ZEC'));
    await tester.pumpAndSettle();
    expect(feedback, ['HapticFeedbackType.lightImpact']);
    await tester.tap(find.byKey(const ValueKey('receive_options_receive')));
    await tester.pumpAndSettle();
    expect(find.text('receive route'), findsOneWidget);
  });

  testWidgets('receive offers an address and gift card redemption', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(_syncedState(orchardBalance: BigInt.from(14312000000))),
    );
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('mobile_home_receive')));
    await tester.pumpAndSettle();
    expect(find.byType(ReceiveOptionsSheet), findsOneWidget);
    expect(find.text('Request ZEC'), findsNothing);
    final cards = {
      'receive_options_receive': (
        'Receive ZEC',
        'Share your address or QR code',
        AppIcons.qr,
      ),
      'receive_options_redeem_gift_card': (
        'Redeem gift card',
        'Add a card someone sent you',
        AppIcons.giftCard,
      ),
    };
    for (final MapEntry(key: key, value: (title, subtitle, icon))
        in cards.entries) {
      final card = tester.widget<MobileActionCard>(find.byKey(ValueKey(key)));
      expect((card.title, card.subtitle, card.icon), (title, subtitle, icon));
    }

    await tester.tap(find.byKey(const ValueKey('receive_options_receive')));
    await tester.pumpAndSettle();
    expect(find.byType(ReceiveOptionsSheet), findsNothing);
    final receiveRoute = find.text('receive route');
    expect(receiveRoute, findsOneWidget);
    Navigator.of(tester.element(receiveRoute)).pop();
    await tester.pumpAndSettle();

    // Redeem opens Gift Cards on the redeem page.
    await tester.tap(find.byKey(const ValueKey('mobile_home_receive')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('receive_options_redeem_gift_card')),
    );
    await tester.pumpAndSettle();
    expect(find.text('payment links route redeem=1'), findsOneWidget);
  });

  testWidgets('pay action opens exact-output pay route', (tester) async {
    final feedback = recordHaptics(tester);
    await tester.pumpWidget(
      _app(_syncedState(orchardBalance: BigInt.from(14312000000))),
    );
    await tester.pump();
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('mobile_home_pay')));
    await tester.pumpAndSettle();

    expect(find.text('pay route zecToExternal exactOutput'), findsOneWidget);
    expect(feedback, ['HapticFeedbackType.lightImpact']);
  });

  testWidgets('hides the pay entry when swap is disabled', (tester) async {
    await tester.pumpWidget(
      _app(
        _syncedState(orchardBalance: BigInt.from(14312000000)),
        swapEnabled: false,
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.byKey(const ValueKey('mobile_home_pay')), findsNothing);
    // Send/Receive remain.
    expect(find.byKey(const ValueKey('mobile_home_send')), findsOneWidget);
    expect(find.byKey(const ValueKey('mobile_home_receive')), findsOneWidget);
  });

  testWidgets('uses the mobile Rest illustration canvas for empty activity', (
    tester,
  ) async {
    // 402 wide leaves the 340px canvas room inside the 20px page margins and
    // the empty state's 8px insets; narrower screens scale it down.
    await tester.binding.setSurfaceSize(const Size(402, 1000));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    await tester.pumpWidget(_app(_syncedState()));
    await tester.pump();

    final canvasRect = tester.getRect(
      find.byKey(const ValueKey('mobile_home_rest_canvas')),
    );
    final imageRect = tester.getRect(
      find.byKey(const ValueKey('mobile_home_rest_image')),
    );

    expect(canvasRect.size, const Size(340, 220));
    expect(imageRect.size, const Size(246, 192));
    expect(imageRect.left - canvasRect.left, 47);
    expect(imageRect.top - canvasRect.top, 28);
  });

  testWidgets('privacy eye masks the balance', (tester) async {
    final impactTypes = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'HapticFeedback.vibrate') {
          impactTypes.add(call.arguments);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await tester.pumpWidget(
      _app(_syncedState(orchardBalance: BigInt.from(14312000000))),
    );
    await tester.pump();
    await tester.pump();

    expect(
      find.byWidgetPredicate(
        (widget) => widget is AppIcon && widget.name == AppIcons.eye,
      ),
      findsOneWidget,
    );

    await tester.tap(find.bySemanticsLabel('Hide balance'));
    await tester.pump();

    expect(
      find.textContaining(fixedPrivacyMask(), findRichText: true),
      findsAtLeastNWidgets(2),
    );
    expect(impactTypes, ['HapticFeedbackType.mediumImpact']);
    expect(
      find.byWidgetPredicate(
        (widget) => widget is AppIcon && widget.name == AppIcons.eyeClosed,
      ),
      findsOneWidget,
    );
    expect(find.textContaining('143.12', findRichText: true), findsNothing);
    expect(find.text(r'$10.02K'), findsNothing);
  });

  testWidgets('shows up to ten recent activity rows', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1400));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    await tester.pumpWidget(
      _app(
        _syncedState(orchardBalance: BigInt.from(100000000)).copyWith(
          recentTransactions: [for (var i = 0; i < 11; i++) _tx(i + 1)],
        ),
      ),
    );
    await tester.pump();

    for (var i = 0; i < 10; i++) {
      expect(
        find.byKey(ValueKey('mobile_home_activity_row_$i')),
        findsOneWidget,
      );
    }
    expect(
      find.byKey(const ValueKey('mobile_home_activity_row_10')),
      findsNothing,
    );
  });

  group('the private check notice speaks only for the rows Home shows', () {
    // Twelve receives, newest first; Home shows the newest ten.
    Future<void> pumpWith(
      WidgetTester tester,
      Set<int> waiting, {
      rust_sync.TransparentStopReason? stop,
    }) async {
      await tester.binding.setSurfaceSize(const Size(800, 1400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        _app(
          _syncedState(orchardBalance: BigInt.from(100000000)).copyWith(
            transparentAuthority: stop == null
                ? rust_sync.TransparentBalanceAuthority.current
                : rust_sync.TransparentBalanceAuthority.stopped,
            transparentStop: stop,
            recentTransactions: [
              for (var i = 1; i <= 12; i++)
                _tx(i, provisional: waiting.contains(i)),
            ],
          ),
          privateQueriesEnabled: true,
        ),
      );
      // The notice's loader keeps turning, so the screen never settles.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    testWidgets(
      'an incompatible server replaces checking with recovery guidance',
      (tester) async {
        await pumpWith(tester, {
          11,
          12,
        }, stop: rust_sync.TransparentStopReason.incompatibleServer);
        expect(find.text(testL10n.activityPrivateCheckNotice), findsNothing);
        expect(find.text(testL10n.activityRowCheckingPrivately), findsNothing);
        expect(
          find.text(testL10n.homeTransparentStopIncompatibleServer),
          findsOneWidget,
        );
        expect(find.text('Transparent: Recovery stopped'), findsOneWidget);
        final hint = tester.widget<AppTooltip>(
          find.byKey(const ValueKey('mobile_home_transparent_balance_hint')),
        );
        expect(hint.message, testL10n.homeTransparentStopIncompatibleServer);
      },
    );

    testWidgets('waiting rows below the cut show no notice', (tester) async {
      await pumpWith(tester, {1, 2});
      expect(find.text(testL10n.activityPrivateCheckNotice), findsNothing);
    });

    testWidgets('waiting rows Home shows share the notice', (tester) async {
      await pumpWith(tester, {11, 12});
      expect(find.text(testL10n.activityPrivateCheckNotice), findsOneWidget);
      expect(find.text(testL10n.activityRowCheckingPrivately), findsNothing);
    });
  });

  testWidgets('recent activity shows a submitted claim before wallet history', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(393, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final record = PaymentLinkReceivedRecord(
      claimSubmittedAt: DateTime.utc(2026, 8, 28),
      network: 'main',
      address: 'pending-card',
      amountZatoshi: BigInt.from(445000000),
      createdAt: DateTime.now(),
      artworkId: 'ruby',
      status: PaymentLinkReceivedStatus.receiving,
      claimLink: null,
      destinationAccountUuid: 'account-1',
      claimTxids: 'claim-txid',
      updatedAt: DateTime.now(),
    );
    await tester.pumpWidget(
      _app(
        _syncedState(
          orchardBalance: BigInt.from(100000000),
        ).copyWith(recentTransactions: []),
        giftCardActivityIndex: GiftCardActivityIndex.forAccount(
          accountUuid: 'account-1',
          createdRecords: [],
          receivedRecords: [record],
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Redeeming a card...'), findsOneWidget);
    expect(find.text('+4.45 ZEC'), findsOneWidget);
    expect(find.text('Redeemed a gift card'), findsNothing);
  });

  testWidgets(
    'recent activity keeps claim metadata when zero-time wallet history arrives',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(393, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final submittedAt = DateTime.utc(2026, 9, 7, 12, 16);
      final record = PaymentLinkReceivedRecord(
        network: 'main',
        address: 'home-continuity-card',
        amountZatoshi: BigInt.from(445000000),
        createdAt: submittedAt,
        artworkId: 'ruby',
        status: PaymentLinkReceivedStatus.receiving,
        claimLink: null,
        destinationAccountUuid: 'account-1',
        claimTxids: 'home-claim-txid',
        updatedAt: submittedAt.add(const Duration(minutes: 3)),
        claimSubmittedAt: submittedAt,
        claimDestinationPool: 'ironwood',
      );
      final index = GiftCardActivityIndex.forAccount(
        accountUuid: 'account-1',
        createdRecords: const [],
        receivedRecords: [record],
      );
      final syncNotifier = FakeSyncNotifier(
        _syncedState(
          orchardBalance: BigInt.from(100000000),
        ).copyWith(recentTransactions: [_tx(1)]),
      );
      rust_sync.TransactionInfo receive({required BigInt height}) {
        return rust_sync.TransactionInfo(
          txidHex: 'home-claim-txid',
          minedHeight: height,
          expiredUnmined: false,
          accountBalanceDelta: 445000000,
          fee: BigInt.zero,
          feeState: rust_sync.TransactionFeeState.notApplicable,
          detailsComplete: true,
          provisional: false,
          amountIncludesFee: false,
          blockTime: height == BigInt.zero
              ? BigInt.zero
              : BigInt.from(1800000100),
          isTransparent: false,
          txKind: height == BigInt.zero ? 'receiving' : 'received',
          displayAmount: BigInt.from(445000000),
          displayPool: 'ironwood',
          createdTime: BigInt.zero,
        );
      }

      Future<ActivityFeedRow> render(
        List<rust_sync.TransactionInfo> transactions,
      ) async {
        syncNotifier.setSyncState(
          _syncedState(orchardBalance: BigInt.from(100000000)).copyWith(
            recentTransactions: transactions.isEmpty
                ? [_tx(1)]
                : [_tx(1), ...transactions],
          ),
        );
        await tester.pump();
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 100));
          if (find
              .byKey(const ValueKey('gift-card:home-continuity-card'))
              .evaluate()
              .isNotEmpty) {
            break;
          }
        }
        final rows = tester
            .widgetList<ActivityFeedRow>(find.byType(ActivityFeedRow))
            .where((row) => row.row.amountText == '+4.45 ZEC')
            .toList();
        expect(rows, hasLength(1));
        final renderedRows = tester.widgetList<ActivityFeedRow>(
          find.byType(ActivityFeedRow),
        );
        final cardIndex = renderedRows.toList().indexWhere(
          (row) => row.row.stableId == 'gift-card:home-continuity-card',
        );
        final normalReceiveIndex = renderedRows.toList().indexWhere(
          (row) => row.row.stableId == 'tx:tx-1:received',
        );
        expect(cardIndex, greaterThan(normalReceiveIndex));
        return rows.single;
      }

      await tester.pumpWidget(
        _app(
          syncNotifier.initialState!,
          syncNotifier: syncNotifier,
          giftCardActivityIndex: index,
        ),
      );
      await tester.pump();
      final placeholder = await render(const []);
      final actualUnmined = await render([receive(height: BigInt.zero)]);
      final actualMined = await render([receive(height: BigInt.from(2000000))]);

      for (final row in [placeholder, actualUnmined, actualMined]) {
        expect(row.row.stableId, 'gift-card:home-continuity-card');
        expect(row.row.timestampText, isNot('--'));
        expect(row.row.subtitle, 'Checking status');
        expect(row.row.amountText, '+4.45 ZEC');
      }
      expect(actualUnmined.row.timestampText, placeholder.row.timestampText);
      expect(actualMined.row.timestampText, placeholder.row.timestampText);
    },
  );

  testWidgets('recent activity labels Gift Card transactions', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1400));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    await tester.pumpWidget(
      _app(
        _syncedState(orchardBalance: BigInt.from(100000000)).copyWith(
          recentTransactions: [
            _receivedZecTx(
              txidHex: 'gift-redeemed',
              zatoshi: BigInt.from(200000000),
            ),
            _sentZecTx(txidHex: 'gift-created'),
          ],
        ),
        giftCardActivityIndex: GiftCardActivityIndex(
          createdTxids: const {'gift-created'},
          redeemedTxids: const {'gift-redeemed'},
          createdMetadataByTxid: {
            'gift-created': GiftCardActivityMetadata(
              claimFeeReserveZatoshi: BigInt.from(10000),
              kind: GiftCardActivityKind.created,
              amountZatoshi: BigInt.from(50000000),
              artworkId: 'ruby',
              message: 'Happy birthday!',
            ),
          },
          redeemedMetadataByTxid: {
            'gift-redeemed': GiftCardActivityMetadata(
              kind: GiftCardActivityKind.redeemed,
              amountZatoshi: BigInt.from(30000000),
              artworkId: 'crystal',
              message: null,
            ),
          },
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 10));
      if (find.text('Creating a card...').evaluate().isNotEmpty) break;
    }

    expect(find.text('Creating a card...'), findsOneWidget);
    expect(find.text('Redeemed a gift card'), findsOneWidget);
    expect(find.text('Sent'), findsNothing);
    expect(find.text('Received'), findsNothing);
    // The card amount, not the funding total the transaction carries.
    expect(find.text('0.5 ZEC'), findsOneWidget);
    expect(find.text('+0.3 ZEC'), findsOneWidget);
    expect(find.text('0.1954 ZEC'), findsNothing);
    expect(find.text('+2 ZEC'), findsNothing);
  });

  testWidgets('recent activity absorbs a Pay deposit transaction duplicate', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 1400));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    const depositDisplayOrder =
        '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
    final depositWalletOrder = swapChainTxidToWalletTxidHex(
      depositDisplayOrder,
    )!;

    await tester.pumpWidget(
      _app(
        _syncedState(orchardBalance: BigInt.from(100000000)).copyWith(
          recentTransactions: [_sentZecTx(txidHex: depositWalletOrder)],
        ),
        swapEnabled: true,
        swapActivityStore: _FakeSwapActivityStore([
          _payActivityRecord(
            id: 'pay-home-dedupe',
            depositTxHash: depositDisplayOrder,
          ),
        ]),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('Payment in progress'), findsOneWidget);
    expect(find.text('100 USDC'), findsOneWidget);
    expect(find.text('Sending...'), findsNothing);
    expect(find.text('Sent'), findsNothing);
    expect(find.text('Transparent'), findsNothing);
  });

  testWidgets('home activity opens before receipt loading completes', (
    tester,
  ) async {
    final history = Completer<List<rust_sync.TransactionInfo>>();
    final tx = _tx(1);
    MobileTransactionStatusArgs? suppliedArgs;
    await tester.binding.setSurfaceSize(const Size(393, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _app(
        SyncState(
          accountUuid: 'account-1',
          hasAccountScopedData: true,
          percentage: 1,
          recentTransactions: [tx],
        ),
        showVoting: false,
        swapEnabled: false,
        receiptBuilder: (state) {
          suppliedArgs = state.extra as MobileTransactionStatusArgs;
          return MobileTransactionStatusScreen(
            args: suppliedArgs!,
            historyLoader: (_, _) => history.future,
            detailLoader: (_, _) async => null,
          );
        },
      ),
    );
    await tester.pumpAndSettle();
    WalletPathReadBlocker();
    await tester.tap(find.text('Received'));
    await tester.pump();
    await tester.pump();
    expect(find.byType(MobileTransactionStatusScreen), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(MobileTransactionStatusScreen),
        matching: find.text('Received ZEC'),
      ),
      findsOneWidget,
    );
    expect(history.isCompleted, isFalse);
    expect(suppliedArgs!.sourceAccountUuid, _accountState.activeAccountUuid);
    expect(suppliedArgs!.initialTransaction, same(tx));
    expect(suppliedArgs!.initialDetail, isNull);
  });

  testWidgets('recent activity keeps absorbed receive amount and tap-through', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 1400));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    const destinationDisplayOrder =
        'aabbccddeeff00112233445566778899aabbccddeeff00112233445566778899';
    final receiveWalletOrder = swapChainTxidToWalletTxidHex(
      destinationDisplayOrder,
    )!;

    await tester.pumpWidget(
      _app(
        _syncedState(orchardBalance: BigInt.from(100000000)).copyWith(
          recentTransactions: [
            _receivedZecTx(
              txidHex: receiveWalletOrder,
              zatoshi: BigInt.from(1213000000),
            ),
          ],
        ),
        swapEnabled: true,
        swapActivityStore: _FakeSwapActivityStore([
          _externalToZecActivityRecord(
            id: 'swap-home-receive',
            destinationChainTxHash: destinationDisplayOrder,
          ),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Swapped'), findsOneWidget);
    expect(find.text('Received ZEC'), findsOneWidget);
    expect(find.text('+12.13 ZEC'), findsOneWidget);
    expect(find.text('+4.12 ZEC'), findsNothing);
    expect(find.text('Received'), findsNothing);

    await tester.tap(find.text('Received ZEC'));
    await tester.pumpAndSettle();

    expect(find.text('activity tx route $receiveWalletOrder'), findsOneWidget);
  });

  testWidgets('recent activity folds a swap\'s returned ZEC into its row', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 1400));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    const depositDisplayOrder =
        '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
    const refundDisplayOrder =
        'fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210';
    final refundWalletOrder = swapChainTxidToWalletTxidHex(refundDisplayOrder)!;

    await tester.pumpWidget(
      _app(
        _syncedState(orchardBalance: BigInt.from(100000000)).copyWith(
          recentTransactions: [
            _receivedZecTx(
              txidHex: refundWalletOrder,
              zatoshi: BigInt.from(1990000),
            ),
          ],
        ),
        swapEnabled: true,
        swapActivityStore: _FakeSwapActivityStore([
          SwapIntentRecord(
            id: 'swap-home-unused',
            providerLabel: 'NEAR Intents',
            pairText: 'ZEC -> USDC',
            sellAmountText: '1.00 ZEC',
            receiveEstimateText: '70 USDC',
            status: SwapIntentStatus.complete,
            nextAction: 'Swap complete',
            direction: SwapDirection.zecToExternal,
            externalAsset: SwapAsset.usdc,
            depositAddress: 't1home-unused',
            depositTxHash: depositDisplayOrder,
            providerQuoteId: 'quote-swap-home-unused',
            originChainTxHashes: const [depositDisplayOrder],
            destinationChainTxHashes: const ['0xdelivery', refundDisplayOrder],
            providerRefundInfo: const SwapProviderRefundInfo(
              depositedAmountText: '1.02 ZEC',
              refundedAmountText: '0.0199 ZEC',
            ),
            accountUuid: 'account-1',
            createdAt: DateTime.utc(2026, 7, 20, 10),
            updatedAt: DateTime.utc(2026, 7, 20, 10),
            completedAt: DateTime.utc(2026, 7, 20, 10, 5),
          ),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    // The returned ZEC has no row of its own; the record shows it.
    expect(find.text('Swapped'), findsOneWidget);
    expect(find.text('1.00 ZEC'), findsOneWidget);
    expect(find.text('Unused ZEC'), findsNothing);
    expect(find.text('Received'), findsNothing);
  });

  testWidgets('recent activity leaves swaps out while swaps are off', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 1400));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    const destinationDisplayOrder =
        'aabbccddeeff00112233445566778899aabbccddeeff00112233445566778899';
    final store = _CountingSwapActivityStore([
      _externalToZecActivityRecord(
        id: 'swap-home-disabled',
        destinationChainTxHash: destinationDisplayOrder,
      ),
    ]);

    await tester.pumpWidget(
      _app(
        // A complete sync, so the ETA labels read their sources too.
        _syncedState(orchardBalance: BigInt.from(100000000)).copyWith(
          isSyncComplete: true,
          recentTransactions: [
            _receivedZecTx(
              txidHex: swapChainTxidToWalletTxidHex(destinationDisplayOrder)!,
              zatoshi: BigInt.from(1213000000),
            ),
          ],
        ),
        swapEnabled: false,
        swapActivityStore: store,
      ),
    );
    await tester.pumpAndSettle();

    // The payout reads as an ordinary receipt, as in Activity.
    expect(find.text('Swapped'), findsNothing);
    expect(find.text('Received ZEC'), findsNothing);
    expect(find.text('Received'), findsOneWidget);
    expect(store.loads, 0);
  });

  testWidgets('home checks payouts only for the swaps it shows', (
    tester,
  ) async {
    // One more private payout than Home shows, the oldest first.
    String txid(int i) => i.toRadixString(16).padLeft(64, '0');
    final checked = <String>{};
    await tester.pumpWidget(
      _app(
        _syncedState(orchardBalance: BigInt.from(100000000)),
        swapEnabled: true,
        swapActivityStore: _FakeSwapActivityStore([
          for (var i = 0; i < 11; i++)
            _externalToZecActivityRecord(
              id: 'swap-$i',
              destinationChainTxHash: txid(i),
            ).copyWith(
              privateAddress: true,
              createdAt: DateTime.utc(2026, 7, 20, i),
            ),
        ]),
        payoutRowsLoader: (_, txids) async {
          checked.addAll(txids);
          return const [];
        },
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text(testL10n.swapFindingPayout), findsNWidgets(10));
    expect(checked, hasLength(10));
    expect(checked, isNot(contains(swapChainTxidToWalletTxidHex(txid(0)))));
  });

  testWidgets('recent activity section uses its Home inset', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1400));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    await tester.pumpWidget(
      _app(
        _syncedState(
          orchardBalance: BigInt.from(100000000),
        ).copyWith(recentTransactions: [_tx(1)]),
      ),
    );
    await tester.pump();

    final sendRect = tester.getRect(
      find.byKey(const ValueKey('mobile_home_send')),
    );
    final payRect = tester.getRect(
      find.byKey(const ValueKey('mobile_home_pay')),
    );
    final rowRect = tester.getRect(
      find.byKey(const ValueKey('mobile_home_activity_row_0')),
    );
    final headerFinder = find.text('Recent activity');
    final seeAllFinder = find.text('See all');
    final headerRect = tester.getRect(headerFinder);
    final seeAllRect = tester.getRect(
      find.ancestor(
        of: seeAllFinder,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is ConstrainedBox && widget.constraints.minHeight == 24,
        ),
      ),
    );
    final headerText = tester.widget<Text>(headerFinder);
    final seeAllText = tester.widget<Text>(seeAllFinder);

    // Rows share the screen margin with the action buttons above.
    expect(rowRect.left, moreOrLessEquals(sendRect.left - 8, epsilon: 0.1));
    expect(rowRect.right, moreOrLessEquals(payRect.right + 8, epsilon: 0.1));
    expect(headerRect.left, rowRect.left);
    // 24px minimum target; the label's own line height may grow it.
    expect(seeAllRect.height, greaterThanOrEqualTo(24));
    // The rows' 16px line, as See all beside it.
    expect(headerText.style?.fontSize, AppTypography.labelLarge.fontSize);
    expect(headerText.style?.fontWeight, FontWeight.w600);
    expect(seeAllText.style?.fontSize, AppTypography.labelLarge.fontSize);
    expect(
      seeAllText.style?.color,
      AppThemeData.dark.colors.button.ghost.label,
    );
  });

  testWidgets('display progress ticks do not rebuild mobile Home content', (
    tester,
  ) async {
    final initial = _syncedState(
      orchardBalance: BigInt.from(100000000),
    ).copyWith(recentTransactions: [_tx(1)]);
    final notifier = FakeSyncNotifier(initial);

    await tester.pumpWidget(_app(initial, syncNotifier: notifier));
    await tester.pumpAndSettle();

    notifier.emit(
      initial.copyWith(
        isSyncing: true,
        percentage: 0.4,
        displayTargetPercentage: 0.5,
        displayTargetBlocks: 10,
      ),
    );
    await tester.pump();

    final balanceFinder = find.byKey(
      const ValueKey('mobile_home_shielded_balance'),
    );
    final activityFinder = find.byKey(
      const ValueKey('mobile_home_activity_row_0'),
    );
    final balanceBeforeTicks = tester.widget(balanceFinder);
    final activityBeforeTicks = tester.widget(activityFinder);

    await tester.pump(const Duration(milliseconds: 100));

    expect(tester.widget(balanceFinder), same(balanceBeforeTicks));
    expect(tester.widget(activityFinder), same(activityBeforeTicks));
  });
}
