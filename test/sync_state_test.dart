import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/storage/wallet_balance_cache.dart';
import 'package:zcash_wallet/src/features/migration/models/pool_crossing.dart';
import 'package:zcash_wallet/src/providers/sync_failure.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;

void main() {
  test(
    'PQ display cache survives restart and an incomplete balance without authority',
    () {
      final ordinary = _balance(
        orchard: BigInt.zero,
        ironwood: BigInt.zero,
        spendable: BigInt.zero,
        total: BigInt.zero,
      );
      final saved = CachedWalletBalance(
        ordinary,
        DateTime.utc(2026),
        quantumSafe: QuantumSafeBalanceSnapshot(
          total: BigInt.from(200),
          spendable: BigInt.from(150),
          tipHeight: 100,
        ),
      );
      final decoded = CachedWalletBalance.decode(saved.encode())!;
      final restored = SyncState(
        accountUuid: 'a',
        chainTipHeight: 101,
      ).withCachedBalance(decoded);
      expect(restored.displayQuantumSafeTotalBalance, BigInt.from(200));
      expect(restored.displayQuantumSafeBalance, BigInt.from(150));
      expect(restored.quantumSafeBalance, BigInt.zero);
      expect(restored.hasQuantumSafeBalanceData, isFalse);
      expect(restored.hasSettledSpendableBalance, isFalse);
      final incomplete = restored.withFetchedAccountData(
        balance: ordinary,
        syncComplete: false,
      );
      expect(incomplete.displayQuantumSafeTotalBalance, BigInt.from(200));
      expect(
        incomplete.scopedToAccount('b').displayQuantumSafeTotalBalance,
        isNull,
      );
      expect(
        QuantumSafeBalanceSnapshot.decode({
          'total': '1',
          'spendable': '2',
          'tipHeight': 100,
        }),
        isNull,
      );
    },
  );

  test(
    'older PQ read preserves display; a complete current zero replaces it',
    () {
      final current = SyncState(
        accountUuid: 'a',
        chainTipHeight: 101,
        quantumSafeSnapshot: QuantumSafeBalanceSnapshot(
          total: BigInt.from(200),
          spendable: BigInt.from(150),
          tipHeight: 100,
        ),
      );
      final stale = current.withFetchedAccountData(
        balance: _balance(
          orchard: BigInt.zero,
          ironwood: BigInt.zero,
          spendable: BigInt.zero,
          total: BigInt.zero,
          pqTotal: BigInt.zero,
          pqSpendable: BigInt.zero,
          tip: 99,
        ),
        syncComplete: false,
      );
      expect(stale.displayQuantumSafeTotalBalance, BigInt.from(200));
      expect(stale.displayQuantumSafeBalance, BigInt.from(150));
      expect(stale.hasQuantumSafeBalanceData, isFalse);
      final fresh = stale.withFetchedAccountData(
        balance: _balance(
          orchard: BigInt.zero,
          ironwood: BigInt.zero,
          spendable: BigInt.zero,
          total: BigInt.zero,
          pqTotal: BigInt.zero,
          pqSpendable: BigInt.zero,
          tip: 101,
        ),
        syncComplete: true,
      );
      expect(fresh.displayQuantumSafeTotalBalance, BigInt.zero);
      expect(fresh.displayQuantumSafeBalance, BigInt.zero);
      expect(fresh.hasQuantumSafeBalanceData, isTrue);
    },
  );

  test('pendingBalance is the explicit pending pool sum', () {
    final state = SyncState(
      transparentBalance: BigInt.from(100),
      saplingBalance: BigInt.from(20),
      orchardBalance: BigInt.from(30),
      ironwoodBalance: BigInt.from(40),
      transparentPendingBalance: BigInt.from(3),
      saplingPendingBalance: BigInt.from(4),
      orchardPendingBalance: BigInt.from(5),
      ironwoodPendingBalance: BigInt.from(6),
      spendableBalance: BigInt.from(50),
      totalBalance: BigInt.from(208),
    );

    expect(state.pendingBalance, BigInt.from(14));
  });

  test('shown balances leave Sapling out, live and restored', () {
    // What a build that still spent Sapling saved.
    final saved = _balance(
      sapling: BigInt.from(500),
      saplingPending: BigInt.from(50),
      orchard: BigInt.from(40),
      orchardLocked: BigInt.from(7),
      ironwood: BigInt.from(30),
      ironwoodLocked: BigInt.from(4),
      ironwoodPending: BigInt.from(3),
      spendable: BigInt.from(570),
      total: BigInt.from(634),
    );
    final restored = SyncState(accountUuid: 'account-a').withCachedBalance(
      CachedWalletBalance.decode(
        CachedWalletBalance(saved, DateTime.utc(2026)).encode(),
      )!,
    );
    expect(restored.displaySpendableBalance, BigInt.from(70));
    expect(restored.displayShieldedBalance, BigInt.from(84));
    expect(restored.displayIronwoodLockedBalance, BigInt.from(4));
    expect(restored.displayTotalBalance, BigInt.from(84));
    // Home still knows about them, so it does not ask for a first ZEC.
    expect(restored.hasBalanceData, isFalse);
    expect(PoolCrossing.holdsFunds(restored), isTrue);

    final live = SyncState(accountUuid: 'account-a').withFetchedAccountData(
      balance: saved,
      fetchedRecentTransactions: const [],
      canShieldTransparentBalance: false,
      shieldTransparentFee: BigInt.zero,
      shieldTransparentAmount: BigInt.zero,
      syncComplete: true,
    );
    expect(live.displayShieldedBalance, BigInt.from(84));
    expect(live.homeBalances.shielded, BigInt.from(84));
    expect(live.homeBalances.ironwood, BigInt.from(37));
    expect(live.ironwoodLockedBalance, BigInt.from(4));
    expect(live.saplingBalance, BigInt.from(500));
  });

  test('display spendable defaults to the authoritative balance', () {
    final state = SyncState(spendableBalance: BigInt.from(50));

    expect(state.displaySpendableBalance, BigInt.from(50));
    expect(
      state.displaySpendableFreshness,
      SpendableBalanceFreshness.authoritative,
    );
    expect(state.isUsingCompletedSpendableSnapshot, isFalse);
  });

  group('persisted balance snapshot', () {
    test(
      'a restart rechecks server compatibility without restoring authority',
      () {
        final saved = CachedWalletBalance(
          _balance(
            orchard: BigInt.zero,
            ironwood: BigInt.zero,
            spendable: BigInt.zero,
            total: BigInt.zero,
            stop: rust_sync.TransparentStopReason.incompatibleServer,
          ),
          DateTime.utc(2026),
        );
        final state = SyncState().withCachedBalance(
          CachedWalletBalance.decode(saved.encode())!,
        );
        expect(state.transparentStop, isNull);
        expect(
          state.transparentAuthority,
          rust_sync.TransparentBalanceAuthority.unavailable,
        );
        expect(state.transparentPrivate, isTrue);
      },
    );

    SyncState restoreSnapshot() {
      final saved = CachedWalletBalance(
        _balance(
          orchard: BigInt.from(40),
          ironwood: BigInt.from(30),
          orchardPending: BigInt.from(20),
          ironwoodPending: BigInt.from(10),
          spendable: BigInt.from(70),
          total: BigInt.from(100),
        ),
        DateTime.utc(2026),
      );
      return SyncState(
        accountUuid: 'account-a',
        isSyncing: true,
      ).withCachedBalance(CachedWalletBalance.decode(saved.encode())!);
    }

    test('keeps spendable, pending and holdings stable across live reads', () {
      final restored = restoreSnapshot();
      expect(restored.displaySpendableBalance, BigInt.from(70));
      expect(restored.displayOrchardPendingBalance, BigInt.from(20));
      expect(restored.displayIronwoodPendingBalance, BigInt.from(10));
      expect(restored.displayShieldedBalance, BigInt.from(100));
      expect(restored.hasBalanceData, isFalse);

      final firstRead = restored.withFetchedAccountData(
        balance: _balance(
          orchard: BigInt.zero,
          ironwood: BigInt.zero,
          orchardPending: BigInt.from(100),
          ironwoodPending: BigInt.from(20),
          spendable: BigInt.zero,
          total: BigInt.from(120),
        ),
        syncComplete: false,
      );
      expect(firstRead.hasBalanceData, isTrue);
      expect(firstRead.hasCachedBalance, isFalse);
      expect(firstRead.spendableBalance, BigInt.zero);
      expect(firstRead.pendingBalance, BigInt.from(120));
      expect(firstRead.totalBalance, BigInt.from(120));

      final secondRead = firstRead.withFetchedAccountData(
        balance: _balance(
          orchard: BigInt.from(60),
          ironwood: BigInt.from(20),
          orchardPending: BigInt.from(30),
          ironwoodPending: BigInt.from(10),
          spendable: BigInt.from(80),
          total: BigInt.from(120),
        ),
        syncComplete: false,
      );
      expect(secondRead.spendableBalance, BigInt.from(80));
      expect(secondRead.pendingBalance, BigInt.from(40));

      for (final state in [firstRead, secondRead]) {
        expect(state.displaySpendableBalance, BigInt.from(70));
        expect(state.displayOrchardBalance, BigInt.from(40));
        expect(state.displayIronwoodBalance, BigInt.from(30));
        expect(state.displayOrchardPendingBalance, BigInt.from(20));
        expect(state.displayIronwoodPendingBalance, BigInt.from(10));
        expect(state.displayShieldedBalance, BigInt.from(100));
        expect(state.displayTotalBalance, BigInt.from(100));
        expect(state.isUsingCompletedSpendableSnapshot, isTrue);
        expect(state.hasSettledSpendableBalance, isFalse);
      }

      // Completion may increase, decrease, or genuinely empty the balance.
      for (final amount in [0, 60, 120]) {
        final completed = secondRead.withFetchedAccountData(
          balance: _balance(
            orchard: BigInt.from(amount),
            ironwood: BigInt.zero,
            spendable: BigInt.from(amount),
            total: BigInt.from(amount),
          ),
          syncComplete: true,
        );
        expect(completed.displaySpendableBalance, BigInt.from(amount));
        expect(completed.displayOrchardBalance, BigInt.from(amount));
        expect(completed.displayIronwoodBalance, BigInt.zero);
        expect(completed.displayOrchardPendingBalance, BigInt.zero);
        expect(completed.displayIronwoodPendingBalance, BigInt.zero);
        expect(completed.displayShieldedBalance, BigInt.from(amount));
        expect(completed.displayTotalBalance, BigInt.from(amount));
        expect(completed.isUsingCompletedSpendableSnapshot, isFalse);
      }
    });

    test('completion without a valid balance keeps the snapshot protected', () {
      final restored = restoreSnapshot();
      final afterLiveRead = restored.withFetchedAccountData(
        balance: _balance(
          orchard: BigInt.zero,
          ironwood: BigInt.zero,
          spendable: BigInt.zero,
          total: BigInt.zero,
        ),
        syncComplete: false,
      );
      for (final previous in [restored, afterLiveRead]) {
        final completed = previous.withFetchedAccountData(syncComplete: true);
        expect(completed.displaySpendableBalance, BigInt.from(70));
        expect(completed.displayOrchardPendingBalance, BigInt.from(20));
        expect(completed.displayIronwoodPendingBalance, BigInt.from(10));
        expect(completed.displayTotalBalance, BigInt.from(100));
        expect(completed.isUsingCompletedSpendableSnapshot, isTrue);
      }
    });

    test(
      'an initial scan without a snapshot still publishes live balances',
      () {
        final scanning = SyncState(isSyncing: true).withFetchedAccountData(
          balance: _balance(
            orchard: BigInt.from(25),
            ironwood: BigInt.zero,
            orchardPending: BigInt.from(5),
            spendable: BigInt.from(25),
            total: BigInt.from(30),
          ),
          syncComplete: false,
        );
        expect(scanning.displaySpendableBalance, BigInt.from(25));
        expect(scanning.displayOrchardPendingBalance, BigInt.from(5));
        expect(scanning.displayTotalBalance, BigInt.from(30));
        expect(scanning.isUsingCompletedSpendableSnapshot, isFalse);
      },
    );
  });

  test('only a completed account snapshot is eligible for preservation', () {
    final completed = SyncState(
      hasBalanceData: true,
      isSyncComplete: true,
      percentage: 1.0,
      scannedHeight: 100,
      chainTipHeight: 100,
      spendableBalance: BigInt.from(50),
    );

    expect(SyncState.shouldPreserveCompletedSpendable(completed), isTrue);
    expect(
      SyncState.shouldPreserveCompletedSpendable(
        completed.copyWith(isSyncComplete: false),
      ),
      isFalse,
    );
    expect(
      SyncState.shouldPreserveCompletedSpendable(
        completed.copyWith(scannedHeight: 99),
      ),
      isFalse,
    );
    expect(
      SyncState.shouldPreserveCompletedSpendable(
        completed.copyWith(hasBalanceData: false),
      ),
      isFalse,
    );
    expect(
      SyncState.shouldPreserveCompletedSpendable(
        completed.copyWith(
          scannedHeight: 99,
          displaySpendableFreshness:
              SpendableBalanceFreshness.lastCompletedSync,
        ),
      ),
      isTrue,
    );
    expect(
      SyncState.shouldPreserveCompletedSpendable(
        completed.copyWith(
          spendableBalance: BigInt.zero,
          displaySpendableBalance: BigInt.from(50),
          displaySpendableFreshness:
              SpendableBalanceFreshness.lastCompletedSync,
        ),
      ),
      isTrue,
    );
  });

  test('polling restarts until explicit sync completion is recorded', () {
    final finalizing = SyncState(
      isSyncComplete: false,
      percentage: 1.0,
      scannedHeight: 100,
      chainTipHeight: 100,
    );

    expect(shouldStartSyncForPolledTip(finalizing, 100), isTrue);
    expect(
      shouldStartSyncForPolledTip(
        finalizing.copyWith(isSyncComplete: true),
        100,
      ),
      isFalse,
    );
    expect(
      shouldStartSyncForPolledTip(
        finalizing.copyWith(isSyncComplete: true),
        101,
      ),
      isTrue,
    );
  });

  test('sync failure preserves the completed spendable snapshot', () {
    final syncing = SyncState(
      spendableBalance: BigInt.zero,
      displaySpendableBalance: BigInt.from(50),
      displaySpendableFreshness: SpendableBalanceFreshness.lastCompletedSync,
    );

    final preserved = SyncState.preserveSpendableDisplay(syncing);

    expect(preserved.balance, BigInt.from(50));
    expect(preserved.freshness, SpendableBalanceFreshness.lastCompletedSync);
  });

  test('stopping sync does not release the completed spendable snapshot', () {
    final syncing = SyncState(
      isSyncing: true,
      spendableBalance: BigInt.zero,
      displaySpendableBalance: BigInt.from(50),
      displaySpendableFreshness: SpendableBalanceFreshness.lastCompletedSync,
    );

    final stopped = syncing.withSyncActivityStopped();

    expect(stopped.spendableBalance, BigInt.zero);
    expect(stopped.displaySpendableBalance, BigInt.from(50));
    expect(
      stopped.displaySpendableFreshness,
      SpendableBalanceFreshness.lastCompletedSync,
    );
  });

  test('stale account refresh keeps newer progress metadata', () {
    final tx = _tx('f' * 64);
    final current = SyncState(
      accountUuid: 'account-a',
      hasAccountScopedData: true,
      isSyncing: true,
      percentage: 0.75,
      scannedHeight: 75,
      chainTipHeight: 100,
      spendableBalance: BigInt.zero,
      displaySpendableBalance: BigInt.from(50),
      displaySpendableFreshness: SpendableBalanceFreshness.lastCompletedSync,
    );
    final balance = rust_sync.WalletBalance(
      availability: rust_sync.WalletBalanceAvailability.available,
      transparentAuthority: rust_sync.TransparentBalanceAuthority.current,
      transparentPrivate: false,
      transparent: BigInt.from(1),
      sapling: BigInt.from(2),
      orchard: BigInt.from(3),
      ironwood: BigInt.zero,
      transparentLocked: BigInt.zero,
      saplingLocked: BigInt.zero,
      orchardLocked: BigInt.from(10),
      ironwoodLocked: BigInt.zero,
      transparentPending: BigInt.from(4),
      saplingPending: BigInt.from(5),
      orchardPending: BigInt.from(6),
      ironwoodPending: BigInt.zero,
      changePendingConfirmation: BigInt.from(7),
      pendingSpendable: const [],
      pendingSpendableTipHeight: 0,
      valuePendingSpendability: BigInt.from(8),
      uneconomicValue: BigInt.from(9),
      spendable: BigInt.from(5),
      locked: BigInt.from(10),
      total: BigInt.from(31),
    );

    final merged = current.withFetchedAccountData(
      balance: balance,
      fetchedRecentTransactions: [tx],
      canShieldTransparentBalance: true,
      shieldTransparentFee: BigInt.one,
      shieldTransparentAmount: BigInt.one,
      syncComplete: false,
    );

    expect(merged.percentage, 0.75);
    expect(merged.scannedHeight, 75);
    expect(merged.chainTipHeight, 100);
    expect(merged.spendableBalance, BigInt.from(5));
    expect(merged.orchardLockedBalance, BigInt.from(10));
    expect(merged.displayOrchardLockedBalance, BigInt.zero);
    expect(merged.displaySpendableBalance, BigInt.from(50));
    expect(merged.displayIronwoodBalance, BigInt.zero);
    expect(
      merged.displaySpendableFreshness,
      SpendableBalanceFreshness.lastCompletedSync,
    );
    expect(merged.recentTransactions, [tx]);
    expect(merged.canShieldTransparentBalance, isTrue);
  });

  test('incremental migration sync preserves pool and holdings displays', () {
    final current = SyncState(
      accountUuid: 'account-a',
      hasAccountScopedData: true,
      isSyncing: true,
      spendableBalance: BigInt.zero,
      displaySpendableBalance: BigInt.from(90),
      ironwoodBalance: BigInt.zero,
      displayIronwoodBalance: BigInt.from(40),
      ironwoodPendingBalance: BigInt.zero,
      displayIronwoodPendingBalance: BigInt.from(5),
      ironwoodLockedBalance: BigInt.zero,
      displayIronwoodLockedBalance: BigInt.from(2),
      orchardBalance: BigInt.zero,
      displayOrchardBalance: BigInt.from(45),
      orchardPendingBalance: BigInt.zero,
      displayOrchardPendingBalance: BigInt.from(5),
      orchardLockedBalance: BigInt.zero,
      displayOrchardLockedBalance: BigInt.from(5),
      totalBalance: BigInt.zero,
      displayTotalBalance: BigInt.from(102),
      displayShieldedBalance: BigInt.from(102),
      displaySpendableFreshness: SpendableBalanceFreshness.lastCompletedSync,
    );
    final transientZero = _balance(
      orchard: BigInt.zero,
      ironwood: BigInt.zero,
      spendable: BigInt.zero,
      total: BigInt.zero,
    );

    final syncing = current.withFetchedAccountData(
      balance: transientZero,
      syncComplete: false,
    );
    final completed = syncing.withFetchedAccountData(
      balance: _balance(
        orchard: BigInt.from(3),
        orchardLocked: BigInt.from(7),
        ironwood: BigInt.from(42),
        ironwoodLocked: BigInt.from(6),
        spendable: BigInt.from(45),
        total: BigInt.from(58),
      ),
      syncComplete: true,
    );

    expect(syncing.ironwoodBalance, BigInt.zero);
    expect(syncing.displayIronwoodBalance, BigInt.from(40));
    expect(syncing.displayIronwoodPendingBalance, BigInt.from(5));
    expect(syncing.displayIronwoodLockedBalance, BigInt.from(2));
    expect(syncing.displayOrchardBalance, BigInt.from(45));
    expect(syncing.displayOrchardPendingBalance, BigInt.from(5));
    expect(syncing.displayOrchardLockedBalance, BigInt.from(5));
    expect(syncing.displayOrchardHoldingsBalance, BigInt.from(55));
    expect(syncing.displaySpendableBalance, BigInt.from(90));
    expect(syncing.displayShieldedBalance, BigInt.from(102));
    expect(syncing.displayTotalBalance, BigInt.from(102));
    expect(
      syncing.displaySpendableFreshness,
      SpendableBalanceFreshness.lastCompletedSync,
    );

    expect(completed.displayIronwoodBalance, BigInt.from(42));
    expect(completed.displayIronwoodPendingBalance, BigInt.zero);
    expect(completed.displayIronwoodLockedBalance, BigInt.from(6));
    expect(completed.displayOrchardBalance, BigInt.from(3));
    expect(completed.displayOrchardPendingBalance, BigInt.zero);
    expect(completed.displayOrchardLockedBalance, BigInt.from(7));
    expect(completed.displayOrchardHoldingsBalance, BigInt.from(10));
    expect(completed.displaySpendableBalance, BigInt.from(45));
    expect(completed.displayShieldedBalance, BigInt.from(58));
    expect(completed.displayTotalBalance, BigInt.from(58));
    expect(
      completed.displaySpendableFreshness,
      SpendableBalanceFreshness.authoritative,
    );
  });

  test('fetched Ironwood-only balance feeds the spendable display', () {
    final balance = rust_sync.WalletBalance(
      availability: rust_sync.WalletBalanceAvailability.available,
      transparentAuthority: rust_sync.TransparentBalanceAuthority.current,
      transparentPrivate: false,
      transparent: BigInt.zero,
      sapling: BigInt.zero,
      orchard: BigInt.zero,
      ironwood: BigInt.from(100),
      transparentLocked: BigInt.zero,
      saplingLocked: BigInt.zero,
      orchardLocked: BigInt.zero,
      ironwoodLocked: BigInt.zero,
      transparentPending: BigInt.zero,
      saplingPending: BigInt.zero,
      orchardPending: BigInt.zero,
      ironwoodPending: BigInt.zero,
      changePendingConfirmation: BigInt.zero,
      pendingSpendable: const [],
      pendingSpendableTipHeight: 0,
      valuePendingSpendability: BigInt.zero,
      uneconomicValue: BigInt.zero,
      spendable: BigInt.from(100),
      locked: BigInt.zero,
      total: BigInt.from(100),
    );

    final merged = SyncState().withFetchedAccountData(
      balance: balance,
      syncComplete: true,
    );

    expect(merged.orchardBalance, BigInt.zero);
    expect(merged.ironwoodBalance, BigInt.from(100));
    expect(merged.spendableBalance, BigInt.from(100));
    expect(merged.displaySpendableBalance, BigInt.from(100));
    expect(
      merged.displaySpendableFreshness,
      SpendableBalanceFreshness.authoritative,
    );
  });

  test('incremental sync keeps the last completed spendable display', () {
    final previous = SyncState(
      spendableBalance: BigInt.zero,
      displaySpendableBalance: BigInt.from(50),
      displaySpendableFreshness: SpendableBalanceFreshness.lastCompletedSync,
      orchardPendingBalance: BigInt.from(1000),
    );

    final resolved = SyncState.resolveSpendableDisplay(
      previous: previous,
      authoritativeSpendable: BigInt.zero,
      hasAuthoritativeBalance: true,
      syncComplete: false,
    );

    expect(resolved.balance, BigInt.from(50));
    expect(resolved.freshness, SpendableBalanceFreshness.lastCompletedSync);
  });

  test('completed sync replaces the snapshot with the Rust balance', () {
    final previous = SyncState(
      spendableBalance: BigInt.zero,
      displaySpendableBalance: BigInt.from(50),
      displaySpendableFreshness: SpendableBalanceFreshness.lastCompletedSync,
    );

    final spent = SyncState.resolveSpendableDisplay(
      previous: previous,
      authoritativeSpendable: BigInt.zero,
      hasAuthoritativeBalance: true,
      syncComplete: true,
    );
    final unchanged = SyncState.resolveSpendableDisplay(
      previous: previous,
      authoritativeSpendable: BigInt.from(50),
      hasAuthoritativeBalance: true,
      syncComplete: true,
    );

    expect(spent.balance, BigInt.zero);
    expect(spent.freshness, SpendableBalanceFreshness.authoritative);
    expect(unchanged.balance, BigInt.from(50));
    expect(unchanged.freshness, SpendableBalanceFreshness.authoritative);
  });

  test('failed completion read retains the last verified display', () {
    final previous = SyncState(
      spendableBalance: BigInt.zero,
      displaySpendableBalance: BigInt.from(50),
      displaySpendableFreshness: SpendableBalanceFreshness.lastCompletedSync,
    );

    final resolved = SyncState.resolveSpendableDisplay(
      previous: previous,
      authoritativeSpendable: BigInt.zero,
      hasAuthoritativeBalance: false,
      syncComplete: true,
    );

    expect(resolved.balance, BigInt.from(50));
    expect(resolved.freshness, SpendableBalanceFreshness.lastCompletedSync);
  });

  test('post-send refresh releases snapshot after an available read', () {
    final previous = SyncState(
      spendableBalance: BigInt.zero,
      displaySpendableBalance: BigInt.from(50),
      displaySpendableFreshness: SpendableBalanceFreshness.lastCompletedSync,
    );

    final resolved = SyncState.resolveSpendableDisplay(
      previous: previous,
      authoritativeSpendable: BigInt.from(20),
      hasAuthoritativeBalance: true,
      syncComplete: false,
      releaseSnapshotOnAuthoritativeBalance: true,
    );

    expect(resolved.balance, BigInt.from(20));
    expect(resolved.freshness, SpendableBalanceFreshness.authoritative);
  });

  test('post-send unavailable read keeps the completed snapshot', () {
    final previous = SyncState(
      spendableBalance: BigInt.zero,
      displaySpendableBalance: BigInt.from(50),
      displaySpendableFreshness: SpendableBalanceFreshness.lastCompletedSync,
    );

    final resolved = SyncState.resolveSpendableDisplay(
      previous: previous,
      authoritativeSpendable: BigInt.zero,
      hasAuthoritativeBalance: false,
      syncComplete: false,
      releaseSnapshotOnAuthoritativeBalance: true,
    );

    expect(resolved.balance, BigInt.from(50));
    expect(resolved.freshness, SpendableBalanceFreshness.lastCompletedSync);
  });

  test(
    'account switch clears a restored snapshot when balance is unavailable',
    () {
      final restored = SyncState(
        displaySpendableBalance: BigInt.from(50),
        displaySpendableFreshness: SpendableBalanceFreshness.lastCompletedSync,
      );

      expect(
        SyncState.shouldClearUnavailableRestoredSnapshot(
          previous: restored,
          hasAuthoritativeBalance: false,
          clearRestoredSnapshotIfUnavailable: true,
        ),
        isTrue,
      );
      expect(
        SyncState.shouldClearUnavailableRestoredSnapshot(
          previous: restored,
          hasAuthoritativeBalance: false,
          clearRestoredSnapshotIfUnavailable: false,
        ),
        isFalse,
      );
      expect(
        SyncState.shouldClearUnavailableRestoredSnapshot(
          previous: restored,
          hasAuthoritativeBalance: true,
          clearRestoredSnapshotIfUnavailable: true,
        ),
        isFalse,
      );
    },
  );

  test('display target defaults to actual percentage', () {
    final state = SyncState(percentage: 0.25);

    expect(state.displayTargetPercentage, 0.25);
    expect(state.displayTargetBlocks, 0);
  });

  test('copyWith can update display target independently', () {
    final state = SyncState(percentage: 0.25);
    final next = state.copyWith(
      displayTargetPercentage: 0.40,
      displayTargetBlocks: 150,
    );

    expect(next.percentage, 0.25);
    expect(next.displayTargetPercentage, 0.40);
    expect(next.displayTargetBlocks, 150);
  });

  test('scopedToAccount preserves data for the owning account', () {
    final tx = _tx('a' * 64);
    final state = SyncState(
      accountUuid: 'account-a',
      hasAccountScopedData: true,
      percentage: 0.75,
      scannedHeight: 10,
      chainTipHeight: 20,
      totalBalance: BigInt.from(123),
      spendableBalance: BigInt.from(100),
      recentTransactions: [tx],
    );

    final scoped = state.scopedToAccount('account-a');

    expect(scoped.accountUuid, 'account-a');
    expect(scoped.hasDataForAccount('account-a'), isTrue);
    expect(scoped.hasBalanceData, isTrue);
    expect(scoped.hasRecentTransactionsData, isTrue);
    expect(scoped.totalBalance, BigInt.from(123));
    expect(scoped.spendableBalance, BigInt.from(100));
    expect(scoped.displaySpendableBalance, BigInt.from(100));
    expect(scoped.recentTransactions, [tx]);
    expect(scoped.percentage, 0.75);
  });

  test('scopedToAccount clears account data for a different account', () {
    final state = SyncState(
      accountUuid: 'account-a',
      hasAccountScopedData: true,
      isSyncing: true,
      percentage: 0.75,
      displayTargetPercentage: 0.80,
      displayTargetBlocks: 120,
      scannedHeight: 10,
      chainTipHeight: 20,
      totalBalance: BigInt.from(123),
      spendableBalance: BigInt.from(100),
      recentTransactions: [_tx('a' * 64)],
    );

    final scoped = state.scopedToAccount('account-b');

    expect(scoped.accountUuid, 'account-b');
    expect(scoped.belongsToAccount('account-b'), isTrue);
    expect(scoped.hasDataForAccount('account-b'), isFalse);
    expect(scoped.totalBalance, BigInt.zero);
    expect(scoped.spendableBalance, BigInt.zero);
    expect(scoped.displaySpendableBalance, BigInt.zero);
    expect(scoped.recentTransactions, isEmpty);
    expect(scoped.isSyncing, isTrue);
    expect(scoped.percentage, 0.75);
    expect(scoped.displayTargetPercentage, 0.80);
    expect(scoped.displayTargetBlocks, 120);
    expect(scoped.scannedHeight, 10);
    expect(scoped.chainTipHeight, 20);
  });

  test('restoring an account clears a recovered wallet-wide failure', () {
    final failure = classifySyncFailure(StateError('sync failed'));
    final cached = SyncState(failure: failure, error: failure.rawMessage);

    final restored = cached.withGlobalSyncFieldsFrom(SyncState());

    expect(restored.failure, isNull);
    expect(restored.error, isNull);
  });

  test('cleared account state is scoped but not renderable account data', () {
    final state = SyncState(
      accountUuid: 'account-a',
      hasAccountScopedData: true,
      totalBalance: BigInt.from(123),
      recentTransactions: [_tx('a' * 64)],
    );

    final cleared = state.withoutAccountScopedData(accountUuid: 'account-b');

    expect(cleared.belongsToAccount('account-b'), isTrue);
    expect(cleared.hasDataForAccount('account-b'), isFalse);
    expect(cleared.hasBalanceData, isFalse);
    expect(cleared.hasRecentTransactionsData, isFalse);
    expect(cleared.totalBalance, BigInt.zero);
    expect(cleared.recentTransactions, isEmpty);
  });

  test('partial account state preserves loaded pieces without rendering', () {
    final state = SyncState(
      accountUuid: 'account-a',
      hasBalanceData: true,
      totalBalance: BigInt.from(123),
    );

    expect(state.belongsToAccount('account-a'), isTrue);
    expect(state.hasDataForAccount('account-a'), isFalse);
    expect(state.hasBalanceData, isTrue);
    expect(state.hasRecentTransactionsData, isFalse);
    expect(state.totalBalance, BigInt.from(123));

    final completed = state.copyWith(
      hasRecentTransactionsData: true,
      recentTransactions: [_tx('b' * 64)],
    );

    expect(completed.hasDataForAccount('account-a'), isTrue);
    expect(completed.totalBalance, BigInt.from(123));
    expect(completed.recentTransactions, hasLength(1));
  });

  // The single spelling of the VZR-42 rule: "this balance may end a check as
  // not enough". Each clause is pinned on its own, because dropping any one of
  // them leaves both Dart lanes green while a shortfall gets announced against
  // a balance nobody read or a stale snapshot.
  group('hasSettledSpendableBalance', () {
    SyncState settled() => SyncState(
      accountUuid: 'account-a',
      hasAccountScopedData: true,
      hasBalanceData: true,
      isSyncComplete: true,
      percentage: 1.0,
      scannedHeight: 100,
      chainTipHeight: 100,
      spendableBalance: BigInt.from(50),
    );

    test('settled, at the tip, with a balance read', () {
      expect(settled().hasSettledSpendableBalance, isTrue);
    });

    test('a balance that was never fetched is not an answer', () {
      // The wallet-wide sync fields survive `withoutAccountScopedData`, so
      // without this clause a state carrying no balance for the account still
      // reports `isSyncedToTip` with a zero spendable — the VZR-42 shape.
      expect(
        settled().copyWith(hasBalanceData: false).hasSettledSpendableBalance,
        isFalse,
      );
    });

    test('a last-completed-sync snapshot is not an answer either', () {
      expect(
        settled()
            .copyWith(
              displaySpendableFreshness:
                  SpendableBalanceFreshness.lastCompletedSync,
            )
            .hasSettledSpendableBalance,
        isFalse,
      );
    });

    test('mid-scan is not settled', () {
      expect(
        settled().copyWith(scannedHeight: 99).hasSettledSpendableBalance,
        isFalse,
      );
      expect(
        settled().copyWith(isSyncing: true).hasSettledSpendableBalance,
        isFalse,
      );
      expect(
        settled().copyWith(isSyncComplete: false).hasSettledSpendableBalance,
        isFalse,
      );
    });
  });

  group('spendableIsSettledForAccount', () {
    SyncState settledForA() => SyncState(
      accountUuid: 'account-a',
      hasAccountScopedData: true,
      hasBalanceData: true,
      isSyncComplete: true,
      percentage: 1.0,
      scannedHeight: 100,
      chainTipHeight: 100,
      spendableBalance: BigInt.from(50),
    );

    test('answers for the account that owns the balance', () {
      expect(spendableIsSettledForAccount(settledForA(), 'account-a'), isTrue);
    });

    test('scopes first, so it never answers with another balance', () {
      // Without the `scopedToAccount` step the wallet-wide sync fields would
      // read as settled while the balance on the state belongs to account A.
      expect(spendableIsSettledForAccount(settledForA(), 'account-b'), isFalse);
    });

    test('no state and no account are both unsettled', () {
      expect(spendableIsSettledForAccount(null, 'account-a'), isFalse);
      expect(spendableIsSettledForAccount(settledForA(), null), isFalse);
    });
  });
}

rust_sync.WalletBalance _balance({
  BigInt? sapling,
  BigInt? saplingPending,
  required BigInt orchard,
  BigInt? orchardLocked,
  required BigInt ironwood,
  BigInt? ironwoodLocked,
  BigInt? orchardPending,
  BigInt? ironwoodPending,
  required BigInt spendable,
  required BigInt total,
  BigInt? pqTotal,
  BigInt? pqSpendable,
  rust_sync.TransparentStopReason? stop,
  int tip = 0,
}) {
  return rust_sync.WalletBalance(
    availability: rust_sync.WalletBalanceAvailability.available,
    transparentAuthority: stop == null
        ? rust_sync.TransparentBalanceAuthority.current
        : rust_sync.TransparentBalanceAuthority.stopped,
    transparentStop: stop,
    transparentPrivate: stop != null,
    transparent: BigInt.zero,
    sapling: sapling ?? BigInt.zero,
    orchard: orchard,
    ironwood: ironwood,
    transparentLocked: BigInt.zero,
    saplingLocked: BigInt.zero,
    orchardLocked: orchardLocked ?? BigInt.zero,
    ironwoodLocked: ironwoodLocked ?? BigInt.zero,
    transparentPending: BigInt.zero,
    saplingPending: saplingPending ?? BigInt.zero,
    orchardPending: orchardPending ?? BigInt.zero,
    ironwoodPending: ironwoodPending ?? BigInt.zero,
    changePendingConfirmation: BigInt.zero,
    pendingSpendable: const [],
    pendingSpendableTipHeight: tip,
    quantumSafeTotal: pqTotal,
    quantumSafeSpendable: pqSpendable,
    valuePendingSpendability: BigInt.zero,
    uneconomicValue: BigInt.zero,
    spendable: spendable,
    locked: BigInt.zero,
    total: total,
  );
}

rust_sync.TransactionInfo _tx(String txidHex) {
  return rust_sync.TransactionInfo(
    txidHex: txidHex,
    minedHeight: BigInt.one,
    expiredUnmined: false,
    accountBalanceDelta: 0,
    fee: BigInt.zero,
    feeState: rust_sync.TransactionFeeState.notApplicable,
    detailsComplete: true,
    provisional: false,
    amountIncludesFee: false,
    blockTime: BigInt.from(1800000000),
    isTransparent: false,
    txKind: 'received',
    displayAmount: BigInt.one,
    displayPool: 'shielded',
    createdTime: BigInt.from(1800000000),
  );
}
