import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/formatting/zec_amount.dart';
import 'package:zcash_wallet/src/core/storage/wallet_paths.dart';
import 'package:zcash_wallet/src/features/migration/models/pool_crossing.dart';
import 'package:zcash_wallet/src/features/migration/services/pool_migration_service.dart';
import 'package:zcash_wallet/src/providers/chain_upgrade_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;

const _crossingId = String.fromEnvironment(
  'ZCASH_E2E_CROSSING',
  defaultValue: 'orchard_to_ironwood',
);

/// The move the chain was funded for.
final oneStepCrossing = PoolCrossing.values.firstWhere(
  (crossing) => crossing.id == _crossingId,
);

bool syncedTo(ProviderContainer container, int height) {
  final sync = container.read(syncProvider).value;
  return sync?.isSyncing == false &&
      sync?.isSyncComplete == true &&
      (sync?.scannedHeight ?? 0) >= height;
}

bool ironwoodActive(ProviderContainer container) =>
    container.read(chainUpgradeStatusProvider).value?.ironwoodActiveAtTip ==
    true;

/// How Home shows what arrived.
String shownBalance(PoolMigrationPlan plan) =>
    ZecAmount.fromZatoshi(plan.receivedZatoshi).compactBalance.amountText;

/// The source pool is empty, Ironwood holds the rest less the fee the user
/// approved, and every transaction is in the history as a migration.
Future<void> expectMovedEverything(
  PoolMigrationPlan plan,
  String accountUuid,
) async {
  final dbPath = await getWalletDbPath();
  final balance = await rust_sync.getBalance(
    dbPath: dbPath,
    network: 'regtest',
    accountUuid: accountUuid,
  );
  expect(balance.ironwood, plan.receivedZatoshi);
  expect(switch (plan.crossing) {
    PoolCrossing.orchardToIronwood =>
      balance.orchard + balance.orchardPending + balance.orchardLocked,
    PoolCrossing.saplingToIronwood => balance.sapling + balance.saplingPending,
    PoolCrossing.orchardToNewKeys ||
    PoolCrossing.ironwoodToNewKeys => fail('This chain stops before NU9'),
  }, BigInt.zero);
  final moves = (await rust_sync.getTransactionHistory(
    dbPath: dbPath,
    network: 'regtest',
    limit: 100,
    accountUuid: accountUuid,
  )).where(plan.crossing.matches).toList();
  expect(moves, hasLength(plan.batches.length));
  expect(moves.every((move) => move.minedHeight > BigInt.zero), isTrue);
  expect(
    moves.fold(BigInt.zero, (sum, move) => sum + move.fee),
    plan.feeZatoshi,
  );
}
