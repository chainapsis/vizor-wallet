import 'dart:async';

import '../../models/send_funding.dart';
import '../../../ledger/ledger_bonsai.dart';
import '../../../ledger/services/ledger_device_selection.dart';
import '../../../ledger/widgets/ledger_bonsai_progress_panel.dart';
import '../../../ledger/widgets/mobile_ledger_signing_surface.dart';
import '../../../../rust/api/ledger.dart' show LedgerBonsaiPaymentStep;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../quantum_safe/quantum_safe_navigation.dart';
import '../../../../core/l10n/l10n.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/navigation/mobile_sidebar_exit.dart';
import '../../../../providers/spendable_wait_provider.dart';
import '../../../../providers/sync_provider.dart';

import '../../../../core/feedback/app_haptics.dart';
import '../../../../core/layout/mobile/app_mobile_sheet.dart';
import '../../../../core/zcash/network_upgrade_hold.dart';
import '../../../../core/widgets/mobile/mobile_transaction_progress_screen.dart';
import '../../services/send_payment_observed.dart';
import '../../services/send_flow.dart';
import '../../../donation/widgets/donation_views.dart';
import 'mobile_send_screen.dart' show MobileSaplingParamsSheet;

enum _MobileSendStatusPhase { sending, pendingBroadcast, succeeded, failed }

const _statusSubtitleWidth = 223.0;
// The vault receipt centers its badge 163.5 below the nav in the 701-high
// content area. Keep that anchor while the title and action count change.
const _vaultBadgeCenter = 163.5 / 701;

typedef MobileSendBroadcastRunner =
    Future<SendBroadcastOutcome> Function({
      required WidgetRef ref,
      required AppLocalizations l10n,
      required SendReviewArgs args,
      KeystoneBroadcastArgs? keystone,
      LedgerBroadcastArgs? ledger,
      required Future<bool> Function() confirmSaplingParamsDownload,
      Future<bool> Function()? shouldAbort,
    });

class MobileSendStatusScreen extends ConsumerStatefulWidget {
  const MobileSendStatusScreen({
    required this.args,
    this.keystone,
    this.ledger,
    this.broadcastRunner,
    this.ledgerReview = false,
    super.key,
  });

  final SendReviewArgs args;
  final bool ledgerReview;
  final KeystoneBroadcastArgs? keystone;
  final LedgerBroadcastArgs? ledger;

  @visibleForTesting
  final MobileSendBroadcastRunner? broadcastRunner;

  @override
  ConsumerState<MobileSendStatusScreen> createState() =>
      _MobileSendStatusScreenState();
}

class _MobileSendStatusScreenState
    extends ConsumerState<MobileSendStatusScreen> {
  bool get _isVaultMove =>
      widget.args.flowKind == SendFlowKind.quantumSafeMoveIn ||
      widget.args.flowKind == SendFlowKind.quantumSafeMoveOut;

  bool get _isDonation => widget.args.flowKind == SendFlowKind.donation;
  var _phase = _MobileSendStatusPhase.sending;
  var _proposalConsumed = false;

  /// The one release of this receipt's proposal, once something has claimed
  /// it — the failed outcome or `dispose`. Handed to the terminal flag on the
  /// way out so a departure mid-release does not publish "safe to leave"
  /// before the inputs are actually free.
  Future<bool>? _proposalRelease;

  /// The running broadcast; a receipt left while still `sending` hands its
  /// completion to the terminal flag instead of a release of its own.
  Future<SendBroadcastOutcome>? _broadcast;
  bool _canRetryBroadcast = false;
  KeystoneBroadcastArgs? _keystoneRecovery;
  String? _statusMessage;
  String? _error;
  NetworkUpgradeHold? _errorHold;
  bool _recoveryExpired = false;

  /// Captured in [initState] so [dispose] can release the flag without reading
  /// from `ref` after the element is gone.
  late final SendStatusTerminalNotifier _sendStatusTerminal;
  late final SyncNotifier _syncNotifier;
  late final LedgerPaymentSession _ledgerPayment;

  @override
  void initState() {
    super.initState();
    _sendStatusTerminal = ref.read(sendStatusTerminalProvider.notifier);
    _syncNotifier = ref.read(syncProvider.notifier);
    _ledgerPayment = ref.read(ledgerPaymentSessionProvider);
    _proposalConsumed = widget.keystone != null || widget.ledger != null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_startBroadcast());
    });
  }

  @override
  void dispose() {
    // Unmounted before the post-frame broadcast ever started: nothing else
    // owns the proposal, so release it here.
    final broadcastOwnsProposal =
        _phase == _MobileSendStatusPhase.sending && _broadcast != null;
    if (!broadcastOwnsProposal && !_ledgerPayment.owns(widget.args)) {
      unawaited(_discardProposalIfNeeded('MobileSendStatus(dispose)'));
    }
    _sendStatusTerminal.resetAfterNavigation(
      // Left mid-broadcast: the runner's abort cleanup owns the proposal, so
      // the edge waits for it.
      afterRelease: broadcastOwnsProposal
          ? _broadcast!.then((outcome) => outcome.proposalConsumed)
          : _proposalRelease,
      // Idempotent in Rust, so no gate on the (optimistic) consumed flag.
      retryRelease: () => discardSendProposal(
        syncNotifier: _syncNotifier,
        accountUuid: widget.args.proposalAccountUuid,
        proposalId: widget.args.proposalId,
        sendFlowId: widget.args.sendFlowId,
        logContext: 'MobileSendStatus(retry)',
      ),
    );
    super.dispose();
  }

  /// Releases the proposal unless the broadcast already consumed it.
  ///
  /// Idempotent by claim rather than by retry: the first caller — the failed
  /// outcome below or [dispose] — takes the discard and every later call is a
  /// no-op, so a failure that releases the proposal on screen does not get a
  /// second release when the receipt is finally left.
  Future<bool> _discardProposalIfNeeded(String logContext) {
    if (_proposalConsumed) return Future<bool>.value(true);
    return _proposalRelease ??= discardSendProposal(
      syncNotifier: _syncNotifier,
      accountUuid: widget.args.proposalAccountUuid,
      proposalId: widget.args.proposalId,
      sendFlowId: widget.args.sendFlowId,
      logContext: logContext,
    );
  }

  Future<bool> _confirmSaplingParamsDownload() async {
    if (!mounted) return false;
    final confirmed = await showAppMobileSheet<bool>(
      context: context,
      isDismissible: false,
      builder: (_) => const MobileSaplingParamsSheet(),
    );
    return confirmed == true;
  }

  Future<void> _startBroadcast() async {
    if (!mounted ||
        (_phase == _MobileSendStatusPhase.sending && _broadcast != null)) {
      return;
    }
    if (_canRetryBroadcast) {
      _keystoneRecovery = widget.keystone!.forRecoveryRetry();
    }
    setState(() {
      _phase = _MobileSendStatusPhase.sending;
      _canRetryBroadcast = false;
      _statusMessage = null;
    });
    // A broadcast is starting: nothing is safe to leave yet.
    _sendStatusTerminal.reset();
    final runner = widget.broadcastRunner ?? runSendBroadcast;
    final broadcast = runner(
      ref: ref,
      l10n: context.l10n,
      args: widget.args,
      keystone: _keystoneRecovery ?? widget.keystone,
      ledger: widget.ledger,
      confirmSaplingParamsDownload: _confirmSaplingParamsDownload,
      shouldAbort: () async => !mounted,
    );
    _broadcast = broadcast;
    final outcome = await broadcast;
    _proposalConsumed = outcome.proposalConsumed;
    if (!mounted) return;
    if (outcome.phase == SendBroadcastPhase.aborted) {
      if (widget.ledgerReview &&
          outcome.proposalConsumed &&
          outcome.reviewReturn != null &&
          ModalRoute.of(context)?.isCurrent == true &&
          context.canPop()) {
        context.pop(outcome.reviewReturn);
      }
      return;
    }

    setState(() {
      _canRetryBroadcast = outcome.canRetryBroadcast;
      _phase = switch (outcome.phase) {
        SendBroadcastPhase.succeeded => _MobileSendStatusPhase.succeeded,
        SendBroadcastPhase.pendingBroadcast =>
          _MobileSendStatusPhase.pendingBroadcast,
        SendBroadcastPhase.failed => _MobileSendStatusPhase.failed,
        SendBroadcastPhase.aborted => _MobileSendStatusPhase.failed,
      };
      _statusMessage = outcome.statusMessage;
      _error = outcome.error;
      _errorHold = outcome.errorHold;
    });
    // Success and failure use custom native haptic patterns without system
    // notification sounds.
    switch (_phase) {
      case _MobileSendStatusPhase.succeeded:
        unawaited(AppHaptics.sendSuccess());
      case _MobileSendStatusPhase.failed:
        unawaited(AppHaptics.sendFailure());
      case _MobileSendStatusPhase.sending:
      case _MobileSendStatusPhase.pendingBroadcast:
        break;
    }
    // A retained signed batch still owns recovery; keep incoming payment
    // links parked until it completes or the user explicitly leaves.
    if (_canRetryBroadcast) return;
    if (_phase == _MobileSendStatusPhase.pendingBroadcast) {
      final payment = (
        account: widget.args.proposalAccountUuid,
        paymentTxid: outcome.paymentTxid,
        activityTxid: outcome.activityTxid,
        ledger: widget.ledger != null,
      );
      ref.listenManual(sendPaymentStatus(payment), (_, status) {
        if (status == SendPaymentStatus.pending ||
            !mounted ||
            _phase != _MobileSendStatusPhase.pendingBroadcast) {
          return;
        }
        setState(() {
          final success = status == SendPaymentStatus.observed;
          _phase = success
              ? _MobileSendStatusPhase.succeeded
              : _MobileSendStatusPhase.failed;
          if (!success) {
            _error = switch (status) {
              SendPaymentStatus.fundingOnly =>
                context.l10n.sendBroadcastDependentIncomplete,
              SendPaymentStatus.refused =>
                context.l10n.sendBroadcastLedgerRejected,
              SendPaymentStatus.expiredUnmined =>
                context.l10n.commonTransactionExpired,
              _ => context.l10n.sendBroadcastHardwareExpired,
            };
            _recoveryExpired = true;
          }
          _statusMessage = null;
          unawaited(
            success ? AppHaptics.sendSuccess() : AppHaptics.sendFailure(),
          );
        });
        _sendStatusTerminal.markTerminal();
      }, fireImmediately: true);
      return;
    }
    if (_phase == _MobileSendStatusPhase.succeeded ||
        _phase == _MobileSendStatusPhase.failed) {
      if (_phase == _MobileSendStatusPhase.failed) {
        // A failed outcome does not always hand the proposal back: the
        // software send's missing-mnemonic branch returns
        // `proposalConsumed: false` without touching Rust's PROPOSAL_STORE,
        // and until now the release waited for `dispose`. Marking the send
        // terminal first lets `_IncomingLinkHost` drain a parked `zcash:`
        // request against inputs this dead send still locks, which the
        // request pre-check reads as insufficient funds. So: release, then
        // publish "safe to leave".
        final released = await _discardProposalIfNeeded(
          'MobileSendStatus(failed)',
        );
        // Leaving during the release means `dispose` already reset the flag;
        // re-raising it here would strand it for the next screen.
        if (!mounted) return;
        // A release Rust never confirmed leaves the inputs held until expiry;
        // the drain must keep waiting rather than pre-check against them.
        if (!released) return;
      }
      _sendStatusTerminal.markTerminal();
    }
  }

  void _handleBack() {
    if (_phase == _MobileSendStatusPhase.sending) return;
    if (_isVaultMove) {
      exitSendFlow(context, widget.args.flowKind);
      return;
    }
    if (_isDonation) {
      context.go('/settings');
      return;
    }
    if (widget.ledgerReview) {
      if (widget.args.fromVault) {
        returnToQuantumSafeStorage(context);
      } else {
        exitSendFlow(context, widget.args.flowKind);
      }
      return;
    }
    if (context.canPop()) {
      context.pop();
      return;
    }
    if (widget.args.fromVault) {
      returnToQuantumSafeStorage(context);
      return;
    }
    context.go('/home');
  }

  bool get _routePopAllowed => _phase != _MobileSendStatusPhase.sending;

  MobileTransactionProgressPhase get _presentationPhase {
    return switch (_phase) {
      _MobileSendStatusPhase.sending =>
        MobileTransactionProgressPhase.inProgress,
      _MobileSendStatusPhase.pendingBroadcast =>
        MobileTransactionProgressPhase.pending,
      _MobileSendStatusPhase.succeeded =>
        MobileTransactionProgressPhase.succeeded,
      _MobileSendStatusPhase.failed => MobileTransactionProgressPhase.failed,
    };
  }

  String get _title {
    if (_isDonation) {
      return switch (_phase) {
        _MobileSendStatusPhase.sending =>
          context.l10n.sendStatusMobileSendingDonation,
        _MobileSendStatusPhase.pendingBroadcast =>
          context.l10n.sendStatusMobileDonationQueued,
        _MobileSendStatusPhase.succeeded =>
          context.l10n.sendStatusMobileDonationThanks,
        _MobileSendStatusPhase.failed => context.l10n.sendStatusDonationFailed,
      };
    }
    return switch (_phase) {
      _MobileSendStatusPhase.sending => context.l10n.commonSending,
      _MobileSendStatusPhase.pendingBroadcast =>
        context.l10n.sendStatusMobileQueued,
      _MobileSendStatusPhase.succeeded => context.l10n.sendStatusMobileSent,
      _MobileSendStatusPhase.failed => switch (widget.args.flowKind) {
        SendFlowKind.quantumSafeMoveIn => context.l10n.postQuantumDepositFailed,
        SendFlowKind.quantumSafeMoveOut =>
          context.l10n.postQuantumWithdrawFailed,
        _ => context.l10n.commonSendFailed,
      },
    };
  }

  /// When the payment left nothing spendable and its change is on the way
  /// back, says when the account can send again: when the first waiting
  /// funds that cover more than a fee arrive, not when all of them have.
  /// Read in build, so the sentence appears once the balance refresh after
  /// the send lands.
  String? get _sendAgainSubtitle {
    // The paying account, which the user may have switched away from.
    if (widget.args.flowKind != SendFlowKind.send) return null;
    final pool = widget.args.fundingPool;
    final funding = pool == null
        ? SendFunding.shielded
        : SendFunding.values.where((f) => f.pool == pool).firstOrNull;
    if (funding == null) return null;
    final spendable = ref.watch(
      waitForFunding(widget.args.proposalAccountUuid, funding),
    );
    final wait = spendable?.waitFor(BigInt.one, includesFee: false);
    if (spendable == null ||
        wait == null ||
        wait.isUnderMinute ||
        spendable.availableNow > BigInt.zero ||
        spendable.changeWaiting == BigInt.zero) {
      return null;
    }
    return context.l10n.sendStatusMobileSendAgainIn(
      wait.minMinutes.toString(),
      wait.maxMinutes.toString(),
    );
  }

  String get _subtitle {
    if (_isDonation && _phase == _MobileSendStatusPhase.succeeded) {
      return context.l10n.sendStatusMobileDonationSupport;
    }
    final statusMessage = _statusMessage?.trim();
    return switch (_phase) {
      _MobileSendStatusPhase.sending => context.l10n.sendStatusMobileSubmitting,
      _MobileSendStatusPhase.pendingBroadcast =>
        statusMessage == null || statusMessage.isEmpty
            ? context.l10n.sendStatusMobilePendingDefault
            : statusMessage,
      _MobileSendStatusPhase.succeeded =>
        _sendAgainSubtitle ?? context.l10n.sendStatusMobileConfirmSoon,
      _MobileSendStatusPhase.failed =>
        (_canRetryBroadcast ||
                _recoveryExpired ||
                (widget.ledgerReview && _errorHold == null && _error != null))
            ? (_error ?? context.l10n.sendStatusRetryAfterSync)
            : _errorHold == NetworkUpgradeHold.hold
            ? networkUpgradeHoldText(context.l10n)
            : context.l10n.sendStatusMobileNothingSent,
    };
  }

  String get _exitLabel => _isVaultMove
      ? context.l10n.commonBack
      : _isDonation
      ? context.l10n.sendStatusMobileReturnToSettings
      : context.l10n.commonReturnHome;

  String? get _buttonLabel {
    return switch (_phase) {
      _MobileSendStatusPhase.sending => null,
      _MobileSendStatusPhase.pendingBroadcast ||
      _MobileSendStatusPhase.succeeded => context.l10n.commonDone,
      _MobileSendStatusPhase.failed =>
        _canRetryBroadcast ? context.l10n.commonRetry : _exitLabel,
    };
  }

  @override
  Widget build(BuildContext context) {
    final progress = ref.watch(ledgerBonsaiPaymentProgressProvider);
    final activeStep =
        _phase == _MobileSendStatusPhase.sending &&
            progress?.sendFlowId == widget.args.sendFlowId
        ? progress?.step
        : null;
    final step =
        activeStep ??
        (widget.ledgerReview && _phase == _MobileSendStatusPhase.sending
            ? LedgerBonsaiPaymentStep.sending
            : null);
    final title = switch (step) {
      LedgerBonsaiPaymentStep.sending =>
        context.l10n.ledgerSigningTitlePreparing,
      LedgerBonsaiPaymentStep.awaitingApproval =>
        context.l10n.ledgerSigningTitleReviewing,
      LedgerBonsaiPaymentStep.signing => context.l10n.sendStatusLedgerSigning,
      _ => _title,
    };
    final body = switch (step) {
      LedgerBonsaiPaymentStep.awaitingApproval =>
        context.l10n.sendStatusLedgerReviewAndHold,
      LedgerBonsaiPaymentStep.signing =>
        context.l10n.sendStatusLedgerKeepConnected,
      LedgerBonsaiPaymentStep.sending
          when activeStep != null && progress?.isSyncing == true =>
        context.l10n.syncCatchingUp,
      LedgerBonsaiPaymentStep.sending => context.l10n.ledgerSigningMsgPreparing,
      _ => _subtitle,
    };
    if (widget.ledgerReview &&
        _phase == _MobileSendStatusPhase.sending &&
        step != LedgerBonsaiPaymentStep.broadcasting) {
      final picker = ref.watch(ledgerDeviceSelectionProvider);
      final account = widget.args.proposalAccountUuid;
      final cancel =
          picker != null &&
              picker.accountUuid == account &&
              !picker.useBonsaiPicker
          ? picker.cancel
          : null;
      return MobileSidebarExitScope(
        canNavigate: false,
        child: MobileLedgerSigningSurface(
          title: context.l10n.sendSignConfirmTransaction,
          canLeave: cancel != null,
          onBack: () => cancel?.call(),
          child: LedgerBonsaiSigningModal(
            accountUuid: account,
            progress: activeStep == null ? null : progress,
            onCancel: cancel,
          ),
        ),
      );
    }
    return MobileSidebarExitScope(
      canNavigate: _routePopAllowed,
      canSwitchAccount: _routePopAllowed,
      onExit: () => _discardProposalIfNeeded('MobileSendStatus(sidebar)'),
      child: _phase == _MobileSendStatusPhase.succeeded && _isVaultMove
          ? buildMobileVaultSuccess(
              context,
              withdrawing:
                  widget.args.flowKind == SendFlowKind.quantumSafeMoveOut,
              onDone: _handleBack,
              onActivity: () => context.go('/activity'),
            )
          : MobileTransactionProgressScreen(
              phase: _presentationPhase,
              badgeCenterFraction: _isVaultMove ? _vaultBadgeCenter : null,
              title: title,
              body: body,
              bodyMaxWidth: _phase == _MobileSendStatusPhase.pendingBroadcast
                  ? null
                  : _isDonation && _phase == _MobileSendStatusPhase.succeeded
                  ? 260
                  : _statusSubtitleWidth,
              canPop:
                  _routePopAllowed &&
                  !_isDonation &&
                  !_isVaultMove &&
                  !widget.ledgerReview,
              onPopBlocked: _handleBack,
              titleKey: ValueKey('mobile_send_status_${_phase.name}'),
              progressIconKey: const ValueKey('mobile_send_status_icon_loader'),
              successIconKey: const ValueKey('mobile_send_status_icon_success'),
              failureIconKey: const ValueKey('mobile_send_status_icon_failed'),
              successRippleKey: const ValueKey(
                'mobile_send_status_success_ripple',
              ),
              successBadge: _isDonation
                  ? const DonationHeartBadge(size: 112)
                  : null,
              primaryActionKey: const ValueKey('mobile_send_status_button'),
              primaryActionLabel: _buttonLabel,
              onPrimaryAction: _buttonLabel == null
                  ? null
                  : _canRetryBroadcast
                  ? () => unawaited(_startBroadcast())
                  : _handleBack,
              secondaryActionLabel: _canRetryBroadcast ? _exitLabel : null,
              onSecondaryAction: _canRetryBroadcast ? _handleBack : null,
            ),
    );
  }
}

MobileTransactionProgressScreen buildMobileVaultSuccess(
  BuildContext context, {
  required bool withdrawing,
  required VoidCallback onDone,
  required VoidCallback onActivity,
}) => MobileTransactionProgressScreen(
  badgeCenterFraction: _vaultBadgeCenter,
  phase: MobileTransactionProgressPhase.succeeded,
  title: withdrawing
      ? context.l10n.postQuantumWithdrawn
      : context.l10n.postQuantumDeposited,
  titleStyle: AppTypography.displayLarge.copyWith(
    fontSize: 36,
    height: 1,
    letterSpacing: -1.35,
  ),
  body: context.l10n.paySubmittedSucceededBody,
  bodyMaxWidth: null,
  canPop: false,
  onPopBlocked: onDone,
  titleKey: const ValueKey('mobile_send_status_succeeded'),
  successBadge: MobileTransactionProgressBadge(
    phase: MobileTransactionProgressPhase.succeeded,
    successCircleColor: context.colors.icon.success,
    successRippleOpacity: .2,
    successIconKey: const ValueKey('mobile_send_status_icon_success'),
    successRippleKey: const ValueKey('mobile_send_status_success_ripple'),
  ),
  primaryActionKey: const ValueKey('mobile_send_status_button'),
  primaryActionLabel: context.l10n.commonDone,
  onPrimaryAction: onDone,
  secondaryActionLabel: context.l10n.paySubmittedGoToActivity,
  onSecondaryAction: onActivity,
);
