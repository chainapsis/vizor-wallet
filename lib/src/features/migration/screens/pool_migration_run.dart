import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../main.dart' show log;
import '../../../core/formatting/zec_amount.dart';
import '../../../core/l10n/l10n.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/block_spacing_provider.dart';
import '../../../providers/sync_provider.dart';
import '../../keystone/widgets/keystone_bonsai_keys_dialog.dart';
import '../../send/services/sapling_params.dart';
import '../../send/services/send_flow.dart';
import '../../send/widgets/keystone_approval_dialog.dart';
import '../../send/widgets/vault_sign_dialog.dart';
import '../models/ironwood_migration_presentation.dart';
import '../models/pool_crossing.dart';
import '../providers/note_recovery_provider.dart';
import '../providers/pool_migration_provider.dart';
import '../services/pool_migration_service.dart';
import '../widgets/pool_migration_text.dart';

/// Sends one proposed transaction; [broadcastPoolMigration] outside tests.
typedef PoolMigrationBroadcast =
    Future<SendBroadcastOutcome> Function({
      required WidgetRef ref,
      required AppLocalizations l10n,
      required SendReviewArgs args,
      required Future<bool> Function() confirmSaplingParamsDownload,
      Future<bool> Function()? shouldAbort,
    });

/// Sends one transaction of a move. A Keystone account approves it on the
/// device first.
Future<SendBroadcastOutcome> broadcastPoolMigration({
  required WidgetRef ref,
  required AppLocalizations l10n,
  required SendReviewArgs args,
  required Future<bool> Function() confirmSaplingParamsDownload,
  Future<bool> Function()? shouldAbort,
}) async {
  final account = args.proposalAccountUuid;
  KeystoneBroadcastArgs? keystone;
  if (ref.read(accountProvider.notifier).isKeystoneAccount(account)) {
    try {
      keystone = await approveWithKeystone(ref, args);
    } catch (error) {
      log('PoolMigration: the Keystone could not be asked: $error');
      return SendBroadcastOutcome(
        phase: SendBroadcastPhase.failed,
        proposalConsumed: false,
        error: poolMigrationErrorText(l10n, error),
      );
    }
    if (keystone == null) {
      return const SendBroadcastOutcome(
        phase: SendBroadcastPhase.aborted,
        proposalConsumed: false,
      );
    }
  }
  return runSendBroadcast(
    ref: ref,
    l10n: l10n,
    args: args,
    keystone: keystone,
    confirmSaplingParamsDownload: confirmSaplingParamsDownload,
    shouldAbort: shouldAbort,
  );
}

enum PoolMigrationPhase {
  /// Nothing was sent yet, or the user cancelled on the Keystone's screen.
  review,
  moving,

  /// Every transaction was sent.
  sent,

  /// The last one is saved, but no server took it yet.
  queued,

  /// A node refused the last one because the pool is frozen.
  paused,

  /// The last one was never made.
  failed,
}

/// What the review's button does.
enum PoolMigrationAction { wait, reload, move, leave }

/// What the review shows, in words both form factors share.
class PoolMigrationReview {
  const PoolMigrationReview({
    required this.amount,
    required this.fee,
    required this.completion,
    required this.tradeoff,
    required this.message,
    required this.step,
    required this.action,
    required this.onAction,
  });

  final String amount;
  final String fee;
  final String completion;

  /// What the move makes public, or null when it is no amount.
  final String? tradeoff;

  /// Why the move cannot go on, or null.
  final String? message;

  /// Which transaction is on its way, as ` 2/3`, or empty when there is one.
  final String step;
  final PoolMigrationAction action;
  final VoidCallback? onAction;
}

/// Reviews a move out of a pool and runs it once approved, one transaction at
/// a time.
///
/// It stops at the first one a server does not take: that one may still be
/// mined, and more would only tie up more notes. Leaving the screen stops it
/// after the current one. What is left stays in the source pool, and Home
/// offers it again.
mixin PoolMigrationRun<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  PoolCrossing get crossing;
  PoolMigrationBroadcast get broadcast;
  Future<bool> confirmSaplingParamsDownload();

  /// Called once, when the run stops while the screen is still open.
  void runEnded() {}

  PoolMigrationPhase phase = PoolMigrationPhase.review;
  bool get moving => phase == PoolMigrationPhase.moving;

  /// Whether the run holds notes that no server took, so a retry has to wait.
  bool get stuck =>
      phase == PoolMigrationPhase.queued || phase == PoolMigrationPhase.paused;

  /// The plan that is running or ran.
  PoolMigrationPlan? approved;
  int _sentCount = 0;
  String? _reason;

  /// Call from build.
  PoolMigrationReview watchReview(AppLocalizations l10n) {
    final provider = poolMigrationReviewPlanProvider(crossing);
    final planAsync = ref.watch(provider);
    final blocks = ref.watch(
      noteRecoveryProvider.select((jobs) => jobs[crossing]),
    );
    final loaded = planAsync.isLoading ? null : planAsync.value;
    // A run keeps showing what was approved.
    final plan = switch (phase) {
      PoolMigrationPhase.review || PoolMigrationPhase.failed => loaded,
      _ => approved,
    };
    final empty = plan != null && plan.batches.isEmpty;
    final unreadable =
        plan == null && !planAsync.isLoading && planAsync.hasError;
    final placeholder = empty || unreadable
        ? l10n.migrationImmediateUnavailable
        : l10n.commonCalculatingEllipsis;
    final tip = ref.watch(
      syncProvider.select((sync) => sync.value?.chainTipHeight ?? 0),
    );
    final total = plan?.batches.length ?? 0;
    final action = stuck || empty
        ? PoolMigrationAction.leave
        : unreadable
        ? PoolMigrationAction.reload
        : plan == null
        ? PoolMigrationAction.wait
        : PoolMigrationAction.move;
    final amount = plan == null || empty
        ? placeholder
        : poolMigrationAmountText(ref, plan.receivedZatoshi);
    return PoolMigrationReview(
      amount: amount,
      fee: plan == null || empty
          ? placeholder
          : ZecAmount.fromZatoshi(plan.feeZatoshi).fee.toString(),
      completion: ironwoodImmediateMigrationCompletionEstimate(
        l10n,
        ref.watch(blockSpacingProvider).fromTip(tip),
      ),
      tradeoff: plan == null || plan.publicZatoshi == BigInt.zero
          ? null
          : l10n.poolMigrationPublicNote(
              poolMigrationAmountText(ref, plan.publicZatoshi),
              crossing.publicPool,
            ),
      message: switch (phase) {
        PoolMigrationPhase.queued => l10n.poolMigrationQueued,
        PoolMigrationPhase.paused => l10n.poolMigrationRefused(
          crossing.from(l10n),
        ),
        PoolMigrationPhase.failed when _reason != null => _reason,
        _ when empty => l10n.poolMigrationNothing(crossing.from(l10n)),
        _ when unreadable && planAsync.error is NoteRecoveryUnavailable =>
          l10n.poolMigrationRecoveryUnavailable,
        _ when planAsync.isLoading && blocks != null && plan == null =>
          blocks == 0
              ? l10n.poolMigrationRecoveryChecking
              : l10n.poolMigrationRecoveryBlocks(blocks),
        _ when unreadable => poolMigrationErrorText(l10n, planAsync.error!),
        PoolMigrationPhase.failed => l10n.migrationErrorStart,
        _ => null,
      },
      step: moving && total > 1 ? ' ${_sentCount + 1}/$total' : '',
      action: action,
      onAction: switch (action) {
        PoolMigrationAction.wait => null,
        PoolMigrationAction.reload => () => ref.invalidate(provider),
        PoolMigrationAction.move =>
          moving ? null : () => unawaited(_run(plan!)),
        PoolMigrationAction.leave => () => context.go('/home'),
      },
    );
  }

  Future<void> _run(PoolMigrationPlan plan) async {
    if (moving) return;
    setState(() {
      phase = PoolMigrationPhase.moving;
      approved = plan;
      _sentCount = 0;
      _reason = null;
    });
    final service = ref.read(poolMigrationServiceProvider);
    final sync = ref.read(syncProvider.notifier);
    final l10n = context.l10n;
    if (ref
        .read(accountProvider.notifier)
        .isKeystoneAccount(plan.accountUuid)) {
      // The move pays the new keys, so the wallet has to know them first.
      try {
        if (!await shareKeystoneNewKeys(context, plan.accountUuid)) {
          _end(PoolMigrationPhase.review);
          return;
        }
      } catch (error) {
        log('PoolMigration: the Keystone could not share its keys: $error');
        _end(PoolMigrationPhase.failed, poolMigrationErrorText(l10n, error));
        return;
      }
    }
    for (final batch in plan.batches) {
      final SendReviewArgs args;
      try {
        args = await service.proposeBatch(plan, batch);
      } catch (error) {
        log('PoolMigration: could not propose a batch: $error');
        _end(PoolMigrationPhase.failed, poolMigrationErrorText(l10n, error));
        return;
      }
      VaultSignedReview? signed;
      Future<bool> release() => discardSendProposal(
        payment: signed?.payment,
        proposalId: args.proposalId,
        sendFlowId: args.sendFlowId,
        logContext: 'PoolMigration',
        syncNotifier: sync,
        accountUuid: args.proposalAccountUuid,
      );
      bool current() =>
          mounted &&
          ref.read(accountProvider).value?.activeAccountUuid ==
              args.proposalAccountUuid;
      if (!current()) {
        await release();
        _end(PoolMigrationPhase.failed);
        return;
      }
      final account = ref.read(accountProvider).value?.activeAccount;
      final state = (ref.read(syncProvider).value ?? SyncState())
          .scopedToAccount(account?.uuid);
      if (account == null ||
          !crossing.movableBy(account.hardwareSignerKind, state)) {
        await release();
        _end(PoolMigrationPhase.failed);
        return;
      }
      if (account.isVaultSigner) {
        // Resolve the download before the user approves this batch on Vault.
        if (args.needsSaplingParams) {
          final error = await _prepareVaultParams(l10n, current);
          if (error != null || !current()) {
            await release();
            _end(PoolMigrationPhase.failed, error);
            return;
          }
        }
        try {
          final result = await prepareSendStatus(
            ref,
            args,
            account.hardwareSignerKind,
          );
          if (result is VaultSignedReview) signed = result;
        } catch (_) {
          await release();
          _end(PoolMigrationPhase.failed);
          return;
        }
        if (signed == null || !current()) {
          final released = await release();
          if (!mounted) return;
          if (!released || !current()) {
            _end(PoolMigrationPhase.failed);
          } else {
            setState(() => phase = PoolMigrationPhase.review);
            ref.invalidate(poolMigrationReviewPlanProvider(crossing));
          }
          return;
        }
      }
      final outcome = await broadcast(
        ref: ref,
        l10n: l10n,
        args: signed ?? args,
        confirmSaplingParamsDownload: confirmSaplingParamsDownload,
        shouldAbort: () async => !current(),
      );
      if (!outcome.proposalConsumed) await release();
      if (!mounted) return;
      switch (outcome.phase) {
        case SendBroadcastPhase.succeeded:
          setState(() => _sentCount++);
        case SendBroadcastPhase.pendingBroadcast
            when outcome.frozenPool == crossing.sourcePool:
          final height = ref.read(syncProvider).value?.chainTipHeight ?? 0;
          unawaited(
            ref
                .read(poolPauseProvider(crossing).notifier)
                .report(height, outcome.txid),
          );
          _end(PoolMigrationPhase.paused);
          return;
        case SendBroadcastPhase.pendingBroadcast:
          _end(PoolMigrationPhase.queued);
          return;
        case SendBroadcastPhase.failed:
          _end(PoolMigrationPhase.failed, outcome.error);
          return;
        case SendBroadcastPhase.aborted:
          // The user cancelled on the Keystone's screen, or left the account.
          _end(
            current() ? PoolMigrationPhase.review : PoolMigrationPhase.failed,
          );
          return;
      }
    }
    _end(PoolMigrationPhase.sent);
  }

  Future<String?> _prepareVaultParams(
    AppLocalizations l10n,
    bool Function() current,
  ) async {
    try {
      final params = await loadSaplingParamsStatus();
      if (params.complete || !current()) return null;
      if (!await confirmSaplingParamsDownload()) {
        return l10n.sendBroadcastCancelledBeforeParams;
      }
      if (!current()) return null;
      await downloadMissingSaplingParams(
        params,
        log: (message) => log('PoolMigration: $message'),
      );
      if ((await loadSaplingParamsStatus()).complete) return null;
    } catch (error) {
      log('PoolMigration: preparing proving parameters failed: $error');
    }
    return l10n.commonProvingParamsFailed;
  }

  void _end(PoolMigrationPhase phase, [String? reason]) {
    if (!mounted) return;
    setState(() {
      this.phase = phase;
      _reason = reason;
    });
    // What is left to move, and what it costs, may have changed.
    if (phase == PoolMigrationPhase.failed ||
        phase == PoolMigrationPhase.review) {
      ref.invalidate(poolMigrationReviewPlanProvider(crossing));
    }
    runEnded();
  }
}
