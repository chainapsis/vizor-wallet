import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/storage/app_secure_store.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/pending_activity_evidence_provider.dart';
import '../../../providers/rpc_endpoint_provider.dart';
import '../../../providers/sync_provider.dart';
import '../../../rust/api/sync.dart' as rust_sync;
import '../models/pool_crossing.dart';
import '../services/pool_migration_service.dart';
import 'note_recovery_provider.dart';

/// What the active account can do about a closing pool.
class PoolMigrationOffer {
  const PoolMigrationOffer({
    required this.amount,
    required this.plan,
    this.paused = false,
  }) : confirming = false;

  PoolMigrationOffer.of(PoolMigrationPlan plan, {this.paused = false})
    : amount = plan.heldZatoshi,
      confirming = plan.batches.isEmpty,
      plan = plan.batches.isEmpty ? null : plan;

  /// What the pool still holds. Home shows it nowhere else.
  final BigInt amount;

  /// The move it can make now, or null while a refused one holds the notes or
  /// the last key switch is [confirming].
  final PoolMigrationPlan? plan;
  final bool confirming;

  /// Whether a node said the pool is frozen, and no move was mined since.
  final bool paused;
}

/// The move to offer on Home, or null when there is nothing to move.
///
/// A pause never hides the offer: one server's word does not prove that the
/// pool is closed, and someone told it is closed would miss the time left.
final poolMigrationOfferProvider =
    Provider.family<PoolMigrationOffer?, PoolCrossing>((ref, crossing) {
      final account = _watchActiveAccount(ref);
      final offered = ref.watch(_offeredPlanProvider(crossing)).value;
      final plan = offered?.accountUuid == account ? offered : null;
      final pause = ref.watch(poolPauseProvider(crossing)).value;
      final refused = activityTxidKey(pause?.txid ?? '');
      final held = _watchMoves(
        ref,
        crossing,
        (moves) => moves
            .where(
              (move) =>
                  activityTxidKey(move.txidHex) == refused &&
                  move.minedHeight == BigInt.zero &&
                  !move.expiredUnmined,
            )
            .fold(BigInt.zero, (sum, move) => sum + move.displayAmount),
      );
      if (held > BigInt.zero) {
        return PoolMigrationOffer(
          amount: held + (plan?.heldZatoshi ?? BigInt.zero),
          plan: null,
          paused: true,
        );
      }
      return plan == null
          ? null
          : PoolMigrationOffer.of(plan, paused: pause != null);
    });

/// The move to open for a payment of this amount that needs a key switch
/// first, or null when the account can't make it now. It can't yet while the
/// last one is confirming.
final keySwitchBeforePaymentProvider = Provider.autoDispose
    .family<({PoolCrossing? move, bool confirming}), BigInt>((ref, amount) {
      final account = _watchActiveAccount(ref);
      final crossing = ref.watch(
        syncProvider.select(
          (value) => PoolCrossing.keySwitchBefore(
            amount,
            (value.value ?? SyncState()).scopedToAccount(account),
          ),
        ),
      );
      final offer = ref.watch(poolMigrationOfferProvider(crossing));
      return (
        move: offer?.plan == null ? null : crossing,
        confirming: offer?.confirming ?? false,
      );
    });

/// What the active account holds in the source when its hardware wallet can't
/// sign the move, so the funds can only be named.
final unmovablePoolBalanceProvider = Provider.family<BigInt?, PoolCrossing>((
  ref,
  crossing,
) {
  final holder = ref.watch(
    accountProvider.select((state) {
      final account = state.value?.activeAccount;
      return account == null
          ? null
          : (uuid: account.uuid, signer: account.hardwareSignerKind);
    }),
  );
  if (holder == null) return null;
  final balance = ref.watch(
    syncProvider.select((value) {
      final sync = (value.value ?? SyncState()).scopedToAccount(holder.uuid);
      return crossing.movableBy(holder.signer, sync)
          ? BigInt.zero
          : crossing.spendable(sync) + crossing.pending(sync);
    }),
  );
  return balance > BigInt.zero ? balance : null;
});

/// The plan the user approves, read once a running sync has finished.
final poolMigrationReviewPlanProvider = FutureProvider.autoDispose
    .family<PoolMigrationPlan, PoolCrossing>((ref, crossing) async {
      final account = _watchActiveAccount(ref);
      if (account == null) throw StateError('No active account is selected.');
      final service = ref.watch(poolMigrationServiceProvider);
      final plan = await service.reviewPlan(account, crossing);
      if (!ref.mounted || !plan.batches.any((b) => b.needsNoteRecovery)) {
        return plan;
      }
      if (!ref.read(syncProvider.notifier).canPrepareNotes) {
        throw const NoteRecoveryUnavailable();
      }
      await ref.read(noteRecoveryProvider.notifier).prepare(crossing);
      // Scan, account and fee state may have changed while downloading.
      if (!ref.mounted) throw const NoteRecoveryUnavailable();
      return service.reviewPlan(account, crossing);
    }, retry: (_, _) => null);

// Functions, not providers: only Home's banner would listen to those. Changed
// while another page covers Home, a provider that two of the ones above share
// wakes the second in the middle of the build that shows Home again.

String? _watchActiveAccount(Ref ref) => ref.watch(
  accountProvider.select((state) => state.value?.activeAccountUuid),
);

/// Something about the active account's moves among its recent transactions,
/// newest first.
T _watchMoves<T>(
  Ref ref,
  PoolCrossing crossing,
  T Function(Iterable<rust_sync.TransactionInfo> moves) select,
) {
  final account = _watchActiveAccount(ref);
  return ref.watch(
    syncProvider.select((value) {
      final sync = (value.value ?? SyncState()).scopedToAccount(account);
      return select(sync.recentTransactions.where(crossing.matches));
    }),
  );
}

final _offeredPlanProvider =
    AsyncNotifierProvider.family<
      _OfferedPlanNotifier,
      PoolMigrationPlan?,
      PoolCrossing
    >(_OfferedPlanNotifier.new);

class _OfferedPlanNotifier extends AsyncNotifier<PoolMigrationPlan?> {
  _OfferedPlanNotifier(this.crossing);

  final PoolCrossing crossing;

  @override
  Future<PoolMigrationPlan?> build() async {
    final previous = state.value;
    final account = _watchActiveAccount(ref);
    final sync = ref.watch(
      syncProvider.select((value) {
        final sync = (value.value ?? SyncState()).scopedToAccount(account);
        return (
          loaded: sync.hasBalanceData,
          spendable: crossing.spendable(sync),
          pending: crossing.pending(sync),
          // A key switch of one pool holds back the other's.
          oldFunds: crossing.switchesKeys
              ? (sync.orchardBalance, sync.oldKeys)
              : null,
          // A first scan or a rescan can make spent notes look spendable.
          scanned: sync.isSyncComplete || sync.startedFromCompletedSync,
          syncing: sync.isSyncing,
        );
      }),
    );
    if (account == null) return null;
    // New blocks make the balance pending for a moment. Keep the offer then,
    // so it does not blink on every block.
    final held = previous?.accountUuid == account ? previous : null;
    if (!sync.loaded) return held;
    if (sync.spendable + sync.pending == BigInt.zero) return null;
    if (!sync.scanned) return held;
    final plan = await ref
        .watch(poolMigrationServiceProvider)
        .readPlan(account, crossing);
    if (plan.batches.isNotEmpty || plan.keySwitches != null) return plan;
    return sync.syncing ? held : null;
  }
}

/// A node's refusal of a move because the pool is frozen.
typedef PoolPause = ({int height, String? txid});

/// The last such refusal, or null once a move has been mined since. Kept per
/// network across launches; a wallet reset clears it.
///
/// Acceptance by a server does not clear it: a node that has not adopted the
/// freeze still takes the transaction, which then expires.
final poolPauseProvider =
    AsyncNotifierProvider.family<PoolPauseNotifier, PoolPause?, PoolCrossing>(
      PoolPauseNotifier.new,
    );

class PoolPauseNotifier extends AsyncNotifier<PoolPause?> {
  PoolPauseNotifier(this.crossing, {AppSecureStore? store})
    : _store = store ?? AppSecureStore.instance;

  final PoolCrossing crossing;
  final AppSecureStore _store;

  String get _key =>
      'zcash_pool_paused_at_${crossing.sourcePool}_' // l10n-ignore: storage key
      '${ref.read(rpcEndpointProvider).networkName}';

  @override
  Future<PoolPause?> build() async {
    final minedHeight = _watchMoves(
      ref,
      crossing,
      (moves) => moves.fold(
        0,
        (height, move) => math.max(height, move.minedHeight.toInt()),
      ),
    );
    final saved = (await _store.readPlain(_key) ?? '').split(' ');
    final height = int.tryParse(saved.first);
    if (height == null) return null;
    if (minedHeight <= height) {
      return (height: height, txid: saved.elementAtOrNull(1));
    }
    await _store.writePlain(_key, '');
    return null;
  }

  /// Records that [txid] was refused when the chain was at [height].
  Future<void> report(int height, String? txid) async {
    state = AsyncData((height: height, txid: txid));
    await _store.writePlain(_key, '$height ${txid ?? ''}'.trimRight());
  }
}
