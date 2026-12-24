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
import '../../send/services/send_flow.dart';
import '../models/ironwood_migration_presentation.dart';
import '../models/pool_crossing.dart';
import '../providers/pool_migration_provider.dart';
import '../services/pool_migration_service.dart';
import '../widgets/pool_migration_text.dart';

/// Sends one proposed transaction; `runSendBroadcast` outside tests.
typedef PoolMigrationBroadcast =
    Future<SendBroadcastOutcome> Function({
      required WidgetRef ref,
      required AppLocalizations l10n,
      required SendReviewArgs args,
      KeystoneBroadcastArgs? keystone,
      LedgerBroadcastArgs? ledger,
      required Future<bool> Function() confirmSaplingParamsDownload,
      Future<bool> Function()? shouldAbort,
    });

/// Whether the account can move the funds in parts over time instead.
enum PoolMigrationPrivateWay {
  none,
  offered,

  /// The crossing has one, but the account's device cannot sign it.
  unsupported,
}

enum PoolMigrationPhase {
  /// Nothing was sent yet.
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
    required this.tradeoffTitle,
    required this.tradeoff,
    required this.privateWay,
    required this.message,
    required this.step,
    required this.action,
    required this.onAction,
  });

  final String amount;
  final String fee;
  final String completion;

  /// What the move gives away.
  final String tradeoffTitle;
  final String tradeoff;
  final PoolMigrationPrivateWay privateWay;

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

  /// Has the account's device sign [args]. Returns the [KeystoneBroadcastArgs]
  /// or [LedgerBroadcastArgs] to send, or null when the user cancelled.
  Future<Object?> signOnDevice(HardwareSignerKind signer, SendReviewArgs args);

  /// Called once, when the run stops while the screen is still open, unless
  /// the user stopped it on the device.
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
    final isLedger = ref.watch(
      accountProvider.select(
        (state) => state.value?.activeAccount?.isLedger ?? false,
      ),
    );
    final hasPrivateWay = crossing.hasPrivateWay;
    return PoolMigrationReview(
      amount: amount,
      fee: plan == null || empty
          ? placeholder
          : ZecAmount.fromZatoshi(plan.feeZatoshi).fee.toString(),
      completion: ironwoodImmediateMigrationCompletionEstimate(
        l10n,
        ref.watch(blockSpacingProvider).fromTip(tip),
      ),
      tradeoffTitle: hasPrivateWay
          ? l10n.migrationImmediateTradeoffTitle
          : l10n.poolMigrationPublicTitle,
      tradeoff: total > 1
          ? l10n.poolMigrationPublicBodyMany('$total')
          : hasPrivateWay
          ? l10n.migrationImmediateTradeoffBody(
              amount,
              l10n.migrationImmediateTradeoffHighlight,
            )
          : l10n.poolMigrationPublicBody(amount),
      privateWay: !hasPrivateWay
          ? PoolMigrationPrivateWay.none
          : isLedger
          ? PoolMigrationPrivateWay.unsupported
          : PoolMigrationPrivateWay.offered,
      message: switch (phase) {
        PoolMigrationPhase.queued => l10n.poolMigrationQueued,
        PoolMigrationPhase.paused => l10n.poolMigrationRefused(crossing.from),
        PoolMigrationPhase.failed when _reason != null => _reason,
        _ when empty => l10n.poolMigrationNothing(crossing.from),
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
    final signer = ref
        .read(accountProvider.notifier)
        .hardwareSignerKindForAccount(plan.accountUuid);
    for (final batch in plan.batches) {
      final SendReviewArgs args;
      try {
        args = await service.proposeBatch(plan, batch);
      } catch (error) {
        log('PoolMigration: could not propose a batch: $error');
        _end(PoolMigrationPhase.failed, poolMigrationErrorText(l10n, error));
        return;
      }
      Future<void> release() => discardSendProposal(
        proposalId: args.proposalId,
        sendFlowId: args.sendFlowId,
        logContext: 'PoolMigration',
        syncNotifier: sync,
        accountUuid: args.proposalAccountUuid,
      );
      if (!mounted) return release();
      Object? signed;
      if (signer != null) {
        signed = await signOnDevice(signer, args);
        // Closed with this page, the signer released the notes itself, or kept
        // them for a Ledger transaction it was saving.
        if (!mounted) return;
        if (signed == null) {
          await release();
          _end(PoolMigrationPhase.review);
          return;
        }
      }
      final outcome = await broadcast(
        ref: ref,
        l10n: l10n,
        args: args,
        keystone: signed is KeystoneBroadcastArgs ? signed : null,
        ledger: signed is LedgerBroadcastArgs ? signed : null,
        confirmSaplingParamsDownload: confirmSaplingParamsDownload,
        shouldAbort: () async => !mounted,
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
          return;
      }
    }
    _end(PoolMigrationPhase.sent);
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
    if (phase != PoolMigrationPhase.review) runEnded();
  }
}
