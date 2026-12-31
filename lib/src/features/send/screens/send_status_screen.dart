import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../activity/vault_activity.dart';
import '../../quantum_safe/quantum_safe_navigation.dart';
import '../../../core/widgets/hybrid_encryption_indicator.dart';
import '../../../core/l10n/l10n.dart';
import '../../../providers/sync_provider.dart';

import '../../../core/config/zcash_explorer.dart';
import '../../../core/formatting/address_display.dart';
import '../../../core/formatting/date_format.dart';
import '../../../core/formatting/zec_amount.dart';
import '../../../core/layout/app_desktop_shell.dart';
import '../../../core/layout/app_pane_scroll_scaffold.dart';
import '../../../core/layout/app_layout.dart';
import '../../../core/layout/app_main_sidebar.dart';
import '../../../core/navigation/external_action_guard_provider.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_copy_feedback.dart';
import '../../../core/widgets/app_pane_modal_overlay.dart';
import '../../../core/widgets/app_back_link.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/review_info_row.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/zec_price_change_provider.dart';
import '../../../providers/rpc_endpoint_failover_provider.dart';
import '../../../providers/zcash_explorer_provider.dart';
import '../../address_book/models/address_book_contact.dart';
import '../../address_book/providers/address_book_provider.dart';
import '../../keystone/widgets/keystone_transaction_progress_panel.dart';
import '../../ledger/ledger_bonsai.dart';
import '../../ledger/widgets/ledger_bonsai_progress_panel.dart';
import '../../donation/widgets/donation_views.dart';
import '../services/note_consolidation_service.dart'
    show kNoteConsolidationConfirmations;
import '../services/send_payment_observed.dart';
import '../services/send_flow.dart';
import '../widgets/sapling_params_prompt.dart';
import '../widgets/send_recipient_resolver.dart';
import '../widgets/send_status_content_view.dart';
import '../widgets/send_verify_address_overlay.dart';

enum _SendStatusPhase { sending, pendingBroadcast, succeeded, failed }

typedef SendStatusBroadcastRunner =
    Future<SendBroadcastOutcome> Function({
      required WidgetRef ref,
      required AppLocalizations l10n,
      required SendReviewArgs args,
      KeystoneBroadcastArgs? keystone,
      LedgerBroadcastArgs? ledger,
      required Future<bool> Function() confirmSaplingParamsDownload,
      Future<bool> Function()? shouldAbort,
    });

class SendStatusScreen extends ConsumerStatefulWidget {
  const SendStatusScreen({
    super.key,
    required this.args,
    this.ledgerReview = false,
    this.keystone,
    this.broadcastRunner,
    this.ledger,
  });

  final SendReviewArgs args;
  final bool ledgerReview;
  final KeystoneBroadcastArgs? keystone;
  final LedgerBroadcastArgs? ledger;

  /// The software send's missing-mnemonic branch is `!Platform.isMacOS`, so a
  /// macOS test host cannot reach it through the real runner.
  @visibleForTesting
  final SendStatusBroadcastRunner? broadcastRunner;

  @override
  ConsumerState<SendStatusScreen> createState() => _SendStatusScreenState();
}

class _SendStatusScreenState extends ConsumerState<SendStatusScreen> {
  _SendStatusPhase _phase = _SendStatusPhase.sending;
  bool _proposalConsumed = false;

  /// The one release of this receipt's proposal, once something has claimed
  /// it — the failed outcome or `dispose`. Handed to the terminal flag on the
  /// way out so a departure mid-release does not publish "safe to leave"
  /// before the inputs are actually free.
  Future<bool>? _proposalRelease;

  /// The running broadcast; a receipt left while still `sending` hands its
  /// completion to the terminal flag instead of a release of its own.
  Future<SendBroadcastOutcome>? _broadcast;
  ExternalActionLease? _vaultBroadcastLease;
  bool _canRetryBroadcast = false;
  KeystoneBroadcastArgs? _keystoneRecovery;
  VaultSignedReview? get _vault => widget.args is VaultSignedReview
      ? widget.args as VaultSignedReview
      : null;
  String? _error;
  String? _statusMessage;
  String? _txid;
  late final DateTime _startedAt = DateTime.now();
  DateTime? _completedAt;
  bool _showSaplingParamsPrompt = false;
  bool _messageExpanded = false;
  bool _showVerifyAddress = false;
  Completer<bool>? _saplingParamsPromptCompleter;

  /// Captured in [initState] so [dispose] can release the flag without reading
  /// from `ref` after the element is gone.
  late final SendStatusTerminalNotifier _sendStatusTerminal;
  late final SyncNotifier _syncNotifier;
  late final LedgerPaymentSession _ledgerPayment;
  bool get _suppressSidebarSelection =>
      widget.args.flowKind == SendFlowKind.donation;

  @override
  void initState() {
    super.initState();
    _sendStatusTerminal = ref.read(sendStatusTerminalProvider.notifier);
    _syncNotifier = ref.read(syncProvider.notifier);
    _ledgerPayment = ref.read(ledgerPaymentSessionProvider);
    _proposalConsumed = widget.keystone != null || widget.ledger != null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(appLayoutProvider.notifier).setMode(AppLayoutMode.large);
      unawaited(_startBroadcast());
    });
  }

  @override
  void dispose() {
    _vaultBroadcastLease?.releaseAfterNavigation();
    final promptCompleter = _saplingParamsPromptCompleter;
    _saplingParamsPromptCompleter = null;
    if (promptCompleter != null && !promptCompleter.isCompleted) {
      promptCompleter.complete(false);
    }
    // Unmounted before the post-frame broadcast ever started: nothing else
    // owns the proposal, so release it here.
    final broadcastOwnsProposal =
        _phase == _SendStatusPhase.sending && _broadcast != null;
    if (!broadcastOwnsProposal && !_ledgerPayment.owns(widget.args)) {
      unawaited(_discardProposalIfNeeded('SendStatus(dispose)'));
    }
    _sendStatusTerminal.resetAfterNavigation(
      // Left mid-broadcast: the runner's abort cleanup owns the proposal, so
      // the edge waits for it.
      afterRelease: broadcastOwnsProposal
          ? _broadcast!.then((outcome) => outcome.proposalConsumed)
          : _proposalRelease,
      // Idempotent in Rust, so no gate on the (optimistic) consumed flag.
      retryRelease: () => discardSendProposal(
        payment: _vault?.payment,
        syncNotifier: _syncNotifier,
        accountUuid: widget.args.proposalAccountUuid,
        proposalId: widget.args.proposalId,
        sendFlowId: widget.args.sendFlowId,
        logContext: 'SendStatus(retry)',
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
      payment: _vault?.payment,
      syncNotifier: _syncNotifier,
      accountUuid: widget.args.proposalAccountUuid,
      proposalId: widget.args.proposalId,
      sendFlowId: widget.args.sendFlowId,
      logContext: logContext,
    );
  }

  String _formatAmount(BigInt zatoshi) {
    return ZecAmount.fromZatoshi(zatoshi).activityDetail.toString();
  }

  String _formatFee(BigInt zatoshi) {
    return ZecAmount.fromZatoshi(zatoshi).fee.toString();
  }

  Future<bool> _showSaplingParamsDialog() {
    if (!mounted) return Future.value(false);

    final existingCompleter = _saplingParamsPromptCompleter;
    if (existingCompleter != null && !existingCompleter.isCompleted) {
      return existingCompleter.future;
    }

    final completer = Completer<bool>();
    setState(() {
      _saplingParamsPromptCompleter = completer;
      _showSaplingParamsPrompt = true;
    });
    return completer.future;
  }

  void _resolveSaplingParamsDialog(bool confirmed) {
    final completer = _saplingParamsPromptCompleter;
    if (completer == null || completer.isCompleted) return;

    setState(() {
      _showSaplingParamsPrompt = false;
      _saplingParamsPromptCompleter = null;
    });
    completer.complete(confirmed);
  }

  Future<void> _exitStatus() async {
    if (!mounted || _ledgerPayment.owns(widget.args)) return;
    if (_vault != null && _phase == _SendStatusPhase.sending) return;
    if (widget.args.flowKind == SendFlowKind.consolidation &&
        context.canPop()) {
      if (_phase == _SendStatusPhase.sending) return;
      if (!_proposalConsumed) {
        await _discardProposalIfNeeded('SendStatus(consolidation-exit)');
        if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      }
      ref.read(sendStatusRoutePayloadProvider.notifier).clear();
      context.pop(switch (_phase) {
        _SendStatusPhase.succeeded => SendBroadcastPhase.succeeded,
        _SendStatusPhase.pendingBroadcast =>
          SendBroadcastPhase.pendingBroadcast,
        _ => SendBroadcastPhase.failed,
      });
      return;
    }
    ref.read(sendStatusRoutePayloadProvider.notifier).clear();
    if (widget.args.flowKind == SendFlowKind.quantumSafeMoveIn ||
        widget.args.flowKind == SendFlowKind.quantumSafeMoveOut) {
      exitSendFlow(context, widget.args.flowKind);
    } else if (widget.args.fromVault) {
      returnToQuantumSafeStorage(context);
    } else {
      context.go('/home');
    }
  }

  void _copyTransactionHash() {
    final txid = _txid;
    if (txid == null) return;
    copyTextWithToast(
      context,
      text: txid,
      toastMessage: context.l10n.commonTransactionHashCopied,
    );
  }

  Future<void> _openTransactionExplorer() async {
    final txid = _txid;
    if (txid == null) return;
    final endpoint = ref.read(rpcEndpointFailoverProvider).current;
    final launched = await launchZcashExplorerTransaction(
      networkName: endpoint.networkName,
      txidHex: txid,
      txidOrder: ZcashExplorerTxidOrder.display,
      customTemplate: ref.read(zcashExplorerProvider),
    );
    if (launched || !mounted) return;
    _copyTransactionHash();
  }

  Future<void> _startBroadcast() async {
    if (!mounted ||
        (_phase == _SendStatusPhase.sending && _broadcast != null)) {
      return;
    }
    final retry = _canRetryBroadcast;
    if (retry) {
      _keystoneRecovery = widget.keystone?.forRecoveryRetry();
    }
    setState(() {
      _phase = _SendStatusPhase.sending;
      _canRetryBroadcast = false;
      _statusMessage = null;
    });
    // A broadcast is starting: nothing is safe to leave yet.
    _sendStatusTerminal.reset();
    final runner = widget.broadcastRunner ?? runSendBroadcast;
    final reattaching = _ledgerPayment.owns(widget.args);
    // Keep the signed payment on screen from endpoint selection through
    // submission. A queued receipt can be left while sync watches it.
    if (_vault != null) {
      _vaultBroadcastLease = ref
          .read(externalActionGuardProvider.notifier)
          .acquire(blocks: ExternalAction.values.toSet());
    }
    final broadcast = runner(
      ref: ref,
      args: retry ? _vault?.forRecoveryRetry() ?? widget.args : widget.args,
      keystone: _keystoneRecovery ?? widget.keystone,
      ledger: widget.ledger,
      l10n: context.l10n,
      confirmSaplingParamsDownload: _showSaplingParamsDialog,
      shouldAbort: () async => !mounted,
    );
    _broadcast = broadcast;
    final SendBroadcastOutcome outcome;
    try {
      outcome = await broadcast;
    } finally {
      _vaultBroadcastLease?.release();
      _vaultBroadcastLease = null;
    }
    _proposalConsumed = outcome.proposalConsumed;
    if (mounted &&
        outcome.reviewReturn != null &&
        outcome.proposalConsumed &&
        ModalRoute.of(context)?.isCurrent == true &&
        context.canPop()) {
      context.pop(outcome.reviewReturn);
      return;
    }
    // A replacement page can join while the original is still waiting for
    // the device. If that page leaves before signing starts, its cancellation
    // is terminal for the replacement too. Never start a second payment.
    if (!mounted ||
        (!reattaching &&
            outcome.phase == SendBroadcastPhase.aborted &&
            outcome.reviewReturn == null)) {
      return;
    }
    setState(() {
      _canRetryBroadcast = outcome.canRetryBroadcast;
      _phase = switch (outcome.phase) {
        SendBroadcastPhase.succeeded => _SendStatusPhase.succeeded,
        SendBroadcastPhase.pendingBroadcast =>
          _SendStatusPhase.pendingBroadcast,
        SendBroadcastPhase.failed => _SendStatusPhase.failed,
        SendBroadcastPhase.aborted => _SendStatusPhase.failed,
      };
      _txid = outcome.txid;
      _statusMessage = outcome.statusMessage;
      _error = outcome.phase == SendBroadcastPhase.aborted
          ? context.l10n.ledgerFailureMsgCancelledTryAgain
          : outcome.error;
      if (outcome.phase != SendBroadcastPhase.failed) {
        _completedAt = DateTime.now();
      }
    });
    // A retained signed batch still owns recovery; keep incoming payment
    // links parked until it completes or the user explicitly leaves.
    if (_canRetryBroadcast) return;
    if (_phase == _SendStatusPhase.pendingBroadcast) {
      final payment = (
        account: widget.args.proposalAccountUuid,
        paymentTxid: outcome.paymentTxid,
        activityTxid: outcome.activityTxid,
      );
      ref.listenManual(sendPaymentObserved(payment), (_, observed) {
        if (!observed ||
            !mounted ||
            _phase != _SendStatusPhase.pendingBroadcast) {
          return;
        }
        setState(() {
          _phase = _SendStatusPhase.succeeded;
          _txid = outcome.paymentTxid ?? _txid;
          _statusMessage = null;
          _completedAt = DateTime.now();
        });
        _sendStatusTerminal.markTerminal();
      }, fireImmediately: true);
      return;
    }
    if (_phase == _SendStatusPhase.succeeded ||
        _phase == _SendStatusPhase.failed) {
      if (_phase == _SendStatusPhase.failed) {
        // A failed outcome does not always hand the proposal back: the
        // software send's missing-mnemonic branch returns
        // `proposalConsumed: false` without touching Rust's PROPOSAL_STORE,
        // and until now the release waited for `dispose`. Marking the send
        // terminal first lets `_IncomingLinkHost` drain a parked `zcash:`
        // request against inputs this dead send still locks, which the
        // request pre-check reads as insufficient funds. So: release, then
        // publish "safe to leave".
        final released = await _discardProposalIfNeeded('SendStatus(failed)');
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

  /// The screen a hardware wallet's payment shows while it signs and submits:
  /// [title] over the device's progress [panel].
  Widget _buildHardwareProgressScreen(
    BuildContext context, {
    required String title,
    required Widget panel,
  }) {
    final colors = context.colors;
    return AppDesktopShell(
      sidebar: AppMainSidebar(
        suppressActiveSelection: _suppressSidebarSelection,
      ),
      pane: AppDesktopPane(
        padding: EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const AppPaneToolbar(leading: AppRouteBackLink(minWidth: 60)),
            Expanded(
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: AppTypography.headlineLarge.copyWith(
                        color: colors.button.ghost.label,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 32),
                    panel,
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // The legacy receipt's pending phase rendered the loader + "In progress"
    // status with the explorer link; pendingBroadcast keeps that mapping
    // (in-progress visuals + Tx ID row + the broadcast guidance notice).
    final statusPhase = switch (_phase) {
      _SendStatusPhase.sending ||
      _SendStatusPhase.pendingBroadcast => SendStatusPhase.inProgress,
      _SendStatusPhase.succeeded => SendStatusPhase.completed,
      _SendStatusPhase.failed => SendStatusPhase.failed,
    };
    final destination = switch (widget.args.flowKind) {
      SendFlowKind.quantumSafeMoveIn => VaultBalance.vault,
      SendFlowKind.quantumSafeMoveOut => VaultBalance.shielded,
      _ => null,
    };
    final vaultTitle = switch ((destination, _phase)) {
      (VaultBalance.vault, _SendStatusPhase.succeeded) =>
        context.l10n.postQuantumDeposited,
      (VaultBalance.shielded, _SendStatusPhase.succeeded) =>
        context.l10n.postQuantumWithdrawn,
      (VaultBalance.vault, _SendStatusPhase.failed) =>
        context.l10n.postQuantumDepositFailed,
      (VaultBalance.shielded, _SendStatusPhase.failed) =>
        context.l10n.postQuantumWithdrawFailed,
      (VaultBalance.vault, _) => context.l10n.activityVaultDepositing,
      (VaultBalance.shielded, _) => context.l10n.activityVaultWithdrawing,
      _ => null,
    };
    final isDonation = widget.args.flowKind == SendFlowKind.donation;
    final isConsolidation = widget.args.flowKind == SendFlowKind.consolidation;
    final isKeystoneSubmitting =
        widget.keystone != null &&
        _keystoneRecovery == null &&
        _phase == _SendStatusPhase.sending;
    final ledgerProgress = ref.watch(ledgerBonsaiPaymentProgressProvider);
    final payment = ledgerProgress?.sendFlowId == widget.args.sendFlowId
        ? ledgerProgress
        : null;
    final isLedgerSigning =
        _phase == _SendStatusPhase.sending &&
        (widget.ledgerReview ||
            ledgerProgress?.sendFlowId == widget.args.sendFlowId);
    final addressBookContacts =
        ref.watch(addressBookProvider).value?.contacts ??
        const <AddressBookContact>[];
    final ownAccounts =
        ref.watch(ownAccountAddressesProvider).value ??
        const <String, AccountInfo>{};
    final recipient = sendReviewRecipientFor(
      contacts: addressBookContacts,
      address: widget.args.address,
      ownAccounts: ownAccounts,
    );
    final zecUsdUnitPrice = ref.watch(zecHomeUsdUnitPriceProvider);
    final memo = widget.args.memo;
    // Present means non-empty, not non-blank: an edited request whose memo is
    // only whitespace still sends that memo, so the row has to say so rather
    // than omit a memo the transaction carries.
    final hasMemo = memo != null && memo.isNotEmpty;
    final canOpenExplorer =
        (_phase == _SendStatusPhase.succeeded ||
            _phase == _SendStatusPhase.pendingBroadcast) &&
        _txid != null;

    return PopScope<Object?>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          unawaited(_exitStatus());
        }
      },
      child: isKeystoneSubmitting
          ? _buildHardwareProgressScreen(
              context,
              title: context.l10n.sendStatusScanKeystoneTitle,
              panel: const KeystoneTransactionProgressPanel(),
            )
          : isLedgerSigning
          ? AppDesktopShell(
              backgroundColor: Colors.transparent,
              sidebar: const SizedBox.shrink(),
              pane: Stack(
                fit: StackFit.expand,
                children: [
                  AppPaneModalOverlay(
                    barrierDismissible: false,
                    onDismiss: () {},
                    child: LedgerBonsaiSigningModal(
                      accountUuid: widget.args.proposalAccountUuid,
                      progress: payment,
                      onCancel: payment?.onCancel,
                    ),
                  ),
                ],
              ),
            )
          : widget.args.flowKind == SendFlowKind.donation &&
                _phase == _SendStatusPhase.succeeded
          ? AppDesktopShell(
              background: const DonationSuccessBackground(),
              sidebar: AppMainSidebar(
                suppressActiveSelection: _suppressSidebarSelection,
              ),
              pane: AppDesktopPane(
                padding: EdgeInsets.zero,
                child: DonationSuccessView(
                  onDone: () => unawaited(_exitStatus()),
                ),
              ),
            )
          : AppDesktopShell(
              sidebar: AppMainSidebar(
                suppressActiveSelection: _suppressSidebarSelection,
              ),
              pane: AppDesktopPane(
                padding: EdgeInsets.zero,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    AppPaneScrollScaffold(
                      toolbar: AppPaneToolbar(
                        backLinkMinWidth: 60,
                        leading:
                            widget.args.fromVault ||
                                widget.args.flowKind ==
                                    SendFlowKind.quantumSafeMoveIn ||
                                widget.args.flowKind ==
                                    SendFlowKind.quantumSafeMoveOut
                            ? AppBackLink(
                                label: context.l10n.commonBack,
                                minWidth: 60,
                                onTap: _exitStatus,
                              )
                            : null,
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.md,
                      ),
                      child: SendStatusContentView(
                        key: ValueKey('send_status_${statusPhase.name}'),
                        phase: statusPhase,
                        titleOverride: isDonation
                            ? switch (_phase) {
                                _SendStatusPhase.failed =>
                                  context.l10n.sendStatusDonationFailed,
                                _ => context.l10n.sendStatusDonationInProgress,
                              }
                            : isConsolidation
                            ? switch (_phase) {
                                _SendStatusPhase.failed =>
                                  context.l10n.sendConsolidateStatusFailed,
                                _SendStatusPhase.succeeded =>
                                  context.l10n.sendConsolidateStatusSent,
                                _ =>
                                  context.l10n.sendConsolidateStatusInProgress,
                              }
                            : vaultTitle,
                        amountText: _formatAmount(widget.args.amountZatoshi),
                        fiatText: fiatTextForZatoshi(
                          widget.args.amountZatoshi,
                          zecUsdUnitPrice: zecUsdUnitPrice,
                        ),
                        hybridEncryption: usesHybridEncryption(
                          widget.args.address,
                        ),
                        recipient: recipient,
                        timestampText: formatDayMonthTime(
                          _completedAt ?? _startedAt,
                          context.l10n.localeName,
                        ),
                        txIdText: _txid == null ? null : truncatedTxid(_txid!),
                        feeText: _formatFee(widget.args.feeZatoshi),
                        isShieldedRecipient: widget.args.isShielded,
                        recipientAddressType: widget.args.addressType,
                        recipientRow: destination != null
                            ? ReviewInfoRow(
                                label: context.l10n.commonTo,
                                value: destination.nameForReceipt(context.l10n),
                                leading: ReviewInfoIconCircle(
                                  iconName: destination.icon,
                                ),
                                bottomLeftText:
                                    context.l10n.sendPaymentRequestYourAccount,
                                struckThrough:
                                    statusPhase == SendStatusPhase.failed,
                              )
                            : isDonation
                            ? DonationRecipientInfoRow(
                                struckThrough:
                                    _phase == _SendStatusPhase.failed,
                              )
                            : isConsolidation
                            ? ReviewInfoRow(
                                label: context.l10n.commonTo,
                                value:
                                    context.l10n.sendConsolidateYourOwnWallet,
                                leading: const ReviewInfoIconCircle(
                                  iconName: AppIcons.wallet,
                                ),
                                struckThrough:
                                    _phase == _SendStatusPhase.failed,
                                bottomLeftIconName: AppIcons.shieldKeyhole,
                                bottomLeftIconColor:
                                    context.colors.text.brandCrimson,
                                bottomLeftText: context.l10n.poolShielded,
                              )
                            : null,
                        memoText: hasMemo ? memo : null,
                        memoExpanded: _messageExpanded,
                        noticeText: _phase == _SendStatusPhase.failed
                            ? (_error ?? context.l10n.commonSendFailed)
                            : isConsolidation &&
                                  _phase == _SendStatusPhase.succeeded &&
                                  widget.args.consolidationNeedsMoreBatches
                            ? context
                                  .l10n
                                  .sendConsolidateStatusMoreBatchesNotice
                            : isConsolidation &&
                                  _phase == _SendStatusPhase.succeeded &&
                                  widget
                                      .args
                                      .consolidationNeedsMoreAfterConfirmation
                            ? context.l10n
                                  .sendConsolidateStatusMoreAfterConfirmationNotice(
                                    kNoteConsolidationConfirmations,
                                  )
                            : _statusMessage,
                        onShowFullAddress:
                            isDonation || destination != null || isConsolidation
                            ? null
                            : () => setState(() => _showVerifyAddress = true),
                        onExpandMemo: () => setState(
                          () => _messageExpanded = !_messageExpanded,
                        ),
                        onRetry: _canRetryBroadcast
                            ? () => unawaited(_startBroadcast())
                            : null,
                        onOpenExplorer: canOpenExplorer
                            ? _openTransactionExplorer
                            : null,
                      ),
                    ),
                    if (_showVerifyAddress)
                      SendVerifyAddressOverlay(
                        accountUuid: widget.args.proposalAccountUuid,
                        address: widget.args.address.trim(),
                        isShieldedAddress: widget.args.isShielded,
                        isQuantumSafeAddress:
                            widget.args.addressType == 'quantum_safe',
                        onClose: () =>
                            setState(() => _showVerifyAddress = false),
                      ),
                    if (_showSaplingParamsPrompt)
                      Positioned.fill(
                        child: SaplingParamsPrompt(
                          onDownload: () => _resolveSaplingParamsDialog(true),
                          onCancel: () => _resolveSaplingParamsDialog(false),
                        ),
                      ),
                  ],
                ),
              ),
            ),
    );
  }
}
