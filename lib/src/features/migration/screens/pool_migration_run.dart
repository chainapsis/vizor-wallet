import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../main.dart' show log;
import '../../../core/formatting/zec_amount.dart';
import '../../../core/l10n/l10n.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/block_spacing_provider.dart';
import '../../../providers/signer_capabilities.dart';
import '../../../providers/sync_provider.dart';
import '../../send/screens/keystone_send_scan_screen.dart'
    show keystoneSigningTimeText;
import '../../send/services/sapling_params.dart';
import '../../send/services/send_flow.dart';
import '../../send/widgets/keystone_approval_dialog.dart';
import '../../send/widgets/vault_sign_dialog.dart';
import '../models/ironwood_migration_presentation.dart';
import '../models/pool_crossing.dart';
import '../providers/note_recovery_provider.dart';
import '../providers/optional_orchard_migration_provider.dart';
import '../providers/pool_migration_provider.dart';
import '../services/pool_migration_service.dart';
import '../widgets/optional_orchard_migration.dart';
import '../widgets/pool_migration_text.dart';

/// Sends one proposed transaction; [runSendBroadcast] outside tests.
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

/// Leaves the pages of a move that is out for the page that opened them, Home
/// or a payment that waited for it.
void closePoolMigration(BuildContext context) {
  // The review, and then its introduction.
  if (context.canPop()) context.pop();
  context.canPop() ? context.pop() : context.go('/home');
}

enum PoolMigrationPhase {
  /// Nothing was sent yet, or the user cancelled on the device's screen.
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
    required this.signingTime,
    required this.tradeoffTitle,
    required this.tradeoff,
    required this.privateWay,
    required this.immediateOnly,
    required this.message,
    required this.step,
    required this.action,
    required this.onAction,
  });

  final String amount;
  final String fee;
  final String completion;

  /// How long approving it takes, or null when that takes no while.
  final String? signingTime;

  /// What the move makes public, or null when it is no amount. A crossing with
  /// a private way puts a title over it.
  final String? tradeoffTitle;
  final String? tradeoff;
  final PoolMigrationPrivateWay privateWay;

  /// The Orchard remainder is too small to start another Private run.
  final bool immediateOnly;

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
/// after the current one. Any unspent notes remain in the source pool.
mixin PoolMigrationRun<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  PoolCrossing get crossing;
  PoolMigrationBroadcast get broadcast;
  Future<bool> confirmSaplingParamsDownload();

  /// Has the account's device sign [args]. Returns the [KeystoneBroadcastArgs]
  /// or [LedgerBroadcastArgs] to send, or null when the user cancelled. A key
  /// switch goes through [approveWithKeystone] instead.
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
    final blocks = ref.watch(
      noteRecoveryProvider.select((jobs) => jobs[crossing]),
    );
    final origin = crossing.hasPrivateWay
        ? OrchardSettingsEntry.reviewAccount(context)
        : null;
    final planAsync = OrchardSettingsEntry.reviewPlan(
      ref,
      origin,
      ref.watch(provider),
    );
    final loaded = planAsync.isLoading ? null : planAsync.value;
    // A run keeps showing what was approved.
    final plan = switch (phase) {
      PoolMigrationPhase.review || PoolMigrationPhase.failed => loaded,
      _ => approved,
    };
    final empty =
        plan?.batches.isEmpty ?? (!planAsync.isLoading && !planAsync.hasError);
    final funds = watchPoolCrossingFunds(ref, crossing);
    final unreadable =
        plan == null && !planAsync.isLoading && planAsync.hasError;
    final placeholder = empty || unreadable
        ? l10n.migrationImmediateUnavailable
        : l10n.commonCalculatingEllipsis;
    final tip = ref.watch(
      syncProvider.select((sync) => sync.value?.chainTipHeight ?? 0),
    );
    final total = plan?.batches.length ?? 0;
    final signingTime = plan?.batches.firstOrNull?.keystoneSigningTime;
    final signer = ref.watch(
      accountProvider.select(
        (accounts) => accounts.value?.activeAccount?.hardwareSignerKind,
      ),
    );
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
    final account = ref.watch(
      accountProvider.select((state) => state.value?.activeAccount),
    );
    final hasPrivateWay = crossing.hasPrivateWay;
    final immediateOnly = origin != null;
    final privateAllowed =
        hasPrivateWay &&
        !immediateOnly &&
        account != null &&
        ref.watch(
              signerRefusalProvider((
                account.uuid,
                SignerCapability.ironwoodMigrationPrivate,
              )),
            ) ==
            null;
    return PoolMigrationReview(
      amount: amount,
      fee: plan == null || empty
          ? placeholder
          : ZecAmount.fromZatoshi(plan.feeZatoshi).fee.toString(),
      completion: ironwoodImmediateMigrationCompletionEstimate(
        l10n,
        ref.watch(blockSpacingProvider).fromTip(tip),
      ),
      signingTime: signingTime == null || signer != HardwareSignerKind.keystone
          ? null
          : keystoneSigningTimeText(l10n, signingTime, approvals: total),
      tradeoffTitle: hasPrivateWay
          ? l10n.migrationImmediateTradeoffTitle
          : null,
      tradeoff: hasPrivateWay
          ? total > 1
                ? l10n.poolMigrationPublicBodyMany('$total')
                : l10n.migrationImmediateTradeoffBody(
                    amount,
                    l10n.migrationImmediateTradeoffHighlight,
                  )
          : plan == null || plan.publicZatoshi == BigInt.zero
          ? null
          : l10n.poolMigrationPublicNote(
              poolMigrationAmountText(ref, plan.publicZatoshi),
              funds.from(l10n),
            ),
      immediateOnly: immediateOnly,
      privateWay: !hasPrivateWay || immediateOnly
          ? PoolMigrationPrivateWay.none
          : privateAllowed
          ? PoolMigrationPrivateWay.offered
          : account?.isLedger == true
          ? PoolMigrationPrivateWay.unsupported
          : PoolMigrationPrivateWay.none,
      message: switch (phase) {
        PoolMigrationPhase.queued => l10n.poolMigrationQueued,
        PoolMigrationPhase.paused => l10n.poolMigrationRefused(
          funds.from(l10n),
        ),
        PoolMigrationPhase.failed when _reason != null => _reason,
        _ when empty => l10n.poolMigrationNothing(funds.from(l10n)),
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
        PoolMigrationAction.reload => () {
          if (origin != null) ref.invalidate(optionalOrchardMigrationProvider);
          ref.invalidate(provider);
        },
        PoolMigrationAction.move =>
          moving
              ? null
              : () {
                  if (OrchardSettingsEntry.canStart(
                    ref,
                    origin,
                    plan!.accountUuid,
                  )) {
                    unawaited(_run(plan));
                  }
                },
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
    for (final batch in plan.batches) {
      final SendReviewArgs args;
      try {
        args = await service.proposeBatch(plan, batch);
      } catch (error) {
        log('PoolMigration: could not propose a batch: $error');
        _end(PoolMigrationPhase.failed, poolMigrationErrorText(l10n, error));
        return;
      }
      Object? deviceResult;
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
      final signer = account?.hardwareSignerKind;
      final state = (ref.read(syncProvider).value ?? SyncState())
          .scopedToAccount(account?.uuid);
      if (account == null || !crossing.movableBy(signer, state)) {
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
            _end(PoolMigrationPhase.review);
          }
          return;
        }
      } else if (signer != null) {
        final switchesKeys = crossing.switchesKeys;
        try {
          deviceResult = switchesKeys
              ? await approveWithKeystone(ref, args)
              : await signOnDevice(signer, args);
        } catch (error) {
          log('PoolMigration: the device could not be asked: $error');
          await release();
          _end(PoolMigrationPhase.failed, poolMigrationErrorText(l10n, error));
          return;
        }
        // The signer of another move releases the notes when it closes.
        if (!mounted && !switchesKeys) return;
        if (deviceResult == null || !mounted) {
          final released = await release();
          _end(
            released && current()
                ? PoolMigrationPhase.review
                : PoolMigrationPhase.failed,
          );
          return;
        }
      }
      var keystone = deviceResult is KeystoneBroadcastArgs
          ? deviceResult
          : null;
      SendBroadcastOutcome outcome;
      for (var attempts = 5; ; attempts--) {
        outcome = await broadcast(
          ref: ref,
          l10n: l10n,
          args: signed ?? args,
          keystone: keystone,
          ledger: deviceResult is LedgerBroadcastArgs ? deviceResult : null,
          confirmSaplingParamsDownload: confirmSaplingParamsDownload,
          shouldAbort: () async => !current(),
        );
        if (!outcome.canRetryBroadcast || attempts == 1) break;
        // What the Keystone took minutes to approve is finished, but the wallet
        // has to scan the newest blocks before it can save and send it.
        sync.startSync();
        keystone = keystone?.forRecoveryRetry();
      }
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
          // The user kept a needed lookup private, or left the account.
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
    if (phase != PoolMigrationPhase.review) runEnded();
  }
}
