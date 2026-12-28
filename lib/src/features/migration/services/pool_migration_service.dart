import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/storage/wallet_paths.dart';
import '../../../core/zcash/network_upgrade_hold.dart';
import '../../../providers/rpc_endpoint_failover_provider.dart';
import '../../../providers/sync_provider.dart';
import '../../../rust/api/pool_migration.dart' as rust_pool;
import '../../send/services/send_flow.dart';
import '../models/pool_crossing.dart';

/// The transactions of a move, in sending order.
class PoolMigrationPlan {
  const PoolMigrationPlan({
    required this.crossing,
    required this.accountUuid,
    required this.batches,
  });

  final PoolCrossing crossing;
  final String accountUuid;
  final List<rust_pool.PoolMigrationBatch> batches;

  /// What leaves the source, fees included.
  BigInt get inputZatoshi =>
      batches.fold(BigInt.zero, (sum, batch) => sum + batch.inputZatoshi);

  BigInt get feeZatoshi =>
      batches.fold(BigInt.zero, (sum, batch) => sum + batch.feeZatoshi);

  /// What arrives.
  BigInt get receivedZatoshi => inputZatoshi - feeZatoshi;

  /// What anyone can read off the blockchain.
  BigInt get publicZatoshi =>
      batches.fold(BigInt.zero, (sum, batch) => sum + batch.publicZatoshi);
}

final poolMigrationServiceProvider = Provider<PoolMigrationService>(
  PoolMigrationService.new,
);

/// Plans a one-step move and proposes its transactions.
/// `runSendBroadcast` sends each proposal, as it does for a payment.
class PoolMigrationService {
  PoolMigrationService(this._ref);

  final Ref _ref;

  String get _network =>
      _ref.read(rpcEndpointFailoverProvider).current.networkName;

  /// The plan as the wallet database stands, for display.
  Future<PoolMigrationPlan> readPlan(
    String accountUuid,
    PoolCrossing crossing,
  ) async => PoolMigrationPlan(
    crossing: crossing,
    accountUuid: accountUuid,
    batches: await rust_pool.getPoolMigrationPlan(
      dbPath: await getWalletDbPath(),
      network: _network,
      accountUuid: accountUuid,
      crossing: crossing.id,
    ),
  );

  /// The plan to approve. Waits for a running sync to finish, and throws when
  /// it does not in time.
  Future<PoolMigrationPlan> reviewPlan(
    String accountUuid,
    PoolCrossing crossing,
  ) => _ref
      .read(syncProvider.notifier)
      .runWithAuthoritativeSpendable(
        accountUuid: accountUuid,
        operation: () => readPlan(accountUuid, crossing),
      );

  /// Reserves the notes of [batch], which must come next in [plan]. Throws if
  /// the balance no longer matches it. The caller broadcasts the result or
  /// releases it with `discardSendProposal`.
  Future<SendReviewArgs> proposeBatch(
    PoolMigrationPlan plan,
    rust_pool.PoolMigrationBatch batch,
  ) async {
    final sendFlowId = newSendFlowId();
    final sync = _ref.read(syncProvider).value ?? SyncState();
    final proposal = await _ref
        .read(syncProvider.notifier)
        .runWithAuthoritativeSpendable(
          accountUuid: plan.accountUuid,
          operation: () async => rust_pool.proposePoolMigrationBatch(
            dbPath: await getWalletDbPath(),
            network: _network,
            accountUuid: plan.accountUuid,
            crossing: plan.crossing.id,
            sendFlowId: sendFlowId,
            approvedInputZatoshi: batch.inputZatoshi,
            approvedFeeZatoshi: batch.feeZatoshi,
          ),
        );
    return SendReviewArgs(
      proposalId: proposal.proposalId,
      sendFlowId: sendFlowId,
      proposalAccountUuid: plan.accountUuid,
      // A move pays the account's own change address, so it has no recipient.
      address: '',
      addressType: 'unified',
      amountZatoshi: batch.inputZatoshi - batch.feeZatoshi,
      feeZatoshi: batch.feeZatoshi,
      needsSaplingParams: plan.crossing.needsSaplingParams(
        sync.scopedToAccount(plan.accountUuid),
      ),
      flowKind: SendFlowKind.poolMigration,
    );
  }
}

/// Why a plan could not be read or a batch could not be proposed.
String poolMigrationErrorText(AppLocalizations l10n, Object error) {
  final upgradeHold = networkUpgradeHoldMessage(l10n, error);
  if (upgradeHold != null) return upgradeHold;
  final text = error.toString();
  if (text.contains('POOL_MIGRATION_PLAN_CHANGED')) {
    return l10n.migrationErrorPlanChanged;
  }
  return sendNeedsWalletSync(text)
      ? l10n.migrationErrorWaitForSync
      : l10n.migrationErrorStart;
}
