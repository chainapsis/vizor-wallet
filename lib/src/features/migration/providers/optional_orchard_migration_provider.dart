import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/ironwood_migration_service.dart';
import 'ironwood_migration_announcement_provider.dart';

typedef OptionalOrchardMigration = ({
  IronwoodMigrationStatusRequest account,
  BigInt orchardBalance,
});

/// A completed Private run and a spendable remainder can coexist. Keep the
/// receipt in the normal status path and check for a separate plan only on
/// surfaces that can offer the optional move.
final optionalOrchardMigrationProvider =
    FutureProvider.autoDispose<OptionalOrchardMigration?>((ref) async {
      final inputs = ref.watch(ironwoodMigrationInputsProvider);
      final account = inputs.statusRequest;
      if (account == null ||
          !inputs.ironwoodActiveAtTip ||
          !inputs.hasAccountScopedData ||
          !inputs.isSyncComplete ||
          inputs.isSyncing ||
          inputs.isBackgroundMode ||
          inputs.hasSyncFailure ||
          inputs.orchardBalance <= BigInt.zero ||
          inputs.orchardPendingBalance > BigInt.zero) {
        return null;
      }

      final state = await ref.watch(ironwoodPostMigrationStateProvider.future);
      final status = state.status;
      if (!ref.mounted ||
          state.accountUuid != account.accountUuid ||
          state.network != account.network ||
          status == null ||
          status.activeRunId != null) {
        return null;
      }

      if (status.phase == kIronwoodMigrationCompletePhase &&
          status.targetValuesZatoshi.isNotEmpty) {
        final plan = await ref
            .watch(ironwoodMigrationServiceProvider)
            .immediatePlan(
              network: account.network,
              accountUuid: account.accountUuid,
            );
        if (plan == null) return null;
      } else if (status.phase != kIronwoodMigrationReadyImmediatePhase) {
        return null;
      }
      return (account: account, orchardBalance: inputs.orchardBalance);
    });
