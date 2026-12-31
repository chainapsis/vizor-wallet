import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/zcash/block_spacing.dart';
import '../core/zcash/spendable_wait.dart';
import '../features/migration/providers/ironwood_migration_announcement_provider.dart';
import '../features/send/models/send_funding.dart';
import 'account_provider.dart';
import 'block_spacing_provider.dart';
import 'sync_provider.dart';

typedef _Waiting = ({
  BigInt availableNow,
  BigInt ironwood,
  BigInt? vault,
  BigInt orchardLocked,
  BigInt ironwoodLocked,
  bool migrating,
  PendingSpendable pending,
  int scannedHeight,
  BlockSpacing spacing,
});

/// [accountUuid]'s spendable balance with the funds the wallet reported as
/// waiting on confirmations in the same balance read.
///
/// Null without a balance read this session, and after a failed sync, which
/// no longer follows the chain tip the waits are counted to.
final _waitingProvider = Provider.autoDispose.family<_Waiting?, String?>((
  ref,
  accountUuid,
) {
  if (accountUuid == null) return null;
  final sync = ref.watch(
    syncProvider.select((value) {
      final sync = (value.value ?? SyncState()).scopedToAccount(accountUuid);
      return (
        readable:
            sync.hasBalanceData && sync.failure == null && sync.error == null,
        availableNow: sync.spendableBalance,
        ironwood: sync.ironwoodBalance,
        vault: sync.hasQuantumSafeBalanceData ? sync.quantumSafeBalance : null,
        orchardLocked: sync.orchardLockedBalance,
        ironwoodLocked: sync.ironwoodLockedBalance,
        pending: sync.pendingSpendable,
        scannedHeight: sync.scannedHeight,
      );
    }),
  );
  if (!sync.readable) return null;
  final migration = ref.watch(ironwoodHomeMigrationPresentationProvider);
  return (
    migrating:
        migration.mode == IronwoodHomeMigrationCtaMode.resume &&
        migration.accountUuid == accountUuid,
    ironwood: sync.ironwood,
    vault: sync.vault,
    orchardLocked: sync.orchardLocked,
    ironwoodLocked: sync.ironwoodLocked,
    availableNow: sync.availableNow,
    pending: sync.pending,
    scannedHeight: sync.scannedHeight,
    spacing: ref.watch(blockSpacingProvider),
  );
});

/// Preserve the original provider and its overrides for ordinary sends.
final spendableWaitProvider = Provider.autoDispose
    .family<SpendableWait?, String?>(
      (ref, accountUuid) =>
          ref.watch(_fundingWaitProvider((accountUuid, SendFunding.shielded))),
    );

Provider<SpendableWait?> waitForFunding(
  String? accountUuid,
  SendFunding funding,
) => funding == SendFunding.shielded
    ? spendableWaitProvider(accountUuid)
    : _fundingWaitProvider((accountUuid, funding));

final _fundingWaitProvider = Provider.autoDispose
    .family<SpendableWait?, (String?, SendFunding)>((ref, key) {
      final (accountUuid, funding) = key;
      final waiting = ref.watch(_waitingProvider(accountUuid));
      if (waiting == null) return null;
      final available = switch (funding) {
        SendFunding.shielded => waiting.migrating ? null : waiting.availableNow,
        SendFunding.ironwood => waiting.ironwood,
        SendFunding.vault => waiting.vault,
      };
      if (available == null) return null;
      final reserved = switch (funding) {
        SendFunding.shielded => waiting.orchardLocked + waiting.ironwoodLocked,
        SendFunding.ironwood => waiting.ironwoodLocked,
        SendFunding.vault => BigInt.zero,
      };
      return spendableWaitOf(
        availableNow: available,
        pending: waiting.pending.wherePool(
          (pool) => switch (funding) {
            SendFunding.shielded => pool == 'orchard' || pool == 'ironwood',
            SendFunding.ironwood => pool == 'ironwood',
            SendFunding.vault => pool == 'quantum_safe',
          },
        ),
        reserved: reserved,
        scannedHeight: waiting.scannedHeight,
        spacing: waiting.spacing,
      );
    });

/// [accountUuid]'s mined receipts that cannot be spent yet, by transaction id.
final receivedSpendableWaitsProvider = Provider.autoDispose
    .family<Map<String, ReceivedSpendableWait>, String?>((ref, accountUuid) {
      final waiting = ref.watch(_waitingProvider(accountUuid));
      if (waiting == null) return const {};
      return receivedSpendableWaits(
        pending: waiting.pending.wherePool(
          (pool) => pool == 'quantum_safe'
              ? waiting.vault != null
              : !waiting.migrating,
        ),
        scannedHeight: waiting.scannedHeight,
        spacing: waiting.spacing,
      );
    });

// Only consolidation receipts use change waits. A payment can contain both
// an own external receipt and internal change with different depths.
final activeConsolidationWaitsProvider = Provider.autoDispose((ref) {
  final uuid = ref.watch(
    accountProvider.select((value) => value.value?.activeAccountUuid),
  );
  final waiting = ref.watch(_waitingProvider(uuid));
  if (waiting == null) return const <String, ReceivedSpendableWait>{};
  return receivedSpendableWaits(
    changeOnly: true,
    pending: waiting.pending,
    scannedHeight: waiting.scannedHeight,
    spacing: waiting.spacing,
  );
});

final activeReceivedSpendableWaitsProvider =
    Provider.autoDispose<Map<String, ReceivedSpendableWait>>((ref) {
      final accountUuid = ref.watch(
        accountProvider.select((value) => value.value?.activeAccountUuid),
      );
      return ref.watch(receivedSpendableWaitsProvider(accountUuid));
    });
