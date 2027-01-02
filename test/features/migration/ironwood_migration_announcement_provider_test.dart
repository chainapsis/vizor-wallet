import 'dart:async';

import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    as frb;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/features/migration/providers/ironwood_migration_announcement_provider.dart';
import 'package:zcash_wallet/src/features/migration/screens/ironwood_migration_flow_screen.dart';
import 'package:zcash_wallet/src/features/migration/models/pool_crossing.dart';
import 'package:zcash_wallet/src/features/migration/services/pool_migration_service.dart';
import 'package:zcash_wallet/src/rust/api/pool_migration.dart' as rust_pool;
import 'package:zcash_wallet/src/features/migration/providers/optional_orchard_migration_provider.dart';
import 'package:zcash_wallet/src/core/zcash/block_spacing.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/block_spacing_provider.dart';
import 'package:zcash_wallet/src/providers/chain_upgrade_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;
import 'package:zcash_wallet/src/rust/api/wallet.dart' as rust_wallet;

import '../../support/test_l10n.dart';
import '../../fakes/fake_sync_notifier.dart';

const _accountUuid = '550e8400-e29b-41d4-a716-446655440000';
const _dbPath = '/tmp/ironwood-announcement-test-wallet.db';
const _endpoint = RpcEndpointConfig(
  networkName: 'main',
  lightwalletdUrl: 'https://zec.example:443',
  presetId: kCustomRpcEndpointPresetId,
);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  for (final (state, spendable, pending) in [
    ('pending', 0, 30_000_000),
    ('spendable', 30_000_000, 0),
    ('spent', 0, 0),
  ]) {
    test(
      'a final Immediate batch is optional when Ironwood is $state',
      () async {
        final container = _container(
          migrationPhase: kIronwoodMigrationReadyImmediatePhase,
          syncState: SyncState(
            accountUuid: _accountUuid,
            hasAccountScopedData: true,
            isSyncComplete: true,
            scannedHeight: 3_500_000,
            chainTipHeight: 3_500_000,
            orchardBalance: BigInt.from(500_000),
            ironwoodBalance: BigInt.from(spendable),
            ironwoodPendingBalance: BigInt.from(pending),
            spendableBalance: BigInt.from(500_000 + spendable),
            totalBalance: BigInt.from(500_000 + spendable + pending),
          ),
        );
        addTearDown(container.dispose);
        await _settleCoreProviders(container);
        for (final provider in [
          ironwoodHomeMigrationCtaProvider,
          ironwoodMigrationRouteCtaProvider,
        ]) {
          final cta = await container.read(provider.future);
          expect(cta.mode, IronwoodHomeMigrationCtaMode.hidden);
        }
        expect(
          container.read(ironwoodHomeMigrationPresentationProvider).visible,
          isFalse,
        );
        final offer = await container.read(
          optionalOrchardMigrationProvider.future,
        );
        expect(offer?.account.accountUuid, _accountUuid);
        expect(offer?.orchardBalance, BigInt.from(500_000));
      },
    );
  }

  test(
    'stays hidden for Orchard residual value below a denomination',
    () async {
      // Below the Private minimum, only a ready Immediate plan can start.
      final container = _container(
        ironwoodActiveAtTip: true,
        syncState: SyncState(
          accountUuid: _accountUuid,
          hasAccountScopedData: true,
          isSyncComplete: true,
          scannedHeight: 3_500_000,
          chainTipHeight: 3_500_000,
          orchardBalance: BigInt.from(999_999),
          spendableBalance: BigInt.from(999_999),
          totalBalance: BigInt.from(999_999),
        ),
      );
      addTearDown(container.dispose);

      await _settleCoreProviders(container);

      expect(
        (await container.read(ironwoodPostMigrationStateProvider.future)).mode,
        isNot(IronwoodPostMigrationMode.required),
      );
    },
  );

  test(
    'stays hidden when a denomination is affordable but its fees are not',
    () async {
      // The planner subtracts the 80,000 split fee and the 15,000 migration fee
      // before it looks for a denomination, so 1,000,000 buys the denomination
      // and nothing to move it with. Prompting here is the same dead end.
      final container = _container(
        ironwoodActiveAtTip: true,
        syncState: SyncState(
          accountUuid: _accountUuid,
          hasAccountScopedData: true,
          isSyncComplete: true,
          scannedHeight: 3_500_000,
          chainTipHeight: 3_500_000,
          orchardBalance: BigInt.from(1_094_999),
          spendableBalance: BigInt.from(1_094_999),
          totalBalance: BigInt.from(1_094_999),
        ),
      );
      addTearDown(container.dispose);

      await _settleCoreProviders(container);

      expect(
        (await container.read(ironwoodPostMigrationStateProvider.future)).mode,
        isNot(IronwoodPostMigrationMode.required),
      );
    },
  );

  test(
    'stays hidden while the balance that clears the gate is pending',
    () async {
      // The planner is handed spendable value only, and pending Orchard has its
      // own waiting phase there, so counting it here offered a migration that
      // cannot be planned until those funds confirm.
      final container = _container(
        ironwoodActiveAtTip: true,
        syncState: SyncState(
          accountUuid: _accountUuid,
          hasAccountScopedData: true,
          isSyncComplete: true,
          scannedHeight: 3_500_000,
          chainTipHeight: 3_500_000,
          orchardBalance: BigInt.from(95_000),
          orchardPendingBalance: BigInt.from(1_000_000),
          spendableBalance: BigInt.from(95_000),
          totalBalance: BigInt.from(1_095_000),
        ),
      );
      addTearDown(container.dispose);

      await _settleCoreProviders(container);

      expect(
        (await container.read(ironwoodPostMigrationStateProvider.future)).mode,
        isNot(IronwoodPostMigrationMode.required),
      );
    },
  );

  test(
    'still prompts once Orchard funds cover a denomination and its fees',
    () async {
      final container = _container(
        ironwoodActiveAtTip: true,
        syncState: SyncState(
          accountUuid: _accountUuid,
          hasAccountScopedData: true,
          isSyncComplete: true,
          scannedHeight: 3_500_000,
          chainTipHeight: 3_500_000,
          orchardBalance: BigInt.from(1_095_000),
          spendableBalance: BigInt.from(1_095_000),
          totalBalance: BigInt.from(1_095_000),
        ),
      );
      addTearDown(container.dispose);

      await _settleCoreProviders(container);

      expect(
        (await container.read(ironwoodPostMigrationStateProvider.future)).mode,
        IronwoodPostMigrationMode.required,
      );
    },
  );

  test('uses the fee at the migration target height', () async {
    const activation = 3_500_000;
    Future<bool> canStart(int tip, int balance) async {
      final container = _container(
        ironwoodActiveAtTip: true,
        nu7ActivationHeight: activation,
        syncState: SyncState(
          accountUuid: _accountUuid,
          hasAccountScopedData: true,
          isSyncComplete: true,
          scannedHeight: tip,
          chainTipHeight: tip,
          orchardBalance: BigInt.from(balance),
          spendableBalance: BigInt.from(balance),
          totalBalance: BigInt.from(balance),
        ),
      );
      addTearDown(container.dispose);
      await _settleCoreProviders(container);
      final state = await container.read(
        ironwoodPostMigrationStateProvider.future,
      );
      return state.mode == IronwoodPostMigrationMode.required;
    }

    expect(await canStart(activation - 2, 1_094_999), isFalse);
    expect(await canStart(activation - 2, 1_095_000), isTrue);
    expect(await canStart(activation - 1, 1_018_999), isFalse);
    expect(await canStart(activation - 1, 1_019_000), isTrue);
    expect(await canStart(activation, 1_019_000), isTrue);
  });

  test('completion surfaces a settled migration receipt once', () async {
    final completionStore = _FakeCompletionStore();
    final container = _container(
      ironwoodActiveAtTip: true,
      migrationPhase: kIronwoodMigrationCompletePhase,
      migrationTargetValues: const [14_000_000_000, 212_300_000],
      migrationPartTxids: const ['tx-a', 'tx-b'],
      completionStore: completionStore,
      syncState: SyncState(
        accountUuid: _accountUuid,
        hasAccountScopedData: true,
        isSyncComplete: true,
        scannedHeight: 3_500_000,
        chainTipHeight: 3_500_000,
        ironwoodBalance: BigInt.from(14_212_300_000),
        spendableBalance: BigInt.from(14_212_300_000),
        totalBalance: BigInt.from(14_212_300_000),
      ),
    );
    addTearDown(container.dispose);

    await _settleCoreProviders(container);
    final state = await container.read(
      ironwoodMigrationCompletionProvider.future,
    );

    expect(state.visible, isTrue);
    expect(state.network, 'main');
    expect(state.accountUuid, _accountUuid);
    expect(state.transferredZatoshi, BigInt.from(14_212_300_000));
    expect(state.completionId, hasLength(64));
  });

  for (final available in [true, false]) {
    test(
      'completed receipt survives an optional Orchard check, available=$available',
      () async {
        final container = _container(
          migrationPhase: kIronwoodMigrationCompletePhase,
          migrationTargetValues: const [14_000_000_000],
          migrationPartTxids: const ['tx-a'],
          immediateService: _ImmediateService(available),
          syncState: SyncState(
            accountUuid: _accountUuid,
            hasAccountScopedData: true,
            isSyncComplete: true,
            scannedHeight: 3_500_000,
            chainTipHeight: 3_500_000,
            orchardBalance: BigInt.from(500_000),
            ironwoodBalance: BigInt.from(14_000_000_000),
            spendableBalance: BigInt.from(14_000_500_000),
            totalBalance: BigInt.from(14_000_500_000),
          ),
        );
        addTearDown(container.dispose);
        await _settleCoreProviders(container);
        final receipt = await container.read(
          ironwoodMigrationCompletionProvider.future,
        );
        expect(receipt.visible, isTrue);
        final offer = await container.read(
          optionalOrchardMigrationProvider.future,
        );
        expect(offer != null, available);
      },
    );
  }

  test('completion ignores an Ironwood balance without a receipt', () async {
    final container = _container(
      ironwoodActiveAtTip: true,
      migrationPhase: kIronwoodMigrationCompletePhase,
      syncState: SyncState(
        accountUuid: _accountUuid,
        hasAccountScopedData: true,
        isSyncComplete: true,
        scannedHeight: 3_500_000,
        chainTipHeight: 3_500_000,
        ironwoodBalance: BigInt.from(100_000_000),
        spendableBalance: BigInt.from(100_000_000),
        totalBalance: BigInt.from(100_000_000),
      ),
    );
    addTearDown(container.dispose);

    await _settleCoreProviders(container);
    final state = await container.read(
      ironwoodMigrationCompletionProvider.future,
    );

    expect(state.visible, isFalse);
  });

  test('completion stays hidden once the run was presented', () async {
    final container = _container(
      ironwoodActiveAtTip: true,
      migrationPhase: kIronwoodMigrationCompletePhase,
      migrationTargetValues: const [14_000_000_000, 212_300_000],
      completionStore: _FakeCompletionStore(seesEverything: true),
      syncState: SyncState(
        accountUuid: _accountUuid,
        hasAccountScopedData: true,
        isSyncComplete: true,
        scannedHeight: 3_500_000,
        chainTipHeight: 3_500_000,
        ironwoodBalance: BigInt.from(14_212_300_000),
        spendableBalance: BigInt.from(14_212_300_000),
        totalBalance: BigInt.from(14_212_300_000),
      ),
    );
    addTearDown(container.dispose);

    await _settleCoreProviders(container);
    final state = await container.read(
      ironwoodMigrationCompletionProvider.future,
    );

    expect(state.visible, isFalse);
  });

  test('resolves hidden while chain upgrade status is still loading', () async {
    final chainStatus = Completer<rust_wallet.ChainUpgradeStatus>();
    final container = _container(
      getChainUpgradeStatus: ({required lightwalletdUrl, required network}) =>
          chainStatus.future,
    );
    addTearDown(container.dispose);

    final state = await container.read(ironwoodHomeMigrationCtaProvider.future);

    expect(state.visible, isFalse);

    chainStatus.complete(
      _chainStatus(
        network: 'main',
        tipHeight: 3_400_000,
        ironwoodActiveAtTip: false,
      ),
    );
  });

  test('shows Ledger the same migration UI as a software account', () async {
    Future<List<Object?>> migrationUi({required bool isLedgerAccount}) async {
      final migrationStatusCalls = <String>[];
      final orchardBalance = BigInt.from(100_000_000);
      final orchardPendingBalance = BigInt.from(10_000_000);
      final container = _container(
        ironwoodActiveAtTip: true,
        isLedgerAccount: isLedgerAccount,
        migrationStatusCalls: migrationStatusCalls,
        syncState: SyncState(
          accountUuid: _accountUuid,
          hasAccountScopedData: true,
          isSyncComplete: true,
          scannedHeight: 3_500_000,
          chainTipHeight: 3_500_000,
          orchardBalance: orchardBalance,
          orchardPendingBalance: orchardPendingBalance,
          spendableBalance: orchardBalance,
          totalBalance: orchardBalance + orchardPendingBalance,
        ),
      );
      addTearDown(container.dispose);

      await _settleCoreProviders(container);
      await container.read(ironwoodPostMigrationStateProvider.future);

      return [
        (await container.read(ironwoodHomeMigrationCtaProvider.future)).visible,
        (await container.read(
          ironwoodMigrationRouteCtaProvider.future,
        )).visible,
        container.read(ironwoodHomeMigrationPresentationProvider).visible,
        container.read(ironwoodHomeBalancePresentationProvider),
        migrationStatusCalls.isNotEmpty,
      ];
    }

    final ledger = await migrationUi(isLedgerAccount: true);
    expect(ledger, await migrationUi(isLedgerAccount: false));
    expect(ledger.first, isTrue);
  });

  test('leaves Orchard funds to the key switch from NU9', () async {
    final container = _container(
      ironwoodActiveAtTip: true,
      syncState: _readySyncState().copyWith(
        oldKeys: rust_sync.OldKeysBalance(
          spendable: BigInt.from(1_095_000),
          pending: BigInt.zero,
          switched: false,
        ),
      ),
    );
    addTearDown(container.dispose);

    await _settleCoreProviders(container);
    final state = await container.read(ironwoodHomeMigrationCtaProvider.future);

    expect(state.visible, isFalse);
    expect(
      container.read(ironwoodHomeBalancePresentationProvider),
      IronwoodHomeBalancePresentationMode.allShielded,
    );
  });

  test('home CTA shows start when migration is ready', () async {
    final container = _container(ironwoodActiveAtTip: true);
    addTearDown(container.dispose);

    await _settleCoreProviders(container);
    final state = await container.read(ironwoodHomeMigrationCtaProvider.future);

    expect(state.mode, IronwoodHomeMigrationCtaMode.start);
    expect(state.visible, isTrue);
    expect(state.buttonLabel(testL10n), 'Migrate to Ironwood Pool');
  });

  test('home CTA resumes an active run while syncing', () async {
    final container = _container(
      ironwoodActiveAtTip: true,
      migrationPhase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
      migrationActiveRunId: 'run-1',
      syncState: SyncState(
        accountUuid: _accountUuid,
        hasAccountScopedData: true,
        isSyncing: true,
        scannedHeight: 3_499_900,
        chainTipHeight: 3_500_000,
      ),
    );
    addTearDown(container.dispose);

    await _settleCoreProviders(container);
    final state = await container.read(ironwoodHomeMigrationCtaProvider.future);

    expect(state.mode, IronwoodHomeMigrationCtaMode.resume);
    expect(state.visible, isTrue);
    expect(state.buttonLabel(testL10n), 'Continue migration');
  });

  test(
    'a run stopped by the upgrade shows as stopped, not resumable',
    () async {
      final container = _container(
        ironwoodActiveAtTip: true,
        migrationPhase: kIronwoodMigrationStoppedByUpgradePhase,
        syncState: SyncState(
          accountUuid: _accountUuid,
          hasAccountScopedData: true,
          isSyncComplete: true,
          scannedHeight: 3_543_500,
          chainTipHeight: 3_543_500,
          orchardBalance: BigInt.from(3_000_000),
          ironwoodBalance: BigInt.from(1_000_000),
          spendableBalance: BigInt.from(4_000_000),
          totalBalance: BigInt.from(4_000_000),
        ),
      );
      addTearDown(container.dispose);

      await _settleCoreProviders(container);
      final homeCta = await container.read(
        ironwoodHomeMigrationCtaProvider.future,
      );
      final routeCta = await container.read(
        ironwoodMigrationRouteCtaProvider.future,
      );
      final postMigration = await container.read(
        ironwoodPostMigrationStateProvider.future,
      );

      expect(homeCta.mode, IronwoodHomeMigrationCtaMode.stopped);
      expect(routeCta.mode, IronwoodHomeMigrationCtaMode.stopped);
      // Orchard funds stay spendable: no in-progress Ironwood-only display.
      expect(postMigration.mode, IronwoodPostMigrationMode.required);
      expect(
        container.read(
          ironwoodMigrationAwareDisplaySpendableProvider(_accountUuid),
        ),
        BigInt.from(4_000_000),
      );
    },
  );

  test('a stopped run stays visible while the wallet syncs', () async {
    final container = _container(
      ironwoodActiveAtTip: true,
      migrationPhase: kIronwoodMigrationStoppedByUpgradePhase,
      syncState: SyncState(
        accountUuid: _accountUuid,
        hasAccountScopedData: true,
        isSyncing: true,
        scannedHeight: 3_543_400,
        chainTipHeight: 3_543_500,
        orchardBalance: BigInt.from(3_000_000),
        spendableBalance: BigInt.from(3_000_000),
        totalBalance: BigInt.from(3_000_000),
      ),
    );
    addTearDown(container.dispose);

    await _settleCoreProviders(container);
    final homeCta = await container.read(
      ironwoodHomeMigrationCtaProvider.future,
    );
    final routeCta = await container.read(
      ironwoodMigrationRouteCtaProvider.future,
    );

    expect(homeCta.mode, IronwoodHomeMigrationCtaMode.stopped);
    expect(routeCta.mode, IronwoodHomeMigrationCtaMode.stopped);
  });

  test(
    'moving the rest of a stopped run shows the remaining balance',
    () async {
      final container = _container(
        ironwoodActiveAtTip: true,
        migrationPhase: kIronwoodMigrationStoppedByUpgradePhase,
        migrationTargetValues: const [5_000_000],
        syncState: SyncState(
          accountUuid: _accountUuid,
          hasAccountScopedData: true,
          isSyncComplete: true,
          scannedHeight: 3_543_500,
          chainTipHeight: 3_543_500,
          orchardBalance: BigInt.from(3_000_000),
          spendableBalance: BigInt.from(3_000_000),
          totalBalance: BigInt.from(3_000_000),
        ),
      );
      addTearDown(container.dispose);

      await _settleCoreProviders(container);
      await container.read(ironwoodHomeMigrationCtaProvider.future);

      expect(
        container.read(ironwoodMigrationFlowDataProvider)?.amountZatoshi,
        BigInt.from(3_000_000),
      );
    },
  );

  test('active migration keeps migrated Ironwood funds usable', () async {
    final container = _container(
      ironwoodActiveAtTip: true,
      migrationPhase: kIronwoodMigrationBroadcastScheduledPhase,
      migrationActiveRunId: 'run-1',
      migrationTargetValues: const [1_000_000, 2_000_000],
      syncState: SyncState(
        accountUuid: _accountUuid,
        hasAccountScopedData: true,
        isSyncComplete: true,
        scannedHeight: 3_500_000,
        chainTipHeight: 3_500_000,
        orchardBalance: BigInt.from(3_000_000),
        ironwoodBalance: BigInt.from(1_000_000),
        spendableBalance: BigInt.from(4_000_000),
        totalBalance: BigInt.from(4_000_000),
      ),
    );
    addTearDown(container.dispose);

    await _settleCoreProviders(container);
    final state = await container.read(
      ironwoodPostMigrationStateProvider.future,
    );
    final migrationSpendable = container.read(
      ironwoodMigrationAwareDisplaySpendableProvider(_accountUuid),
    );

    expect(state.mode, IronwoodPostMigrationMode.inProgress);
    expect(state.locksNavigation, isFalse);
    expect(migrationSpendable, BigInt.from(1_000_000));
  });

  test(
    'active migration keeps the completed Ironwood display during sync',
    () async {
      final container = _container(
        ironwoodActiveAtTip: true,
        migrationPhase: kIronwoodMigrationBroadcastScheduledPhase,
        migrationActiveRunId: 'run-1',
        migrationTargetValues: const [1_000_000, 2_000_000],
        syncState: SyncState(
          accountUuid: _accountUuid,
          hasAccountScopedData: true,
          isSyncing: true,
          isSyncComplete: false,
          scannedHeight: 3_499_900,
          chainTipHeight: 3_500_000,
          orchardBalance: BigInt.from(3_000_000),
          ironwoodBalance: BigInt.zero,
          displayIronwoodBalance: BigInt.from(1_000_000),
          spendableBalance: BigInt.zero,
          displaySpendableBalance: BigInt.from(4_000_000),
          displaySpendableFreshness:
              SpendableBalanceFreshness.lastCompletedSync,
          totalBalance: BigInt.zero,
          displayTotalBalance: BigInt.from(4_000_000),
        ),
      );
      addTearDown(container.dispose);

      await _settleCoreProviders(container);
      await container.read(ironwoodPostMigrationStateProvider.future);
      final migrationSpendable = container.read(
        ironwoodMigrationAwareDisplaySpendableProvider(_accountUuid),
      );

      expect(migrationSpendable, BigInt.from(1_000_000));
    },
  );

  test(
    'post migration state waits for externally migrated pending Ironwood',
    () async {
      final container = _container(
        ironwoodActiveAtTip: true,
        migrationPhase: kIronwoodMigrationWaitingForIronwoodSpendabilityPhase,
        syncState: SyncState(
          accountUuid: _accountUuid,
          hasAccountScopedData: true,
          isSyncComplete: true,
          scannedHeight: 3_500_000,
          chainTipHeight: 3_500_000,
          ironwoodPendingBalance: BigInt.from(1_000_000),
          totalBalance: BigInt.from(1_000_000),
        ),
      );
      addTearDown(container.dispose);

      await _settleCoreProviders(container);
      final state = await container.read(
        ironwoodPostMigrationStateProvider.future,
      );
      final homeCta = await container.read(
        ironwoodHomeMigrationCtaProvider.future,
      );
      final routeCta = await container.read(
        ironwoodMigrationRouteCtaProvider.future,
      );

      expect(state.mode, IronwoodPostMigrationMode.pendingIronwoodSpendability);
      expect(state.locksNavigation, isFalse);
      expect(homeCta.mode, IronwoodHomeMigrationCtaMode.hidden);
      expect(routeCta.mode, IronwoodHomeMigrationCtaMode.hidden);
    },
  );

  test(
    'post migration state treats external Ironwood spendable as complete',
    () async {
      final container = _container(
        ironwoodActiveAtTip: true,
        migrationPhase: kIronwoodMigrationCompletePhase,
        syncState: SyncState(
          accountUuid: _accountUuid,
          hasAccountScopedData: true,
          isSyncComplete: true,
          scannedHeight: 3_500_000,
          chainTipHeight: 3_500_000,
          ironwoodBalance: BigInt.from(1_000_000),
          spendableBalance: BigInt.from(1_000_000),
          totalBalance: BigInt.from(1_000_000),
        ),
      );
      addTearDown(container.dispose);

      await _settleCoreProviders(container);
      final state = await container.read(
        ironwoodPostMigrationStateProvider.future,
      );
      final homeCta = await container.read(
        ironwoodHomeMigrationCtaProvider.future,
      );
      final routeCta = await container.read(
        ironwoodMigrationRouteCtaProvider.future,
      );
      final homeBalanceMode = container.read(
        ironwoodHomeBalancePresentationProvider,
      );

      expect(state.mode, IronwoodPostMigrationMode.complete);
      expect(state.locksNavigation, isFalse);
      expect(homeCta.mode, IronwoodHomeMigrationCtaMode.hidden);
      expect(routeCta.mode, IronwoodHomeMigrationCtaMode.hidden);
      expect(homeBalanceMode, IronwoodHomeBalancePresentationMode.ironwoodOnly);
    },
  );

  test(
    'route CTA keeps completed migration details available for the completed run',
    () async {
      final container = _container(
        ironwoodActiveAtTip: true,
        migrationPhase: kIronwoodMigrationCompletePhase,
        migrationActiveRunId: 'run-1',
        migrationTargetValues: const [1_000_000],
        syncState: SyncState(
          accountUuid: _accountUuid,
          hasAccountScopedData: true,
          isSyncComplete: true,
          scannedHeight: 3_500_000,
          chainTipHeight: 3_500_000,
          ironwoodBalance: BigInt.from(1_000_000),
          spendableBalance: BigInt.from(1_000_000),
          totalBalance: BigInt.from(1_000_000),
        ),
      );
      addTearDown(container.dispose);

      await _settleCoreProviders(container);
      final state = await container.read(
        ironwoodPostMigrationStateProvider.future,
      );
      final homeCta = await container.read(
        ironwoodHomeMigrationCtaProvider.future,
      );
      final routeCta = await container.read(
        ironwoodMigrationRouteCtaProvider.future,
      );

      expect(state.mode, IronwoodPostMigrationMode.complete);
      expect(homeCta.mode, IronwoodHomeMigrationCtaMode.hidden);
      expect(routeCta.mode, IronwoodHomeMigrationCtaMode.resume);
      expect(routeCta.status?.activeRunId, 'run-1');
      expect(routeCta.status?.targetValuesZatoshi.toList(), [
        BigInt.from(1_000_000),
      ]);
    },
  );

  test(
    'post migration state falls back to Ironwood balance when status fails',
    () async {
      final container = _container(
        ironwoodActiveAtTip: true,
        migrationStatusError: Exception('status unavailable'),
        syncState: SyncState(
          accountUuid: _accountUuid,
          hasAccountScopedData: true,
          isSyncComplete: true,
          scannedHeight: 3_500_000,
          chainTipHeight: 3_500_000,
          ironwoodBalance: BigInt.from(1_000_000),
          spendableBalance: BigInt.from(1_000_000),
          totalBalance: BigInt.from(1_000_000),
        ),
      );
      addTearDown(container.dispose);

      await _settleCoreProviders(container);
      final state = await container.read(
        ironwoodPostMigrationStateProvider.future,
      );
      final homeCta = await container.read(
        ironwoodHomeMigrationCtaProvider.future,
      );

      expect(state.mode, IronwoodPostMigrationMode.complete);
      expect(state.locksNavigation, isFalse);
      expect(homeCta.mode, IronwoodHomeMigrationCtaMode.hidden);
    },
  );

  test(
    'post migration state defers the status failure fallback while syncing',
    () async {
      final container = _container(
        ironwoodActiveAtTip: true,
        migrationStatusError: Exception('wallet database is busy'),
        syncState: _syncingReadyState(),
      );
      addTearDown(container.dispose);

      await _settleCoreProviders(container);
      final state = await container.read(
        ironwoodPostMigrationStateProvider.future,
      );
      final homeCta = await container.read(
        ironwoodHomeMigrationCtaProvider.future,
      );

      expect(state.mode, IronwoodPostMigrationMode.unavailable);
      expect(state.locksNavigation, isFalse);
      expect(homeCta.mode, IronwoodHomeMigrationCtaMode.hidden);
    },
  );

  test(
    'post migration state keeps migratable Orchard required after Ironwood exists',
    () async {
      final container = _container(
        ironwoodActiveAtTip: true,
        migrationPhase: kIronwoodMigrationReadyPhase,
        syncState: SyncState(
          accountUuid: _accountUuid,
          hasAccountScopedData: true,
          isSyncComplete: true,
          scannedHeight: 3_500_000,
          chainTipHeight: 3_500_000,
          orchardBalance: BigInt.from(1_095_000),
          ironwoodBalance: BigInt.from(1_000_000),
          spendableBalance: BigInt.from(2_000_000),
          totalBalance: BigInt.from(2_000_000),
        ),
      );
      addTearDown(container.dispose);

      await _settleCoreProviders(container);
      final state = await container.read(
        ironwoodPostMigrationStateProvider.future,
      );
      final homeCta = await container.read(
        ironwoodHomeMigrationCtaProvider.future,
      );
      final homeBalanceMode = container.read(
        ironwoodHomeBalancePresentationProvider,
      );

      expect(state.mode, IronwoodPostMigrationMode.required);
      expect(state.locksNavigation, isTrue);
      expect(homeCta.mode, IronwoodHomeMigrationCtaMode.start);
      expect(homeBalanceMode, IronwoodHomeBalancePresentationMode.allShielded);
    },
  );

  test(
    'completed migration does not become required during a balance rescan',
    () async {
      final container = _container(
        ironwoodActiveAtTip: true,
        migrationPhase: kIronwoodMigrationReadyPhase,
        syncState: SyncState(
          accountUuid: _accountUuid,
          hasAccountScopedData: true,
          isSyncing: true,
          scannedHeight: 3_499_900,
          chainTipHeight: 3_500_000,
          orchardBalance: BigInt.from(1_095_000),
          ironwoodBalance: BigInt.from(1_000_000),
          spendableBalance: BigInt.from(2_000_000),
          totalBalance: BigInt.from(2_000_000),
        ),
      );
      addTearDown(container.dispose);

      await _settleCoreProviders(container);
      final state = await container.read(
        ironwoodPostMigrationStateProvider.future,
      );
      final homeCta = await container.read(
        ironwoodHomeMigrationCtaProvider.future,
      );
      final routeCta = await container.read(
        ironwoodMigrationRouteCtaProvider.future,
      );

      expect(state.mode, IronwoodPostMigrationMode.unavailable);
      expect(state.locksNavigation, isFalse);
      expect(homeCta.mode, IronwoodHomeMigrationCtaMode.hidden);
      expect(routeCta.mode, IronwoodHomeMigrationCtaMode.hidden);
    },
  );

  test('route CTA resumes active run before requiring sync data', () async {
    final migrationStatusCalls = <String>[];
    final container = _container(
      ironwoodActiveAtTip: true,
      migrationPhase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
      migrationActiveRunId: 'run-1',
      migrationStatusCalls: migrationStatusCalls,
      syncState: SyncState(
        accountUuid: _accountUuid,
        error: 'sync failed before account data refreshed',
      ),
    );
    addTearDown(container.dispose);

    await _settleCoreProviders(container);
    final state = await container.read(
      ironwoodMigrationRouteCtaProvider.future,
    );

    expect(state.mode, IronwoodHomeMigrationCtaMode.resume);
    expect(state.status?.activeRunId, 'run-1');
    expect(migrationStatusCalls, ['$_dbPath|main|$_accountUuid']);
  });

  test('home CTA stays hidden before Ironwood is active', () async {
    final migrationStatusCalls = <String>[];
    final container = _container(
      ironwoodActiveAtTip: false,
      migrationStatusCalls: migrationStatusCalls,
    );
    addTearDown(container.dispose);

    await _settleCoreProviders(container);
    final state = await container.read(ironwoodHomeMigrationCtaProvider.future);

    expect(state.visible, isFalse);
    expect(migrationStatusCalls, isEmpty);
  });

  test('home CTA stays hidden across sync progress-only updates', () async {
    final migrationStatusCalls = <String>[];
    final syncState = _syncingReadyState();
    final container = _container(
      ironwoodActiveAtTip: true,
      syncState: syncState,
      migrationStatusCalls: migrationStatusCalls,
    );
    addTearDown(container.dispose);

    await _settleCoreProviders(container);
    final initial = await container.read(
      ironwoodHomeMigrationCtaProvider.future,
    );
    expect(initial.mode, IronwoodHomeMigrationCtaMode.hidden);
    expect(migrationStatusCalls, ['$_dbPath|main|$_accountUuid']);

    final syncNotifier =
        container.read(syncProvider.notifier) as FakeSyncNotifier;
    syncNotifier.emit(
      syncState.copyWith(
        percentage: 0.35,
        displayTargetPercentage: 0.36,
        displayTargetBlocks: 25,
        scannedHeight: 3_499_800,
        chainTipHeight: 3_500_000,
        phase: 'scan',
      ),
    );
    await container.pump();

    final afterProgressTick = await container.read(
      ironwoodHomeMigrationCtaProvider.future,
    );
    expect(afterProgressTick.mode, IronwoodHomeMigrationCtaMode.hidden);
    expect(migrationStatusCalls, ['$_dbPath|main|$_accountUuid']);
  });

  test(
    'home presentation keeps a confirmed required state while sync runs',
    () async {
      final container = _container(ironwoodActiveAtTip: true);
      addTearDown(container.dispose);

      await _settleCoreProviders(container);
      await container.read(ironwoodPostMigrationStateProvider.future);
      final initial = container.read(ironwoodHomeMigrationPresentationProvider);
      expect(initial.mode, IronwoodHomeMigrationCtaMode.start);

      final syncNotifier =
          container.read(syncProvider.notifier) as FakeSyncNotifier;
      syncNotifier.emit(_syncingReadyState());
      await container.pump();

      final fresh = await container.read(
        ironwoodHomeMigrationCtaProvider.future,
      );
      final presentation = container.read(
        ironwoodHomeMigrationPresentationProvider,
      );
      expect(fresh.mode, IronwoodHomeMigrationCtaMode.hidden);
      expect(presentation.mode, IronwoodHomeMigrationCtaMode.start);
      expect(presentation.accountUuid, _accountUuid);
      expect(presentation.network, 'main');
    },
  );

  test(
    'home presentation keeps a confirmed required state until sync completes',
    () async {
      var phase = kIronwoodMigrationReadyPhase;
      final container = _container(
        ironwoodActiveAtTip: true,
        getMigrationStatus:
            ({required dbPath, required network, required accountUuid}) async {
              return _migrationStatus(phase);
            },
      );
      addTearDown(container.dispose);

      await _settleCoreProviders(container);
      await container.read(ironwoodPostMigrationStateProvider.future);
      final initial = container.read(ironwoodHomeMigrationPresentationProvider);
      expect(initial.mode, IronwoodHomeMigrationCtaMode.start);

      phase = kIronwoodMigrationNoOrchardFundsPhase;
      final syncNotifier =
          container.read(syncProvider.notifier) as FakeSyncNotifier;
      syncNotifier.emit(
        SyncState(
          accountUuid: _accountUuid,
          hasAccountScopedData: true,
          isSyncComplete: false,
          percentage: 0.99,
          scannedHeight: 3_499_990,
          chainTipHeight: 3_500_000,
          totalBalance: BigInt.zero,
          phase: 'scan',
        ),
      );
      await container.pump();
      await container.read(ironwoodPostMigrationStateProvider.future);

      final duringIncompleteSync = container.read(
        ironwoodHomeMigrationPresentationProvider,
      );
      expect(duringIncompleteSync.mode, IronwoodHomeMigrationCtaMode.start);

      syncNotifier.emit(
        SyncState(
          accountUuid: _accountUuid,
          hasAccountScopedData: true,
          isSyncComplete: true,
          scannedHeight: 3_500_000,
          chainTipHeight: 3_500_000,
          totalBalance: BigInt.zero,
        ),
      );
      await container.pump();
      await container.read(ironwoodPostMigrationStateProvider.future);

      final afterCompletedSync = container.read(
        ironwoodHomeMigrationPresentationProvider,
      );
      expect(afterCompletedSync.mode, IronwoodHomeMigrationCtaMode.hidden);
    },
  );

  test(
    'home presentation clears cached state after settled completion',
    () async {
      var phase = kIronwoodMigrationReadyPhase;
      final container = _container(
        ironwoodActiveAtTip: true,
        getMigrationStatus:
            ({required dbPath, required network, required accountUuid}) async {
              return _migrationStatus(phase);
            },
      );
      addTearDown(container.dispose);

      await _settleCoreProviders(container);
      await container.read(ironwoodPostMigrationStateProvider.future);
      final initial = container.read(ironwoodHomeMigrationPresentationProvider);
      expect(initial.mode, IronwoodHomeMigrationCtaMode.start);

      phase = kIronwoodMigrationCompletePhase;
      final syncNotifier =
          container.read(syncProvider.notifier) as FakeSyncNotifier;
      syncNotifier.emit(
        SyncState(
          accountUuid: _accountUuid,
          hasAccountScopedData: true,
          isSyncComplete: true,
          scannedHeight: 3_500_000,
          chainTipHeight: 3_500_000,
          ironwoodBalance: BigInt.from(1_000_000),
          spendableBalance: BigInt.from(1_000_000),
          totalBalance: BigInt.from(1_000_000),
        ),
      );
      await container.pump();
      await container.read(ironwoodPostMigrationStateProvider.future);

      final presentation = container.read(
        ironwoodHomeMigrationPresentationProvider,
      );
      expect(presentation.mode, IronwoodHomeMigrationCtaMode.hidden);
    },
  );

  test(
    'Home shares a pending status read and retries after an error',
    () async {
      final reads = <Completer<rust_sync.MigrationStatus>>[];
      final container = _container(
        getMigrationStatus:
            ({required dbPath, required network, required accountUuid}) {
              final read = Completer<rust_sync.MigrationStatus>();
              reads.add(read);
              return read.future;
            },
      );
      addTearDown(container.dispose);
      await _settleCoreProviders(container);

      final home = container.read(ironwoodPostMigrationStateProvider.future);
      await container.pump();
      final cta = container.read(ironwoodHomeMigrationCtaProvider.future);
      await container.pump();
      expect(reads, hasLength(1));

      reads.single.completeError(StateError('status read failed'));
      await home;
      await cta;
      final retry = container.refresh(
        ironwoodPostMigrationStateProvider.future,
      );
      await container.pump();
      expect(reads, hasLength(2));
      final status = _migrationStatus(kIronwoodMigrationReadyPhase);
      reads.last.complete(status);
      expect((await retry).status, same(status));

      final next = container.refresh(ironwoodPostMigrationStateProvider.future);
      await container.pump();
      expect(reads, hasLength(3));
      final running = _migrationStatus(
        kIronwoodMigrationWaitingDenomConfirmationsPhase,
      );
      reads.last.complete(running);
      expect((await next).status, same(running));
    },
  );

  test(
    'Home ignores a pre-mutation read that finishes after refresh',
    () async {
      final beforeStart = Completer<rust_sync.MigrationStatus>();
      final afterStart = _migrationStatus(
        kIronwoodMigrationWaitingDenomConfirmationsPhase,
      );
      var calls = 0;
      final container = _container(
        getMigrationStatus:
            ({required dbPath, required network, required accountUuid}) {
              calls++;
              return calls == 1 ? beforeStart.future : Future.value(afterStart);
            },
      );
      addTearDown(container.dispose);
      await _settleCoreProviders(container);
      final cta = ironwoodHomeMigrationCtaProvider;
      final subscription = container.listen(cta, (_, _) {});
      addTearDown(subscription.close);
      await container.pump();
      expect(calls, 1);
      container.invalidate(ironwoodPostMigrationStateProvider);
      expect((await container.read(cta.future)).status, same(afterStart));
      expect(calls, 2);
      beforeStart.complete(_migrationStatus(kIronwoodMigrationReadyPhase));
      await container.pump();
      expect((await container.read(cta.future)).status, same(afterStart));
      expect(calls, 2);
    },
  );

  test(
    'pending Home reads are scoped to wallet, network and account',
    () async {
      var path = _dbPath;
      var networkName = 'main';
      var account = _accountUuid;
      final reads = <(String, String, String)>[];
      final pending = Completer<rust_sync.MigrationStatus>();
      final container = ProviderContainer(
        overrides: [
          appBootstrapProvider.overrideWithValue(_bootstrap()),
          walletDbPathGetterProvider.overrideWithValue(() async => path),
          ironwoodMigrationInputsProvider.overrideWith(
            (_) => _migrationInputs(accountUuid: account, network: networkName),
          ),
          orchardMigrationStatusGetterProvider.overrideWithValue(({
            required dbPath,
            required network,
            required accountUuid,
          }) {
            reads.add((dbPath, network, accountUuid));
            return pending.future;
          }),
        ],
      );
      addTearDown(container.dispose);
      final initial = container.read(ironwoodPostMigrationStateProvider.future);
      await container.pump();
      for (final other in [
        ('/tmp/other.db', 'main', _accountUuid),
        (_dbPath, 'test', _accountUuid),
        (_dbPath, 'main', 'another-account'),
      ]) {
        (path, networkName, account) = other;
        container.invalidate(ironwoodMigrationInputsProvider);
        container.invalidate(ironwoodPostMigrationStateProvider);
        container.read(ironwoodPostMigrationStateProvider.future);
        await container.pump();
        expect(reads.last, other);
      }
      expect(reads, hasLength(4));
      pending.complete(_migrationStatus(kIronwoodMigrationReadyPhase));
      await initial;
    },
  );

  test('home presentation cache is scoped to account and network', () async {
    const secondAccountUuid = '550e8400-e29b-41d4-a716-446655440001';
    var inputs = _migrationInputs(accountUuid: _accountUuid);
    var postState = IronwoodPostMigrationState.required(
      network: 'main',
      accountUuid: _accountUuid,
      status: _migrationStatus(kIronwoodMigrationReadyPhase),
    );
    final container = ProviderContainer(
      overrides: [
        ironwoodMigrationInputsProvider.overrideWith((ref) => inputs),
        ironwoodPostMigrationStateProvider.overrideWith((ref) async {
          return postState;
        }),
      ],
    );
    addTearDown(container.dispose);

    await container.read(ironwoodPostMigrationStateProvider.future);
    final initial = container.read(ironwoodHomeMigrationPresentationProvider);
    expect(initial.mode, IronwoodHomeMigrationCtaMode.start);
    expect(initial.accountUuid, _accountUuid);

    inputs = _migrationInputs(accountUuid: secondAccountUuid, isSyncing: true);
    postState = const IronwoodPostMigrationState.unavailable();
    container.invalidate(ironwoodMigrationInputsProvider);
    container.invalidate(ironwoodPostMigrationStateProvider);
    await container.pump();

    final changedAccount = container.read(
      ironwoodHomeMigrationPresentationProvider,
    );
    expect(changedAccount.mode, IronwoodHomeMigrationCtaMode.hidden);
  });

  test(
    'home balance presentation ignores stale state from another account',
    () async {
      const secondAccountUuid = '550e8400-e29b-41d4-a716-446655440001';
      var inputs = _migrationInputs(accountUuid: _accountUuid);
      final postState = IronwoodPostMigrationState.complete(
        network: 'main',
        accountUuid: _accountUuid,
        status: _migrationStatus(kIronwoodMigrationCompletePhase),
      );
      final container = ProviderContainer(
        overrides: [
          ironwoodMigrationInputsProvider.overrideWith((ref) => inputs),
          ironwoodPostMigrationStateProvider.overrideWith((ref) async {
            return postState;
          }),
        ],
      );
      addTearDown(container.dispose);

      await container.read(ironwoodPostMigrationStateProvider.future);
      expect(
        container.read(ironwoodHomeBalancePresentationProvider),
        IronwoodHomeBalancePresentationMode.ironwoodOnly,
      );

      inputs = _migrationInputs(
        accountUuid: secondAccountUuid,
        isSyncing: true,
      );
      container.invalidate(ironwoodMigrationInputsProvider);
      await container.pump();

      expect(
        container.read(ironwoodHomeBalancePresentationProvider),
        IronwoodHomeBalancePresentationMode.allShielded,
      );
    },
  );

  test('migration flow data stays available during sync', () async {
    final migrationStatusCalls = <String>[];
    final syncState = _syncingReadyState();
    final container = _container(
      ironwoodActiveAtTip: true,
      syncState: syncState,
      migrationStatusCalls: migrationStatusCalls,
    );
    addTearDown(container.dispose);

    await _settleCoreProviders(container);
    final flowEvents = <IronwoodMigrationFlowData?>[];
    final subscription = container.listen<IronwoodMigrationFlowData?>(
      ironwoodMigrationFlowDataProvider,
      (_, next) => flowEvents.add(next),
      fireImmediately: true,
    );
    addTearDown(subscription.close);

    final initial = container.read(ironwoodMigrationFlowDataProvider);
    expect(initial?.amountZatoshi, BigInt.from(1_095_000));
    expect(initial?.accountName, 'Account 1');
    expect(migrationStatusCalls, isEmpty);
    flowEvents.clear();

    final syncNotifier =
        container.read(syncProvider.notifier) as FakeSyncNotifier;
    syncNotifier.emit(
      syncState.copyWith(
        percentage: 0.35,
        displayTargetPercentage: 0.36,
        displayTargetBlocks: 25,
        scannedHeight: 3_499_800,
        chainTipHeight: 3_500_000,
        phase: 'scan',
      ),
    );
    await container.pump();

    final afterProgressTick = container.read(ironwoodMigrationFlowDataProvider);
    expect(afterProgressTick?.amountZatoshi, BigInt.from(1_095_000));
    expect(flowEvents, isEmpty);
    expect(migrationStatusCalls, ['$_dbPath|main|$_accountUuid']);
  });

  test(
    'migration status refreshes when account-scoped sync data changes',
    () async {
      var phase = kIronwoodMigrationWaitingForSpendableOrchardPhase;
      var statusCalls = 0;
      final container = _container(
        ironwoodActiveAtTip: true,
        syncState: SyncState(
          accountUuid: _accountUuid,
          hasAccountScopedData: true,
          isSyncing: true,
          scannedHeight: 3_499_900,
          chainTipHeight: 3_500_000,
        ),
        getMigrationStatus:
            ({required dbPath, required network, required accountUuid}) async {
              statusCalls += 1;
              return _migrationStatus(phase);
            },
      );
      addTearDown(container.dispose);

      final request = const IronwoodMigrationStatusRequest(
        network: 'main',
        accountUuid: _accountUuid,
      );
      final subscription = container.listen(
        ironwoodMigrationStatusProvider(request),
        (_, _) {},
      );
      addTearDown(subscription.close);

      final initial = await container.read(
        ironwoodMigrationStatusProvider(request).future,
      );
      expect(initial.phase, kIronwoodMigrationWaitingForSpendableOrchardPhase);
      final initialStatusCalls = statusCalls;

      phase = kIronwoodMigrationReadyPhase;
      final syncNotifier =
          container.read(syncProvider.notifier) as FakeSyncNotifier;
      syncNotifier.emit(_readySyncState());
      await container.pump();

      final refreshed = await container.read(
        ironwoodMigrationStatusProvider(request).future,
      );
      expect(refreshed.phase, kIronwoodMigrationReadyPhase);
      expect(statusCalls, greaterThan(initialStatusCalls));
    },
  );
}

class _ImmediateService extends Fake implements PoolMigrationService {
  _ImmediateService(this.available);
  final bool available;
  @override
  Future<PoolMigrationPlan> readPlan(
    String accountUuid,
    PoolCrossing crossing,
  ) async {
    expect(accountUuid, _accountUuid);
    expect(crossing, PoolCrossing.orchardToIronwood);
    return PoolMigrationPlan(
      accountUuid: accountUuid,
      crossing: crossing,
      batches: [
        if (available)
          rust_pool.PoolMigrationBatch(
            inputZatoshi: BigInt.from(500_000),
            feeZatoshi: BigInt.from(3000),
            noteCount: 1,
            needsNoteRecovery: false,
            publicZatoshi: BigInt.from(497000),
          ),
      ],
    );
  }
}

ProviderContainer _container({
  PoolMigrationService? immediateService,
  bool ironwoodActiveAtTip = true,
  String migrationPhase = kIronwoodMigrationReadyPhase,
  String? migrationActiveRunId,
  ChainUpgradeStatusGetter? getChainUpgradeStatus,
  _FakeCompletionStore? completionStore,
  List<String>? migrationStatusCalls,
  List<int> migrationTargetValues = const [],
  List<String> migrationPartTxids = const [],
  SyncState? syncState,
  Object? migrationStatusError,
  OrchardMigrationStatusGetter? getMigrationStatus,
  bool isLedgerAccount = false,
  int? nu7ActivationHeight,
}) {
  return ProviderContainer(
    overrides: [
      if (immediateService != null)
        poolMigrationServiceProvider.overrideWithValue(immediateService),
      if (nu7ActivationHeight != null)
        blockSpacingProvider.overrideWithValue(
          BlockSpacing(
            preNu7BlockSeconds: 75,
            nu7BlockSeconds: 25,
            nu7ActivationHeight: nu7ActivationHeight,
          ),
        ),
      appBootstrapProvider.overrideWithValue(
        _bootstrap(isLedgerAccount: isLedgerAccount),
      ),
      ironwoodMigrationCompletionStoreProvider.overrideWithValue(
        completionStore ?? _FakeCompletionStore(),
      ),
      chainUpgradeStatusGetterProvider.overrideWithValue(
        getChainUpgradeStatus ??
            ({required lightwalletdUrl, required network}) async =>
                _chainStatus(
                  network: network,
                  tipHeight: ironwoodActiveAtTip ? 3_500_000 : 3_400_000,
                  ironwoodActiveAtTip: ironwoodActiveAtTip,
                ),
      ),
      chainUpgradeStatusAtHeightGetterProvider.overrideWithValue(
        ({required network, required tipHeight}) async =>
            rust_wallet.ChainUpgradeActivationStatus(
              network: network,
              tipHeight: tipHeight,
              nu63ActivationHeight: BigInt.from(3_428_143),
              ironwoodActiveAtTip: ironwoodActiveAtTip,
            ),
      ),
      ironwoodActivationStoreProvider.overrideWithValue(
        _FakeIronwoodActivationStore(),
      ),
      syncProvider.overrideWith(
        () => FakeSyncNotifier(syncState ?? _readySyncState()),
      ),
      walletDbPathGetterProvider.overrideWithValue(() async => _dbPath),
      orchardMigrationStatusGetterProvider.overrideWithValue(
        getMigrationStatus ??
            ({required dbPath, required network, required accountUuid}) async {
              migrationStatusCalls?.add('$dbPath|$network|$accountUuid');
              final error = migrationStatusError;
              if (error != null) {
                throw error;
              }
              return _migrationStatus(
                migrationPhase,
                activeRunId: migrationActiveRunId,
                targetValues: migrationTargetValues,
                partTxids: migrationPartTxids,
              );
            },
      ),
    ],
  );
}

Future<void> _settleCoreProviders(ProviderContainer container) async {
  await container.read(chainUpgradeStatusProvider.future);
  await container.read(accountProvider.future);
  await container.read(syncProvider.future);
}

AppBootstrapState _bootstrap({bool isLedgerAccount = false}) {
  return AppBootstrapState(
    initialLocation: '/home',
    initialAccountState: AccountState(
      accounts: [
        AccountInfo(
          uuid: _accountUuid,
          name: 'Account 1',
          order: 0,
          isSeedAnchor: !isLedgerAccount,
          isHardware: isLedgerAccount,
          hardwareSignerKind: isLedgerAccount
              ? HardwareSignerKind.ledger
              : null,
        ),
      ],
      activeAccountUuid: _accountUuid,
      activeAddress: 'u1testaddress',
    ),
    initialSyncSnapshot: AppSyncSnapshot.empty,
    network: _endpoint.networkName,
    rpcEndpointConfig: _endpoint,
    themeMode: ThemeMode.system,
    privacyModeEnabled: false,
    isPasswordConfigured: true,
    isUnlocked: true,
    passwordRotationRecoveryFailed: false,
  );
}

SyncState _readySyncState() {
  return SyncState(
    accountUuid: _accountUuid,
    hasAccountScopedData: true,
    isSyncComplete: true,
    scannedHeight: 3_500_000,
    chainTipHeight: 3_500_000,
    orchardBalance: BigInt.from(1_095_000),
    spendableBalance: BigInt.from(1_000_000),
    totalBalance: BigInt.from(1_000_000),
  );
}

SyncState _syncingReadyState() {
  return SyncState(
    accountUuid: _accountUuid,
    hasAccountScopedData: true,
    isSyncing: true,
    percentage: 0.34,
    displayTargetPercentage: 0.34,
    scannedHeight: 3_499_700,
    chainTipHeight: 3_500_000,
    orchardBalance: BigInt.from(1_095_000),
    spendableBalance: BigInt.from(1_000_000),
    totalBalance: BigInt.from(1_000_000),
    phase: 'scan',
  );
}

IronwoodMigrationInputs _migrationInputs({
  required String accountUuid,
  String network = 'main',
  bool isSyncing = false,
}) {
  return IronwoodMigrationInputs(
    ironwoodActiveAtTip: true,
    network: network,
    accountUuid: accountUuid,
    accountName: 'Account 1',
    profilePictureId: '1',
    hasAccountScopedData: true,
    isSyncing: isSyncing,
    isBackgroundMode: false,
    isSyncComplete: !isSyncing,
    hasSyncFailure: false,
    orchardBalance: BigInt.from(1_095_000),
    orchardPendingBalance: BigInt.zero,
    ironwoodBalance: BigInt.zero,
    ironwoodPendingBalance: BigInt.zero,
  );
}

rust_wallet.ChainUpgradeStatus _chainStatus({
  required String network,
  required int tipHeight,
  required bool ironwoodActiveAtTip,
}) {
  return rust_wallet.ChainUpgradeStatus(
    network: network,
    lightwalletdChainName: network,
    tipHeight: BigInt.from(tipHeight),
    lightwalletdReportedHeight: BigInt.from(tipHeight),
    lightwalletdEstimatedHeight: BigInt.from(tipHeight),
    lightwalletdConsensusBranchId: ironwoodActiveAtTip
        ? '37a5165b'
        : 'c8e71055',
    lightwalletdUpgradeName: '',
    lightwalletdUpgradeHeight: BigInt.zero,
    nu63ActivationHeight: BigInt.from(3_428_143),
    ironwoodActiveAtTip: ironwoodActiveAtTip,
    endpointMatchesNetwork: true,
  );
}

rust_sync.MigrationStatus _migrationStatus(
  String phase, {
  String? activeRunId,
  List<int> targetValues = const [],
  List<String> partTxids = const [],
}) {
  return rust_sync.MigrationStatus(
    phase: phase,
    activeRunId: activeRunId,
    targetValuesZatoshi: frb.Uint64List.fromList(targetValues),
    preparedNoteCount: 0,
    denominationConfirmationCount: 0,
    denominationConfirmationTarget: 0,
    denominationSplitCompletedCount: 0,
    denominationSplitTotalCount: 0,
    pendingTxCount: 0,
    broadcastedTxCount: 0,
    confirmedTxCount: 0,
    totalCount: targetValues.length,
    signedChildPcztCount: 0,
    pendingSplitStageCount: 0,
    canAbandon: false,
    signingBatchLimit: 0,
    scheduleMeanDelayBlocks: 144,
    scheduleMaxDelayBlocks: 576,
    scheduledBroadcasts: const [],
    parts: [
      for (var index = 0; index < partTxids.length; index++)
        rust_sync.MigrationPartStatus(
          partIndex: index,
          valueZatoshi: BigInt.from(targetValues[index]),
          state: rust_sync.MigrationPartState.completed,
          txidHex: partTxids[index],
          confirmationCount: 10,
          confirmationTarget: 10,
        ),
    ],
  );
}

class _FakeIronwoodActivationStore implements IronwoodActivationStore {
  final _activeNetworks = <String>{};

  @override
  Future<bool> isActiveSeen(String network) async {
    return _activeNetworks.contains(network);
  }

  @override
  Future<void> markActiveSeen(String network) async {
    _activeNetworks.add(network);
  }
}

class _FakeCompletionStore implements IronwoodMigrationCompletionStore {
  _FakeCompletionStore({Set<String>? seenKeys, this.seesEverything = false})
    : _seenKeys = seenKeys ?? <String>{};

  final Set<String> _seenKeys;
  final bool seesEverything;

  @override
  Future<bool> isSeen({
    required String network,
    required String accountUuid,
    required String completionId,
  }) async {
    return seesEverything ||
        _seenKeys.contains(
          _completionSeenKey(network, accountUuid, completionId),
        );
  }

  @override
  Future<void> markSeen({
    required String network,
    required String accountUuid,
    required String completionId,
  }) async {
    _seenKeys.add(_completionSeenKey(network, accountUuid, completionId));
  }
}

String _completionSeenKey(
  String network,
  String accountUuid,
  String completionId,
) => '$network|$accountUuid|$completionId';
