import 'dart:async';
import 'dart:typed_data';
import '../widgets/vault_sign_dialog.dart';

import 'package:flutter/material.dart' show Colors;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../quantum_safe/quantum_safe_hardware.dart';
import '../../quantum_safe/quantum_safe_navigation.dart';
import '../../quantum_safe/quantum_vault_proposal_cleanup.dart';
import '../../ledger/services/ledger_failure_guidance.dart';
import '../../../../main.dart' show log;
import '../../../core/widgets/hybrid_encryption_indicator.dart';
import '../../../core/formatting/zec_amount.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_desktop_shell.dart';
import '../../../core/layout/app_pane_scroll_scaffold.dart';
import '../../../core/layout/app_layout.dart';
import '../../../core/layout/app_main_sidebar.dart';
import '../../../core/storage/wallet_paths.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_back_link.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_pane_modal_overlay.dart';
import '../../../core/widgets/review_info_row.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/zec_price_change_provider.dart';
import '../../../providers/rpc_endpoint_provider.dart';
import '../../../providers/rpc_endpoint_failover_provider.dart';
import '../../../core/navigation/external_action_guard_hold.dart';
import '../../../core/navigation/external_action_guard_provider.dart';
import '../../../core/navigation/app_back_resolver.dart';
import '../../../core/widgets/app_toast.dart';
import '../../../providers/sync_provider.dart';
import '../../../rust/api/keystone.dart' as rust_keystone;
import '../../../rust/api/sync.dart' as rust_sync;
import '../../address_book/models/address_book_contact.dart';
import '../../address_book/providers/address_book_provider.dart';
import '../../keystone/services/keystone_batch_signing.dart';
import '../../keystone/services/keystone_qr_config.dart';
import '../../migration/widgets/pool_migration_text.dart';
import '../../donation/widgets/donation_views.dart';
import '../../airgapped_signing/widgets/airgapped_signing_modal.dart';
import '../../ledger/ledger_bonsai.dart';
import '../../ledger/ledger_capability.dart';
import '../../ledger/services/ledger_signing_service.dart';
import '../../ledger/services/ledger_device_selection.dart';
import '../../ledger/services/ledger_signed_operation_service.dart';
import '../../ledger/widgets/ledger_device_app_prompt.dart';
import '../../ledger/widgets/ledger_signing_modal.dart';
import '../services/note_consolidation_service.dart';
import '../services/sapling_params.dart';
import '../services/send_flow.dart';
import 'keystone_send_scan_screen.dart';
import '../widgets/sapling_params_prompt.dart';
import '../widgets/send_recipient_resolver.dart';
import '../widgets/send_review_content_view.dart';
import '../widgets/send_verify_address_overlay.dart';
import '../../../core/zcash/network_upgrade_hold.dart';
import '../../../core/zcash/wallet_error_code.dart';

export '../services/send_flow.dart'
    show KeystoneBroadcastArgs, LedgerBroadcastArgs, SendReviewArgs;

enum _LedgerSendRecoveryAction {
  retrySigning,
  createNewTransaction,
  retryCheckpoint,
}

typedef LedgerSendBasePcztCreator =
    Future<List<int>> Function({
      required String dbPath,
      required String lightwalletdUrl,
      required String network,
      required BigInt proposalId,
      required String sendFlowId,
    });

typedef LedgerSendTexPcztsCreator =
    Future<rust_sync.TexPcztPairResult> Function({
      required String dbPath,
      required String lightwalletdUrl,
      required String network,
      required BigInt proposalId,
      required String sendFlowId,
    });

final ledgerSendBasePcztCreatorProvider = Provider<LedgerSendBasePcztCreator>(
  (_) => rust_sync.createPcztFromProposal,
);

final ledgerSendTexPcztsCreatorProvider = Provider<LedgerSendTexPcztsCreator>(
  (_) => rust_sync.createTexPcztsFromProposal,
);

class SendReviewScreen extends ConsumerStatefulWidget {
  const SendReviewScreen({super.key, required this.args})
    : hostReview = null,
      onCancelled = null,
      onSigned = null;

  /// A Vault move already has its own review. Only present the signer over it.
  const SendReviewScreen.vaultKeystone({
    super.key,
    required this.args,
    required Widget vaultReview,
    required VoidCallback this.onCancelled,
  }) : hostReview = vaultReview,
       onSigned = null;

  /// Only the signer, over the review of a flow that broadcasts by itself.
  const SendReviewScreen.signer({
    super.key,
    required this.args,
    required Widget this.hostReview,
    required VoidCallback this.onCancelled,
    required ValueChanged<Object> this.onSigned,
  });

  /// The review the signer stands over, or null when this is the review.
  final Widget? hostReview;

  /// Called once a cancelled signing request has released its proposal.
  final VoidCallback? onCancelled;

  /// Takes the [KeystoneBroadcastArgs] or [LedgerBroadcastArgs]. Without it
  /// they open the payment's status.
  final ValueChanged<Object>? onSigned;

  bool get _isVault => hostReview != null && onSigned == null;

  final SendReviewArgs args;

  @override
  ConsumerState<SendReviewScreen> createState() => _SendReviewScreenState();
}

class _SendReviewScreenState extends ConsumerState<SendReviewScreen> {
  late final ExternalActionGuardNotifier _externalActionGuard;
  ExternalActionLease? _externalActionLease;
  late final SyncNotifier _syncNotifier;
  QuantumVaultProposalCleanup? _vaultCleanup;
  late final LedgerPaymentSession _ledgerPayment;
  Future<bool>? _discardFuture;
  bool _cancelling = false;
  bool _proposalAbandoned = false;
  late SendReviewArgs _reviewArgs;
  int _signingGeneration = 0;
  Future<Object?>? _proposalConsumption;
  bool _reviewRecoveryFailed = false;
  bool _handoffToHardware = false;
  bool _showSaplingParamsPrompt = false;
  bool _messageExpanded = false;
  bool _showVerifyAddress = false;
  Completer<bool>? _saplingParamsPromptCompleter;
  AirgappedSigningModalPhase? _keystonePhase;
  String? _keystoneError;
  bool _canRetryKeystoneRequest = false;
  List<int>? _fundingResponse;
  List<String> _keystoneUrParts = const [];
  List<List<String>> _keystoneUrPartsByRound = const [];
  List<KeystoneBatchSigningRequest?> _keystoneBatchRequestsByRound = const [];
  bool _keystoneQuantumSafe = false;
  rust_sync.ApiKeystoneSigningTime? _keystoneSigningTime;

  /// What the reviewed payment moves to the account's new keys.
  BigInt _movedZatoshi = BigInt.zero;
  bool get _keystoneRequestReady =>
      _keystoneQuantumSafe || _keystonePcztsWithProofs.isNotEmpty;
  List<List<int>> _keystonePcztsWithProofs = const [];
  final List<List<int>> _keystoneSignatures = [];
  int _keystoneRound = 0;
  SaplingParamsStatus? _keystoneSaplingParams;
  LedgerConnectionScope _connectionScope = LedgerConnectionScope();
  LedgerSigningModalPhase? _ledgerPhase;
  LedgerSigningFailurePresentation? _ledgerFailure;
  _LedgerSendRecoveryAction? _ledgerRecoveryAction;
  int _ledgerAttemptGeneration = 0;
  List<List<int>>? _ledgerBasePczts;
  Future<List<List<int>>>? _ledgerBasePcztsFuture;
  List<List<int>>? _ledgerSignerPczts;
  List<List<int>>? _ledgerPcztsWithProofs;
  Future<void>? _ledgerProofsFuture;
  bool _ledgerDrainingFailure = false;
  bool _ledgerResumingApproval = false;
  bool _ledgerCheckpointStarted = false;
  final List<List<int>> _ledgerSignedPczts = [];
  int _ledgerRound = 0;
  late final String _ledgerOperationId;
  late final LedgerOperationCanceller _cancelLedgerOperation;

  @override
  void initState() {
    super.initState();
    _reviewArgs = widget.args;
    if (widget._isVault) {
      _vaultCleanup = ref.read(quantumVaultProposalCleanupProvider);
    }
    _externalActionGuard = ref.read(externalActionGuardProvider.notifier);
    _syncNotifier = ref.read(syncProvider.notifier);
    _ledgerPayment = ref.read(ledgerPaymentSessionProvider);
    _cancelLedgerOperation = ref.read(ledgerOperationCancellerProvider);
    _ledgerOperationId =
        'send:${widget.args.proposalAccountUuid}:${widget.args.sendFlowId}';
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _externalActionLease ??= _externalActionGuard.acquire();
      ref.read(appLayoutProvider.notifier).setMode(AppLayoutMode.large);
      unawaited(_loadKeystoneSigningTime());
      unawaited(_loadMovedToNewKeys());
      if (widget.hostReview != null) {
        ref
                .read(accountProvider.notifier)
                .isLedgerAccount(widget.args.proposalAccountUuid)
            ? _showLedgerSigningModal()
            : _showAirgappedSigningModal();
      }
    });
  }

  /// Reads how long the Keystone takes over the reviewed Quantum-Safe payment,
  /// for the review row and the reply scanner.
  Future<void> _loadKeystoneSigningTime() async {
    final args = _reviewArgs;
    if (args.usesTexFlow ||
        !ref.read(bonsaiHardwareEnabledProvider) ||
        ref
                .read(accountProvider.notifier)
                .hardwareSignerKindForAccount(args.proposalAccountUuid) !=
            HardwareSignerKind.keystone) {
      return;
    }
    try {
      final time = await rust_sync.bonsaiKeystoneSigningTime(
        dbPath: await getWalletDbPath(),
        proposalId: args.proposalId,
        sendFlowId: args.sendFlowId,
      );
      if (!mounted || !identical(args, _reviewArgs)) return;
      setState(() => _keystoneSigningTime = time);
    } catch (error) {
      log('SendReview: Keystone signing time unavailable: $error');
    }
  }

  /// Reads what a payment from old keys leaves for the new ones.
  Future<void> _loadMovedToNewKeys() async {
    final args = _reviewArgs;
    try {
      final moved = await rust_sync.paymentMovedToNewKeys(
        proposalId: args.proposalId,
        sendFlowId: args.sendFlowId,
      );
      if (!mounted || !identical(args, _reviewArgs)) return;
      setState(() => _movedZatoshi = moved ?? BigInt.zero);
    } catch (error) {
      log('SendReview: amount moved to new keys unavailable: $error');
    }
  }

  @override
  void dispose() {
    final promptCompleter = _saplingParamsPromptCompleter;
    _saplingParamsPromptCompleter = null;
    if (promptCompleter != null && !promptCompleter.isCompleted) {
      promptCompleter.complete(false);
    }
    _ledgerAttemptGeneration++;
    if (_ledgerPhase != null &&
        !_handoffToHardware &&
        !_ledgerSigningComplete) {
      unawaited(_cancelLedgerOperation());
    }
    // Approval alone does not transfer the proposal. Once saving starts, a
    // native commit may succeed after disposal, so preserve its reservation.
    final discard =
        _handoffToHardware ||
            _ledgerCheckpointStarted ||
            _ledgerPayment.owns(_reviewArgs)
        ? null
        : _scheduleDiscard();
    _releaseExternalActionLease(after: discard);
    super.dispose();
  }

  Future<bool> _scheduleDiscard() {
    _proposalAbandoned = true;
    final args = _reviewArgs;
    return _discardFuture ??=
        () async {
          try {
            await _proposalConsumption;
          } catch (_) {
            // A failed creator still needs idempotent proposal cleanup.
          }
          if (_vaultCleanup case final cleanup?) {
            return cleanup.release(args, _syncNotifier);
          }
          return discardSendProposal(
            proposalId: args.proposalId,
            sendFlowId: args.sendFlowId,
            logContext: 'SendReview',
            syncNotifier: _syncNotifier,
            accountUuid: args.proposalAccountUuid,
          );
        }().then((released) {
          if (!released) _discardFuture = null;
          return released;
        });
  }

  void _releaseExternalActionLease({Future<void>? after}) {
    final lease = _externalActionLease;
    _externalActionLease = null;
    if (lease == null) return;
    if (after == null) {
      lease.releaseAfterNavigation();
      return;
    }
    // The route is already gone, but Rust may still hold the selected inputs.
    // Do not re-drain the parked request until that release has completed.
    unawaited(after.whenComplete(lease.release));
  }

  String _formatAmount(BigInt zatoshi) {
    return ZecAmount.fromZatoshi(zatoshi).activityDetail.toString();
  }

  String _formatFee(BigInt zatoshi) {
    return ZecAmount.fromZatoshi(zatoshi).fee.toString();
  }

  void _toggleMessageExpanded() {
    setState(() {
      _messageExpanded = !_messageExpanded;
    });
  }

  bool _preparingStatus = false;
  Future<void> _handleSend() async {
    if (_preparingStatus) return;
    if (_reviewRecoveryFailed) {
      await _cancelSigningAndRefreshReview();
      return;
    }
    if (_cancelling || _proposalAbandoned) return;
    final signerKind = ref
        .read(accountProvider.notifier)
        .hardwareSignerKindForAccount(_reviewArgs.proposalAccountUuid);
    if (signerKind == HardwareSignerKind.ledger &&
        !isLedgerBonsaiProposal(ref, _reviewArgs)) {
      _showLedgerSigningModal();
      return;
    }
    if (signerKind == HardwareSignerKind.keystone) {
      _showAirgappedSigningModal();
      return;
    }
    if (signerKind == HardwareSignerKind.ledger) {
      // A retried payment keeps its flow id; its status starts from no step.
      ref.read(ledgerBonsaiPaymentProgressProvider.notifier).clear();
    }

    _preparingStatus = true;
    try {
      // Ledger PQ signs on the status route, after the user confirms.
      final review = signerKind == HardwareSignerKind.ledger
          ? _reviewArgs
          : await prepareSendStatus(ref, _reviewArgs, signerKind);
      if (!mounted || _proposalAbandoned) return;
      if (review == null) {
        await _cancelSigningAndRefreshReview();
        return;
      }
      ref.read(sendStatusRoutePayloadProvider.notifier).retain(review);
      _releaseExternalActionLease();
      // Status now owns the signed payment, including any retry or release.
      if (review is VaultSignedReview) _handoffToHardware = true;
      final result = await context.push<Object?>(
        sendStatusRouteLocation(review.sendFlowId),
        extra: review,
      );
      if (!mounted) return;
      if (result is! LedgerReviewReturn) {
        if (_reviewArgs.flowKind == SendFlowKind.consolidation) {
          _handoffToHardware = true;
          _returnConsolidationResult(result);
        }
        return;
      }
      _externalActionLease ??= _externalActionGuard.acquire();
      // Status already discarded this handle and refreshed the locked inputs.
      _discardFuture = Future.value(true);
      if (result == LedgerReviewReturn.notAccepted) {
        showAppToast(context, context.l10n.ledgerFailureMsgRejectedNewRequest);
      }
      await _cancelSigningAndRefreshReview();
    } finally {
      _preparingStatus = false;
    }
  }

  void _showLedgerSigningModal() {
    if (_ledgerPhase != null) return;
    _connectionScope = LedgerConnectionScope();
    final generation = ++_ledgerAttemptGeneration;
    setState(() {
      _ledgerPhase = LedgerSigningModalPhase.preparing;
      _ledgerFailure = null;
      _ledgerRecoveryAction = null;
    });
    unawaited(_prepareAndSignWithLedger(generation));
  }

  bool _isCurrentLedgerAttempt(int generation) {
    return mounted && generation == _ledgerAttemptGeneration;
  }

  bool get _ledgerSigningComplete {
    final pczts = _ledgerBasePczts;
    return pczts != null &&
        pczts.isNotEmpty &&
        _ledgerSignedPczts.length == pczts.length;
  }

  Future<void> _prepareAndSignWithLedger(int generation) async {
    Future<void>? signing;
    try {
      final dbPath = await ref.read(ledgerWalletDbPathProvider)();
      if (!_isCurrentLedgerAttempt(generation)) return;
      var saplingParams = await loadSaplingParamsStatus();
      if (!_isCurrentLedgerAttempt(generation)) return;

      if (_reviewArgs.needsSaplingParams && !saplingParams.complete) {
        final confirmed = await _showDownloadPrompt();
        if (!_isCurrentLedgerAttempt(generation)) return;
        if (!confirmed) {
          setState(() {
            _ledgerPhase = null;
            _ledgerFailure = null;
            _ledgerRecoveryAction = null;
          });
          return;
        }
        await downloadMissingSaplingParams(
          saplingParams,
          log: (message) => log('SendReview Ledger: $message'),
        );
        if (!_isCurrentLedgerAttempt(generation)) return;
        saplingParams = await loadSaplingParamsStatus();
        if (!_isCurrentLedgerAttempt(generation)) return;
      }

      // PCZT creation consumes the proposal; select the live route once and
      // never retry the consumed proposal through a generic failover runner.
      final endpoint = await ref
          .read(rpcEndpointFailoverProvider.notifier)
          .ensureReady();
      if (!_isCurrentLedgerAttempt(generation)) return;
      final pczts = await _getOrCreateLedgerBasePczts(
        dbPath: dbPath,
        lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
        network: endpoint.networkName,
      );
      if (!_isCurrentLedgerAttempt(generation)) return;

      var signerPczts = _ledgerSignerPczts;
      if (signerPczts == null) {
        final redacted = <List<int>>[];
        for (final pczt in pczts) {
          redacted.add(
            List<int>.unmodifiable(
              await rust_sync.redactPcztForSigner(pcztBytes: pczt),
            ),
          );
          if (!_isCurrentLedgerAttempt(generation)) return;
        }
        signerPczts = List<List<int>>.unmodifiable(redacted);
        _ledgerSignerPczts = signerPczts;
      }

      final proving = _prepareLedgerProofs(pczts, saplingParams).then<void>(
        (_) {},
        onError: (Object error, StackTrace stack) =>
            Error.throwWithStackTrace(_LedgerProofFailure(error), stack),
      );
      signing = _signPendingLedgerPczts(generation, signerPczts);
      await Future.wait([proving, signing], eagerError: true);
      if (!_isCurrentLedgerAttempt(generation)) return;
      setState(() {
        _ledgerPhase = LedgerSigningModalPhase.saving;
        _ledgerFailure = null;
        _ledgerRecoveryAction = null;
      });
    } catch (e, st) {
      log('SendReview._prepareAndSignWithLedger: ERROR: $e\n$st');
      if (!_isCurrentLedgerAttempt(generation)) return;
      if (e is _LedgerProofFailure) {
        final recoveryGeneration = ++_ledgerAttemptGeneration;
        setState(() => _ledgerDrainingFailure = true);
        if (!_ledgerSigningComplete) {
          try {
            await _cancelLedgerOperation();
          } catch (error, stack) {
            log('SendReview proof failure cancellation: $error\n$stack');
          }
          try {
            await signing;
          } catch (_) {
            // Preserve the proof failure as the recovery reason.
          }
          // A cancelled guard cannot be reused by the next signing round.
          _connectionScope.changeConnection();
        }
        if (!_isCurrentLedgerAttempt(recoveryGeneration)) return;
        setState(() {
          _ledgerDrainingFailure = false;
          _ledgerPhase = LedgerSigningModalPhase.failed;
          _ledgerFailure = LedgerSigningFailurePresentation(
            title: context.l10n.sendLedgerCouldNotFinishTitle,
            statusLabel: context.l10n.commonActionNeeded,
            actionNeeded: true,
            message: _ledgerSigningComplete
                ? context.l10n.sendLedgerKeepOpenRetry
                : context.l10n.sendLedgerCouldNotPrepare,
            showDeviceAppPrompt: false,
            actionLabel: context.l10n.commonTryAgain,
          );
          _ledgerRecoveryAction = _LedgerSendRecoveryAction.retrySigning;
        });
        return;
      }
      _setLedgerPreSignatureFailure(e);
      return;
    }

    await _checkpointSignedLedgerOperation(generation);
  }

  Future<void> _prepareLedgerProofs(
    List<List<int>> pczts,
    SaplingParamsStatus params,
  ) {
    if (_ledgerPcztsWithProofs != null) return Future<void>.value();
    if (_ledgerProofsFuture case final existing?) return existing;
    // Retries share proof work; cancellation ends the proposal generation.
    final proposalGeneration = _signingGeneration;
    bool current() =>
        mounted &&
        !_cancelling &&
        !_proposalAbandoned &&
        proposalGeneration == _signingGeneration &&
        identical(_ledgerBasePczts, pczts);
    final needsSaplingParams = _reviewArgs.needsSaplingParams;
    final work = () async {
      final proved = <List<int>>[];
      for (final pczt in pczts) {
        proved.add(
          List<int>.unmodifiable(
            await rust_sync.addProofsToPczt(
              pcztBytes: pczt,
              spendParamsPath: needsSaplingParams ? params.spendPath : null,
              outputParamsPath: needsSaplingParams ? params.outputPath : null,
            ),
          ),
        );
        if (!current()) return;
      }
      _ledgerPcztsWithProofs = List<List<int>>.unmodifiable(proved);
    }();
    _ledgerProofsFuture = work;
    unawaited(
      work.then<void>(
        (_) {},
        onError: (Object error, StackTrace stack) {
          if (identical(_ledgerProofsFuture, work)) _ledgerProofsFuture = null;
        },
      ),
    );
    return work;
  }

  Future<void> _signPendingLedgerPczts(
    int generation,
    List<List<int>> signerPczts,
  ) async {
    for (
      var index = _ledgerSignedPczts.length;
      index < signerPczts.length;
      index++
    ) {
      if (!_isCurrentLedgerAttempt(generation)) return;
      setState(() {
        _ledgerRound = index;
        _ledgerPhase = LedgerSigningModalPhase.awaitingDevice;
      });
      final signed = await _connectionScope.run(
        () => ref.read(ledgerPcztSignerProvider)(
          _reviewArgs.proposalAccountUuid,
          signerPczts[index],
        ),
      );
      if (!_isCurrentLedgerAttempt(generation)) return;
      _ledgerSignedPczts.add(List<int>.unmodifiable(signed));
    }
    if (_isCurrentLedgerAttempt(generation) && _ledgerPcztsWithProofs == null) {
      setState(() => _ledgerPhase = LedgerSigningModalPhase.finishing);
    }
  }

  Future<List<List<int>>> _getOrCreateLedgerBasePczts({
    required String dbPath,
    required String lightwalletdUrl,
    required String network,
  }) async {
    final cachedPczts = _ledgerBasePczts;
    if (cachedPczts != null) return cachedPczts;

    final existingFuture = _ledgerBasePcztsFuture;
    if (existingFuture != null) return existingFuture;

    final creationFuture =
        (_reviewArgs.usesTexFlow
                ? ref
                      .read(ledgerSendTexPcztsCreatorProvider)(
                        dbPath: dbPath,
                        lightwalletdUrl: lightwalletdUrl,
                        network: network,
                        proposalId: _reviewArgs.proposalId,
                        sendFlowId: _reviewArgs.sendFlowId,
                      )
                      .then((result) => result.pczts)
                : ref
                      .read(ledgerSendBasePcztCreatorProvider)(
                        dbPath: dbPath,
                        lightwalletdUrl: lightwalletdUrl,
                        network: network,
                        proposalId: _reviewArgs.proposalId,
                        sendFlowId: _reviewArgs.sendFlowId,
                      )
                      .then((pczt) => <List<int>>[pczt]))
            .then<List<List<int>>>((createdPczts) {
              final cached = List<List<int>>.unmodifiable(
                createdPczts.map(List<int>.unmodifiable),
              );
              _ledgerBasePczts ??= cached;
              return _ledgerBasePczts!;
            });
    _ledgerBasePcztsFuture = creationFuture;
    _proposalConsumption = creationFuture;
    try {
      return await creationFuture;
    } finally {
      if (identical(_ledgerBasePcztsFuture, creationFuture)) {
        _ledgerBasePcztsFuture = null;
      }
    }
  }

  void _setLedgerPreSignatureFailure(Object error) {
    final raw = error.toString();
    final lower = raw.toLowerCase();
    final guidance = ledgerFailureGuidance(context.l10n, error);
    final appInstruction = ledgerZcashAppOpenErrorInstruction(
      context.l10n,
      ref.read(rpcEndpointProvider).networkName,
    );
    late final LedgerSigningFailurePresentation failure;
    late final _LedgerSendRecoveryAction? action;

    final upgradeHold = networkUpgradeHoldMessage(context.l10n, error);
    if (upgradeHold != null) {
      // Rust refused the PCZT at the live tip; the device was never asked.
      // Nothing to do here until the upgrade, so only Cancel remains.
      failure = LedgerSigningFailurePresentation(
        title: networkUpgradeHoldActionLabel(context.l10n),
        statusLabel: context.l10n.commonActionNeeded,
        actionNeeded: true,
        message: upgradeHold,
        showDeviceAppPrompt: false,
        showConnectionPicker: false,
      );
      action = null;
    } else if (lower.contains('proposal not found') ||
        lower.contains('send flow mismatch')) {
      failure = LedgerSigningFailurePresentation(
        title: context.l10n.commonTransactionExpired,
        statusLabel: context.l10n.sendLedgerStatusNewTransactionRequired,
        actionNeeded: false,
        message: context.l10n.sendLedgerExpiredMessage,
        showDeviceAppPrompt: false,
        actionLabel: context.l10n.sendLedgerCreateNewTransaction,
      );
      action = _LedgerSendRecoveryAction.createNewTransaction;
    } else if (isLedgerMemoHashUnsupported(error)) {
      failure = ledgerMemoHashUpdateFailure(context.l10n);
      action = _LedgerSendRecoveryAction.retrySigning;
    } else if (ledgerAppUpdateRequiredVersion(error) case final version?) {
      failure = ledgerAppUpdateFailure(context.l10n, version: version);
      action = _LedgerSendRecoveryAction.retrySigning;
    } else if (lower.contains('sapling')) {
      failure = LedgerSigningFailurePresentation(
        title: context.l10n.sendLedgerSigningUnavailableTitle,
        statusLabel: context.l10n.sendLedgerStatusUnsupportedTransaction,
        actionNeeded: false,
        message: context.l10n.ledgerFailureMsgSaplingRecipient,
        showDeviceAppPrompt: false,
      );
      action = null;
    } else if (guidance != null && !guidance.retryable) {
      // Retrying the same request fails the same way on the device.
      failure = LedgerSigningFailurePresentation(
        requestFailure: LedgerRequestFailure.fromError(error),
        title: LedgerRequestFailure.fromError(error).title(context.l10n),
        statusLabel: context.l10n.sendLedgerStatusNewTransactionRequired,
        actionNeeded: false,
        message: guidance.message,
        showDeviceAppPrompt: false,
        actionLabel: context.l10n.sendLedgerCreateNewTransaction,
      );
      action = _LedgerSendRecoveryAction.createNewTransaction;
    } else if (guidance != null) {
      failure = LedgerSigningFailurePresentation(
        requestFailure: LedgerRequestFailure.fromError(error),
        title: context.l10n.commonLedgerNeedsAttention,
        statusLabel: context.l10n.commonActionNeeded,
        actionNeeded: true,
        message: guidance.message,
        showDeviceAppPrompt: guidance.showDeviceAppPrompt,
        bluetoothRecovery: guidance.bluetoothRecovery,
        pairingRecovery: guidance.pairingRecovery,
        pairingInvalid: guidance.pairingInvalid,
        actionLabel: context.l10n.commonTryAgain,
      );
      action = _LedgerSendRecoveryAction.retrySigning;
    } else {
      final message = switch (LedgerRequestFailure.fromError(error)) {
        LedgerRequestFailure.declined =>
          context.l10n.sendLedgerRejectedOnDevice,
        LedgerRequestFailure.transportLost =>
          ledgerUsbErrorMessage(
                context.l10n,
                error,
                appInstruction: appInstruction,
              ) ??
              context.l10n.sendLedgerConnectAndUnlock(appInstruction),
        _ => context.l10n.commonLedgerSigningCouldNotBeCompleted,
      };
      failure = LedgerSigningFailurePresentation(
        requestFailure: LedgerRequestFailure.fromError(error),
        title: context.l10n.commonLedgerSigningFailed,
        statusLabel: context.l10n.commonActionNeeded,
        actionNeeded: true,
        message: message,
        showDeviceAppPrompt: false,
        actionLabel: context.l10n.commonTryAgain,
      );
      action = _LedgerSendRecoveryAction.retrySigning;
    }

    setState(() {
      _ledgerPhase = LedgerSigningModalPhase.failed;
      _ledgerFailure = failure;
      _ledgerRecoveryAction = action;
    });
  }

  Future<void> _checkpointSignedLedgerOperation(int generation) async {
    final pcztsWithProofs = _ledgerPcztsWithProofs;
    if (pcztsWithProofs == null || !_ledgerSigningComplete) return;

    final String? checkpointTxids;
    try {
      final operationService = ref.read(ledgerSignedOperationServiceProvider);
      if (pcztsWithProofs.length == 1) {
        _ledgerCheckpointStarted = true;
        checkpointTxids = await operationService.checkpoint(
          operationId: _ledgerOperationId,
          accountUuid: _reviewArgs.proposalAccountUuid,
          kind: LedgerSignedOperationKind.send,
          pcztWithProofsBytes: pcztsWithProofs.single,
          pcztWithSignaturesBytes: _ledgerSignedPczts.single,
        );
      } else if (operationService
          case final LedgerSignedOperationBatchCheckpointService batchService) {
        _ledgerCheckpointStarted = true;
        checkpointTxids = await batchService.checkpointBatch(
          operationId: _ledgerOperationId,
          accountUuid: _reviewArgs.proposalAccountUuid,
          kind: LedgerSignedOperationKind.send,
          pcztsWithProofs: pcztsWithProofs,
          pcztsWithSignatures: _ledgerSignedPczts,
        );
      } else {
        throw StateError(
          'Ledger operation service does not support PCZT batches',
        );
      }
    } catch (e, st) {
      log('SendReview._checkpointSignedLedgerOperation: ERROR: $e\n$st');
      if (!_isCurrentLedgerAttempt(generation)) return;
      final terminal = isTerminalLedgerSignedOperationError(e);
      setState(() {
        _ledgerPhase = LedgerSigningModalPhase.failed;
        _ledgerFailure = LedgerSigningFailurePresentation(
          title: terminal
              ? context.l10n.sendLedgerSignedNeedsAttentionTitle
              : context.l10n.sendLedgerCouldNotSaveTitle,
          statusLabel: terminal
              ? context.l10n.sendLedgerStatusRecoveryRequired
              : context.l10n.sendLedgerStatusSignaturePreserved,
          actionNeeded: false,
          message: terminal
              ? context.l10n.sendLedgerCouldNotVerifySaved
              : context.l10n.sendLedgerSignaturePreservedMessage,
          showDeviceAppPrompt: false,
          actionLabel: terminal ? null : context.l10n.commonRetrySaving,
        );
        _ledgerRecoveryAction = terminal
            ? null
            : _LedgerSendRecoveryAction.retryCheckpoint;
      });
      return;
    }

    if (!_isCurrentLedgerAttempt(generation)) return;
    _handoffToHardware = true;
    setState(() {
      _ledgerPhase = null;
      _ledgerFailure = null;
      _ledgerRecoveryAction = null;
    });
    final statusArgs = LedgerBroadcastArgs(
      checkpointTxids: checkpointTxids,
      reviewArgs: _reviewArgs,
      operationId: _ledgerOperationId,
    );
    await _openHardwareStatus(statusArgs);
  }

  Future<void> _openHardwareStatus(Object statusArgs) async {
    if (widget.onSigned case final onSigned?) {
      onSigned(statusArgs);
      return;
    }
    ref.read(sendStatusRoutePayloadProvider.notifier).retain(statusArgs);
    final location = sendStatusRouteLocation(_reviewArgs.sendFlowId);
    if (_reviewArgs.flowKind == SendFlowKind.consolidation) {
      // Preserve the composer below review. Once status owns this proposal,
      // never return the user to a review that could submit it again.
      final result = await context.push<Object?>(location, extra: statusArgs);
      _returnConsolidationResult(result);
    } else if (widget._isVault) {
      unawaited(context.push<void>(location, extra: statusArgs));
    } else {
      context.go(location, extra: statusArgs);
    }
  }

  void _returnConsolidationResult(Object? result) {
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    if (context.canPop()) {
      context.pop((
        args: _reviewArgs,
        phase: result is SendBroadcastPhase
            ? result
            : SendBroadcastPhase.failed,
      ));
    } else {
      context.go('/send');
    }
  }

  void _returnToSend() {
    ref.read(sendStatusRoutePayloadProvider.notifier).clear();
    if (_reviewArgs.flowKind == SendFlowKind.consolidation &&
        context.canPop()) {
      context.pop();
    } else {
      context.go('/send');
    }
  }

  Future<void> _dismissLedgerSigningModal() async {
    if (_ledgerPhase == null ||
        _ledgerSigningComplete ||
        _cancelling ||
        _ledgerDrainingFailure) {
      return;
    }
    _ledgerAttemptGeneration++;
    _resolveSaplingParamsDialog(false);
    setState(() => _cancelling = true);
    try {
      await _cancelLedgerOperation();
    } catch (e, st) {
      log('SendReview._dismissLedgerSigningModal: ERROR: $e\n$st');
    }
    if (!mounted) return;
    // The shared recovery drains the creator, releases inputs and refreshes
    // balance before constructing a new proposal with the preserved form.
    _cancelling = false;
    await _cancelSigningAndRefreshReview();
  }

  void _retryLedgerSigning() {
    if (_cancelling || _ledgerDrainingFailure) return;
    if (_ledgerPhase != LedgerSigningModalPhase.failed ||
        _ledgerRecoveryAction != _LedgerSendRecoveryAction.retrySigning ||
        (_ledgerSigningComplete && _ledgerPcztsWithProofs != null)) {
      return;
    }
    final generation = ++_ledgerAttemptGeneration;
    setState(() {
      _ledgerResumingApproval = _ledgerSignerPczts != null;
      _ledgerPhase = _ledgerSigningComplete
          ? LedgerSigningModalPhase.finishing
          : LedgerSigningModalPhase.preparing;
      _ledgerFailure = null;
      _ledgerRecoveryAction = null;
    });
    unawaited(_prepareAndSignWithLedger(generation));
  }

  void _retryLedgerCheckpoint() {
    if (_ledgerPhase != LedgerSigningModalPhase.failed ||
        _ledgerRecoveryAction != _LedgerSendRecoveryAction.retryCheckpoint ||
        !_ledgerSigningComplete) {
      return;
    }
    final generation = ++_ledgerAttemptGeneration;
    setState(() {
      _ledgerPhase = LedgerSigningModalPhase.saving;
      _ledgerFailure = null;
      _ledgerRecoveryAction = null;
    });
    unawaited(_checkpointSignedLedgerOperation(generation));
  }

  void _createNewLedgerTransaction() {
    if (_ledgerRecoveryAction !=
        _LedgerSendRecoveryAction.createNewTransaction) {
      return;
    }
    _ledgerAttemptGeneration++;
    unawaited(_leaveReview(widget.onCancelled ?? _returnToSend));
  }

  void _handleLedgerRecoveryAction() {
    if (_cancelling) return;
    switch (_ledgerRecoveryAction) {
      case _LedgerSendRecoveryAction.retrySigning:
        _retryLedgerSigning();
      case _LedgerSendRecoveryAction.createNewTransaction:
        _createNewLedgerTransaction();
      case _LedgerSendRecoveryAction.retryCheckpoint:
        _retryLedgerCheckpoint();
      case null:
        return;
    }
  }

  Future<void> _leaveReview(VoidCallback navigate) async {
    if (_cancelling) return;
    setState(() => _cancelling = true);
    final released = await _scheduleDiscard();
    if (!mounted) return;
    if (released) {
      navigate();
      return;
    }
    final error = context.l10n.commonCancelFailedRetry;
    setState(() {
      _cancelling = false;
      if (_keystonePhase != null) {
        _keystonePhase = AirgappedSigningModalPhase.failed;
        _keystoneError = error;
      }
    });
    showAppToast(
      context,
      error,
      iconName: AppIcons.warningCircle,
      tone: AppToastTone.destructive,
    );
  }

  void _handleCancel() => unawaited(
    _leaveReview(
      _reviewArgs.flowKind == SendFlowKind.consolidation
          ? _returnToSend
          : () => _reviewArgs.fromVault
                ? returnToQuantumSafeStorage(context)
                : context.go(switch (_reviewArgs.flowKind) {
                    SendFlowKind.donation => '/donation',
                    SendFlowKind.quantumSafeMoveIn ||
                    SendFlowKind.quantumSafeMoveOut => sendFlowExitLocation(
                      _reviewArgs.flowKind,
                    ),
                    SendFlowKind.send || SendFlowKind.consolidation => '/send',
                    SendFlowKind.poolMigration => sendFlowExitLocation(
                      _reviewArgs.flowKind,
                    ),
                  }),
    ),
  );

  Future<void> _handleDonationBack() => _ledgerPhase != null
      ? _dismissLedgerSigningModal()
      : _keystonePhase != null
      ? _cancelSigningAndRefreshReview()
      : _leaveReview(() {
          if (context.canPop()) {
            context.pop();
          } else {
            context.go('/donation');
          }
        });

  void _showAirgappedSigningModal() {
    if ((_keystonePhase != null && !_canRetryKeystoneRequest) ||
        _proposalAbandoned ||
        _cancelling) {
      return;
    }
    setState(() {
      _canRetryKeystoneRequest = false;
      _fundingResponse = null;
      _keystonePhase = AirgappedSigningModalPhase.preparing;
      _keystoneError = null;
      _keystoneUrParts = const [];
      _keystoneUrPartsByRound = const [];
      _keystoneBatchRequestsByRound = const [];
      _keystoneQuantumSafe = false;
      _keystonePcztsWithProofs = const [];
      _keystoneSignatures.clear();
      _keystoneRound = 0;
      _keystoneSaplingParams = null;
    });
    unawaited(_prepareKeystonePczt(++_signingGeneration));
  }

  Future<bool> _showDownloadPrompt() {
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

  Future<void> _prepareKeystonePczt(int generation) async {
    bool isCurrent() =>
        mounted && !_proposalAbandoned && generation == _signingGeneration;
    final args = _reviewArgs;
    try {
      final dbPath = await getWalletDbPath();
      if (!isCurrent()) return;
      final saplingParams = await loadSaplingParamsStatus();
      if (!isCurrent()) return;

      if (args.needsSaplingParams && !saplingParams.complete) {
        final confirmed = await _showDownloadPrompt();
        if (!isCurrent()) return;
        if (!confirmed) {
          unawaited(_scheduleDiscard());
          if (!mounted) return;
          setState(() {
            _keystonePhase = AirgappedSigningModalPhase.failed;
            _keystoneError = context.l10n.commonSigningCancelledBeforeParams;
          });
          return;
        }

        await downloadMissingSaplingParams(
          saplingParams,
          log: (message) => log('SendReview Keystone: $message'),
        );
      }

      if (!isCurrent()) return;
      final currentSaplingParams = await loadSaplingParamsStatus();
      if (!isCurrent()) return;
      _keystoneSaplingParams = currentSaplingParams;
      final endpoint = await ref
          .read(rpcEndpointFailoverProvider.notifier)
          .ensureReady();
      if (!isCurrent()) return;

      // Only builds with hardware vault signing make Quantum-Safe proposals
      // for a Keystone.
      final quantumSafe =
          !args.usesTexFlow && ref.read(bonsaiHardwareEnabledProvider)
          ? await prepareKeystoneSignRequest(
              ref,
              proposalId: args.proposalId,
              sendFlowId: args.sendFlowId,
              accountUuid: args.proposalAccountUuid,
              dbPath: dbPath,
              lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
            )
          : null;
      if (!isCurrent()) return;
      if (quantumSafe != null) {
        final urParts = await rust_keystone.encodePcztUrParts(
          pcztBytes: quantumSafe,
          maxFragmentLen: BigInt.from(keystoneQrFragmentLength),
        );
        if (!isCurrent()) return;
        setState(() {
          _keystoneQuantumSafe = true;
          _keystonePhase = AirgappedSigningModalPhase.ready;
          _keystoneUrPartsByRound = [urParts];
          _keystoneBatchRequestsByRound = [null];
          _keystoneUrParts = urParts;
        });
        return;
      }

      final texFuture = args.usesTexFlow
          ? rust_sync.createTexPcztsFromProposal(
              dbPath: dbPath,
              lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
              network: endpoint.networkName,
              proposalId: args.proposalId,
              sendFlowId: args.sendFlowId,
            )
          : null;
      _proposalConsumption = texFuture;
      final texPczts = await texFuture;
      if (!isCurrent()) return;
      final pcztFuture = texPczts == null
          ? rust_sync.createPcztFromProposal(
              dbPath: dbPath,
              lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
              network: endpoint.networkName,
              proposalId: args.proposalId,
              sendFlowId: args.sendFlowId,
            )
          : null;
      if (pcztFuture != null) _proposalConsumption = pcztFuture;
      final pczts = texPczts?.pczts ?? [await pcztFuture!];
      if (!isCurrent()) return;
      final urPartsByRound = <List<String>>[];
      final batchRequestsByRound = <KeystoneBatchSigningRequest?>[];
      final signerPczts = texPczts?.signerPczts;
      for (var index = 0; index < pczts.length; index++) {
        if (args.usesTexFlow) {
          final redacted = signerPczts![index];
          urPartsByRound.add(
            await rust_keystone.encodePcztUrParts(
              pcztBytes: redacted,
              maxFragmentLen: BigInt.from(keystoneQrFragmentLength),
            ),
          );
          batchRequestsByRound.add(null);
        } else {
          final request = await buildKeystoneBatchSigningRequest(
            requestId: 'vizor-send-${args.sendFlowId}-transaction-${index + 1}',
            pczts: [
              KeystoneBatchPcztSource(
                id: 'send-transaction-${index + 1}',
                pcztBytes: pczts[index],
              ),
            ],
          );
          urPartsByRound.add(request.urParts);
          batchRequestsByRound.add(request);
        }
      }

      if (!isCurrent()) return;
      setState(() {
        _keystonePhase = AirgappedSigningModalPhase.ready;
        _keystoneUrPartsByRound = urPartsByRound;
        _keystoneBatchRequestsByRound = batchRequestsByRound;
        _keystoneUrParts = urPartsByRound.first;
      });

      final proofs = <List<int>>[];
      for (final pczt in pczts) {
        proofs.add(
          await rust_sync.addProofsToPczt(
            pcztBytes: pczt,
            spendParamsPath: args.needsSaplingParams
                ? currentSaplingParams.spendPath
                : null,
            outputParamsPath: args.needsSaplingParams
                ? currentSaplingParams.outputPath
                : null,
          ),
        );
      }

      if (!isCurrent()) return;
      setState(() {
        _keystonePcztsWithProofs = proofs;
      });
    } on PublicRecoveryCancelled {
      if (isCurrent()) await _cancelSigningAndRefreshReview();
    } catch (e, st) {
      log('SendReview._prepareKeystonePczt: ERROR: $e\n$st');
      if (!isCurrent()) return;
      final retry =
          walletErrorCode(e) == rust_sync.ApiWalletErrorCode.retryAfterRecovery;
      if (!retry) unawaited(_scheduleDiscard());
      if (!mounted) return;
      setState(() {
        _canRetryKeystoneRequest = retry;
        _keystonePhase = AirgappedSigningModalPhase.failed;
        _keystoneError = _friendlyKeystoneError(e);
      });
    }
  }

  String _friendlyKeystoneError(Object error) {
    final upgradeHold = keystoneRequestErrorMessage(context.l10n, error);
    if (upgradeHold != null) return upgradeHold;
    final lower = error.toString().toLowerCase();
    if (lower.contains('proposal not found') ||
        lower.contains('send flow mismatch')) {
      return context.l10n.commonSigningExpired;
    }
    final batchError = keystoneBatchSigningFriendlyError(context.l10n, error);
    if (batchError != null) return batchError;
    final saplingClosed = saplingRecipientClosedMessage(context.l10n, error);
    if (saplingClosed != null) return saplingClosed;
    if (lower.contains('sapling') || lower.contains('download')) {
      return context.l10n.commonProvingParamsFailed;
    }
    return context.l10n.sendKeystonePrepareFailedReturnToSend;
  }

  Future<void> _cancelSigningAndRefreshReview() async {
    if (_cancelling) return;
    final isLedger = ref
        .read(accountProvider.notifier)
        .isLedgerAccount(_reviewArgs.proposalAccountUuid);
    setState(() {
      _cancelling = true;
      _proposalAbandoned = true;
      _reviewRecoveryFailed = false;
      _signingGeneration++;
    });
    _resolveSaplingParamsDialog(false);
    final released = await _scheduleDiscard();
    if (!mounted) return;
    // A host has no Retry for a Ledger; it releases the proposal once more.
    if (!released && !(isLedger && widget.onCancelled != null)) {
      setState(() {
        _cancelling = false;
        if (isLedger ||
            ref
                    .read(accountProvider.notifier)
                    .hardwareSignerKindForAccount(
                      _reviewArgs.proposalAccountUuid,
                    ) ==
                HardwareSignerKind.vault) {
          _ledgerPhase = null;
          _reviewRecoveryFailed = true;
        } else {
          _keystonePhase = AirgappedSigningModalPhase.failed;
          _keystoneError = context.l10n.commonCancelFailedRetry;
        }
      });
      return;
    }
    // A previous batch can confirm while signing. On retry let the composer
    // reconcile those outputs against a fresh spendable count before reserving.
    if (_reviewArgs.flowKind == SendFlowKind.consolidation &&
        _reviewArgs.consolidationPriorPendingOutputsCount > 0 &&
        context.canPop()) {
      _returnToSend();
      return;
    }
    if (widget.onCancelled case final onCancelled?) {
      // A cancelled transaction must be recreated by its own flow, never by
      // ordinary Send with a different funding selection.
      onCancelled();
      return;
    }
    setState(() {
      _keystonePhase = null;
      _fundingResponse = null;
      _canRetryKeystoneRequest = false;
      if (isLedger) {
        _ledgerPhase = null;
        _ledgerBasePczts = null;
        _ledgerBasePcztsFuture = null;
        _ledgerSignerPczts = null;
        _ledgerPcztsWithProofs = null;
        _ledgerProofsFuture = null;
        _ledgerResumingApproval = false;
        _ledgerCheckpointStarted = false;
        _ledgerSignedPczts.clear();
        _ledgerRound = 0;
        _ledgerFailure = null;
        _ledgerRecoveryAction = null;
      }
    });
    final previous = _reviewArgs;
    try {
      // Rebuilding a cancelled review must not request another Ledger approval.
      final refreshed = previous.flowKind == SendFlowKind.consolidation
          ? await _reproposeConsolidationBatch(previous)
          : await proposeSendTransfer(
              prepareHardwareKeys: false,
              ref: ref,
              accountUuid: previous.proposalAccountUuid,
              sendFlowId: previous.sendFlowId,
              address: previous.address,
              addressType: previous.addressType,
              requiresTransparentInputs: previous.requiresTransparentInputs,
              texAddress: previous.texAddress,
              amountZatoshi: previous.amountZatoshi,
              memo: previous.memo,
              isPaymentRequest: previous.isPaymentRequest,
              requestedBy: previous.requestedBy,
              requestedAmountZatoshi: previous.requestedAmountZatoshi,
              flowKind: previous.flowKind,
              fundingPool: previous.fundingPool,
            );
      if (!mounted) {
        await discardSendProposal(
          proposalId: refreshed.proposalId,
          sendFlowId: refreshed.sendFlowId,
          accountUuid: refreshed.proposalAccountUuid,
          syncNotifier: _syncNotifier,
          logContext: 'SendReview(cancelled recovery)',
        );
        return;
      }
      setState(() {
        _reviewArgs = refreshed;
        _keystoneSigningTime = null;
        _movedZatoshi = BigInt.zero;
        _discardFuture = null;
        _proposalConsumption = null;
        _proposalAbandoned = false;
        _cancelling = false;
      });
      unawaited(_loadKeystoneSigningTime());
      unawaited(_loadMovedToNewKeys());
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _cancelling = false;
        _reviewRecoveryFailed = true;
      });
      final message = previous.flowKind == SendFlowKind.consolidation
          ? SendErrorMessage(friendlyConsolidationError(context.l10n, error))
          : SendErrorMessage.proposal(
              context.l10n,
              error,
              fromVault: previous.fromVault,
            );
      showAppToast(
        context,
        message.visible,
        hiddenMessage: message.hidden,
        iconName: AppIcons.warningCircle,
        tone: AppToastTone.destructive,
      );
    }
  }

  Future<SendReviewArgs> _reproposeConsolidationBatch(
    SendReviewArgs previous,
  ) async {
    final proposal = await ref
        .read(noteConsolidationServiceProvider)
        .proposeBatch(
          accountUuid: previous.proposalAccountUuid,
          sendFlowId: previous.sendFlowId,
          priorPendingOutputsCount:
              previous.consolidationPriorPendingOutputsCount,
          targetNotesMax: previous.consolidationTargetNotesMax,
        );
    return SendReviewArgs(
      proposalId: proposal.proposalId,
      sendFlowId: previous.sendFlowId,
      proposalAccountUuid: previous.proposalAccountUuid,
      address: previous.address,
      addressType: previous.addressType,
      amountZatoshi: proposal.outputZatoshi,
      feeZatoshi: proposal.feeZatoshi,
      needsSaplingParams: false,
      flowKind: SendFlowKind.consolidation,
      consolidationTargetNotesMax: previous.consolidationTargetNotesMax,
      consolidationRemainingSpendable: proposal.remainingSpendableNoteCount,
      consolidationPriorPendingOutputsCount:
          previous.consolidationPriorPendingOutputsCount,
      consolidationNeedsMoreBatches: proposal.needsMoreBatches,
      consolidationNeedsMoreAfterConfirmation:
          proposal.needsMoreAfterConfirmation,
    );
  }

  Future<void> _getKeystoneSignature() async {
    final generation = _signingGeneration;
    final saplingParams = _keystoneSaplingParams;
    if (_proposalAbandoned ||
        _keystonePhase != AirgappedSigningModalPhase.ready ||
        !_keystoneRequestReady ||
        saplingParams == null) {
      return;
    }

    final retry = _fundingResponse;
    if (retry != null) {
      setState(() {
        _keystonePhase = AirgappedSigningModalPhase.preparing;
        _keystoneError = null;
        _fundingResponse = null;
      });
    }
    final response =
        retry ??
        await context.push<List<int>>(
          '/send/keystone/scan',
          extra: _keystoneBatchRequestsByRound[_keystoneRound] == null
              ? KeystoneSendScanArgs(
                  quantumSafeTime: _keystoneQuantumSafe && _keystoneRound == 0
                      ? _keystoneSigningTime
                      : null,
                  suppressSidebarSelection:
                      _reviewArgs.flowKind == SendFlowKind.donation,
                  check: _keystoneQuantumSafe
                      ? (reply) => rust_sync.bonsaiKeystoneCheckReply(
                          proposalId: _reviewArgs.proposalId,
                          sendFlowId: _reviewArgs.sendFlowId,
                          reply: reply,
                        )
                      : null,
                )
              : KeystoneSendScanArgs.batch(
                  suppressSidebarSelection:
                      _reviewArgs.flowKind == SendFlowKind.donation,
                ),
        );
    if (response == null ||
        !mounted ||
        _proposalAbandoned ||
        generation != _signingGeneration) {
      return;
    }
    try {
      final batchRequest = _keystoneBatchRequestsByRound[_keystoneRound];
      final signatures = batchRequest == null
          ? [response]
          : await batchRequest.decodeResponse(response);
      // Leg B spends leg A's output, so its request needs the signed leg A.
      // Keep the scan across a temporary lookup failure. A bad response
      // still needs a new scan.
      final payment =
          _reviewArgs.vaultTex && _keystoneQuantumSafe && _keystoneRound == 0
          ? await rust_sync.bonsaiKeystoneSignRequest(
              dbPath: await getWalletDbPath(),
              lightwalletdUrl: ref
                  .read(rpcEndpointFailoverProvider)
                  .current
                  .normalizedLightwalletdUrl,
              proposalId: _reviewArgs.proposalId,
              sendFlowId: _reviewArgs.sendFlowId,
              signedPczt: Uint8List.fromList(response),
            )
          : null;
      final paymentParts = payment == null
          ? null
          : await rust_keystone.encodePcztUrParts(
              pcztBytes: payment,
              maxFragmentLen: BigInt.from(keystoneQrFragmentLength),
            );
      if (!mounted || _proposalAbandoned || generation != _signingGeneration) {
        return;
      }
      _keystoneSignatures.addAll(signatures);
      if (paymentParts != null) {
        setState(() {
          _keystoneError = null;
          _keystonePhase = AirgappedSigningModalPhase.ready;
          _keystoneRound++;
          _keystoneUrPartsByRound = [..._keystoneUrPartsByRound, paymentParts];
          _keystoneBatchRequestsByRound = [
            ..._keystoneBatchRequestsByRound,
            null,
          ];
          _keystoneUrParts = paymentParts;
        });
        return;
      }
      setState(() => _keystoneError = null);
    } catch (e, st) {
      log('SendReview._getKeystoneSignature: ERROR: $e\n$st');
      if (!mounted || generation != _signingGeneration) return;
      setState(() {
        _keystoneError =
            keystoneRequestErrorMessage(context.l10n, e) ??
            context.l10n.sendKeystoneQrMismatch;
        final code = walletErrorCode(e);
        _keystonePhase = AirgappedSigningModalPhase.ready;
        if (code == rust_sync.ApiWalletErrorCode.retryAfterRecovery &&
            _reviewArgs.vaultTex &&
            _keystoneQuantumSafe &&
            _keystoneRound == 0) {
          _fundingResponse = response;
        }
        if (code == rust_sync.ApiWalletErrorCode.paymentBranchChanged ||
            code == rust_sync.ApiWalletErrorCode.paymentExpired) {
          _keystonePhase = AirgappedSigningModalPhase.failed;
          unawaited(_scheduleDiscard());
        }
      });
      return;
    }
    if (_keystoneRound + 1 < _keystonePcztsWithProofs.length) {
      setState(() {
        _keystoneRound++;
        _keystoneUrParts = _keystoneUrPartsByRound[_keystoneRound];
      });
      return;
    }
    if (!mounted) return;

    if (widget.hostReview != null &&
        ref.read(accountProvider).value?.activeAccountUuid !=
            _reviewArgs.proposalAccountUuid) {
      await _cancelSigningAndRefreshReview();
      return;
    }
    setState(() => _handoffToHardware = true);
    _releaseExternalActionLease();
    final statusArgs = KeystoneBroadcastArgs(
      reviewArgs: _reviewArgs,
      quantumSafe: _keystoneQuantumSafe,
      pcztWithProofs: _keystonePcztsWithProofs,
      pcztWithSignatures: List<List<int>>.of(_keystoneSignatures),
    );
    await _openHardwareStatus(statusArgs);
  }

  List<Widget> _ledgerOverlays() => [
    if (_ledgerPhase case final ledgerPhase?)
      AppPaneModalOverlay(
        onDismiss: !_ledgerSigningComplete
            ? () => unawaited(_dismissLedgerSigningModal())
            : () {},
        child: LedgerSigningModal(
          connectionScope: _connectionScope,
          accountUuid: _reviewArgs.proposalAccountUuid,
          phase: ledgerPhase,
          failure: _ledgerFailure,
          cancelling: _cancelling || _ledgerDrainingFailure,
          resumingApproval: _ledgerResumingApproval,
          onCancel:
              !_ledgerSigningComplete && !_cancelling && !_ledgerDrainingFailure
              ? () => unawaited(_dismissLedgerSigningModal())
              : null,
          onFailureAction:
              !_cancelling &&
                  !_ledgerDrainingFailure &&
                  ledgerPhase == LedgerSigningModalPhase.failed &&
                  _ledgerRecoveryAction != null
              ? _handleLedgerRecoveryAction
              : null,
          roundNumber: _ledgerRound + 1,
          roundCount: _ledgerBasePczts?.length ?? 1,
        ),
      ),
  ];

  List<Widget> _keystoneOverlays(AirgappedSigningModalPhase? keystonePhase) => [
    // The review's outer hold protects its proposal inputs. This
    // nested hold protects the live QR as well, so the latch cannot
    // briefly open while signing subtrees change.
    if (keystonePhase != null)
      ExternalActionGuardHold(
        child: AppPaneModalOverlay(
          // A stray click beside the QR while the device is
          // scanning must not cancel the payment.
          barrierDismissible: false,
          onDismiss: () => unawaited(_cancelSigningAndRefreshReview()),
          child: AirgappedSigningModal(
            phase: keystonePhase,
            urParts: _keystoneUrParts,
            error: _keystoneError,
            title: context.l10n.commonConfirmWithKeystone,
            subtitle:
                _keystoneUrPartsByRound.length == 2 || _reviewArgs.vaultTex
                ? context.l10n.sendKeystoneTransactionOfTwo(_keystoneRound + 1)
                : keystonePhase == AirgappedSigningModalPhase.ready
                ? context.l10n.commonScanWithYourKeystone
                : null,
            instruction: keystonePhase != AirgappedSigningModalPhase.ready
                ? null
                : _keystoneError ??
                      (!_keystoneRequestReady
                          ? context.l10n.sendKeystoneScanNow
                          : context.l10n.commonKeystoneAfterScan),
            primaryLabel: _canRetryKeystoneRequest || _fundingResponse != null
                ? context.l10n.commonRetry
                : keystonePhase == AirgappedSigningModalPhase.failed
                ? null
                : !_keystoneRequestReady
                ? context.l10n.commonPreparing
                : context.l10n.commonGetSignature,
            onPrimary: _canRetryKeystoneRequest && !_cancelling
                ? _showAirgappedSigningModal
                : !_proposalAbandoned &&
                      keystonePhase == AirgappedSigningModalPhase.ready &&
                      _keystoneRequestReady
                ? () => unawaited(_getKeystoneSignature())
                : null,
            secondaryLabel: _cancelling
                ? context.l10n.commonCancelling
                : keystonePhase == AirgappedSigningModalPhase.failed
                ? context.l10n.commonClose
                : context.l10n.commonCancel,
            onSecondary: _cancelling
                ? null
                : () => unawaited(_cancelSigningAndRefreshReview()),
          ),
        ),
      ),
    if (_showSaplingParamsPrompt)
      Positioned.fill(
        child: SaplingParamsPrompt(
          onDownload: () => _resolveSaplingParamsDialog(true),
          onCancel: () => _resolveSaplingParamsDialog(false),
        ),
      ),
  ];

  @override
  Widget build(BuildContext context) {
    if (widget.hostReview case final review?) {
      return PopScope<Object?>(
        canPop: _handoffToHardware,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) return;
          unawaited(
            _ledgerPhase != null
                ? _dismissLedgerSigningModal()
                : _cancelSigningAndRefreshReview(),
          );
        },
        child: Stack(
          fit: StackFit.expand,
          children: [
            IgnorePointer(child: review),
            // The review paints its own shell. This transparent one places
            // the modal over that pane and gives its text a Material.
            AppDesktopShell(
              backgroundColor: Colors.transparent,
              sidebar: const SizedBox.shrink(),
              pane: Stack(
                fit: StackFit.expand,
                children: [
                  ..._ledgerOverlays(),
                  ..._keystoneOverlays(_keystonePhase),
                ],
              ),
            ),
          ],
        ),
      );
    }
    final signerKind = ref
        .read(accountProvider.notifier)
        .hardwareSignerKindForAccount(_reviewArgs.proposalAccountUuid);
    final isHardware = signerKind != null;
    final isLedger = signerKind == HardwareSignerKind.ledger;
    final keystonePhase = _keystonePhase;
    final addressBookContacts =
        ref.watch(addressBookProvider).value?.contacts ??
        const <AddressBookContact>[];
    final ownAccounts =
        ref.watch(ownAccountAddressesProvider).value ??
        const <String, AccountInfo>{};
    final recipient = sendReviewRecipientFor(
      contacts: addressBookContacts,
      address: _reviewArgs.address,
      ownAccounts: ownAccounts,
    );
    final zecUsdUnitPrice = ref.watch(zecHomeUsdUnitPriceProvider);
    final memo = _reviewArgs.memo;
    // Present means non-empty, not non-blank: an edited request whose memo is
    // only whitespace still sends that memo, so the row has to say so rather
    // than omit a memo the transaction carries.
    final hasMemo = memo != null && memo.isNotEmpty;
    final requestedAmountZatoshi = _reviewArgs.differingRequestedAmountZatoshi;
    final backTarget = AppBackResolver.resolve(context);
    final ledgerCoins = isLedger
        ? ledgerBonsaiProposalCoins(ref, _reviewArgs)
        : 0;
    final backToVault = _reviewArgs.fromVault && !context.canPop();
    void goBack() {
      if (_reviewArgs.flowKind == SendFlowKind.consolidation) {
        _returnToSend();
      } else if (backToVault) {
        returnToQuantumSafeStorage(context);
      } else {
        backTarget.navigate(context);
      }
    }

    return PopScope<Object?>(
      canPop:
          keystonePhase == null &&
          _ledgerPhase == null &&
          !_cancelling &&
          !_proposalAbandoned,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_ledgerPhase != null) {
          unawaited(_dismissLedgerSigningModal());
        } else if (keystonePhase != null) {
          unawaited(_cancelSigningAndRefreshReview());
        } else if (_proposalAbandoned) {
          unawaited(_leaveReview(goBack));
        }
      },
      child: AppDesktopShell(
        sidebar: AppMainSidebar(
          suppressActiveSelection:
              _reviewArgs.flowKind == SendFlowKind.donation,
        ),
        pane: AppDesktopPane(
          padding: EdgeInsets.zero,
          child: Stack(
            fit: StackFit.expand,
            children: [
              AppPaneScrollScaffold(
                toolbar: AppPaneToolbar(
                  leading: _reviewArgs.flowKind == SendFlowKind.donation
                      ? AppBackLink(
                          label: context.l10n.commonSupportVizor,
                          minWidth: 60,
                          onTap: _handleDonationBack,
                        )
                      : AppBackLink(
                          label: backToVault
                              ? context.l10n.commonBack
                              : backTarget.label,
                          minWidth: 60,
                          onTap: () => _ledgerPhase != null
                              ? _dismissLedgerSigningModal()
                              : keystonePhase != null
                              ? _cancelSigningAndRefreshReview()
                              : _leaveReview(goBack),
                        ),
                  backLinkMinWidth: 60,
                ),
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
                child: _reviewArgs.flowKind == SendFlowKind.donation
                    ? DonationReviewContentView(
                        amountText: _formatAmount(_reviewArgs.amountZatoshi),
                        fiatText: fiatTextForZatoshi(
                          _reviewArgs.amountZatoshi,
                          zecUsdUnitPrice: zecUsdUnitPrice,
                        ),
                        feeText: _formatFee(_reviewArgs.feeZatoshi),
                        confirmLabel: _reviewRecoveryFailed
                            ? context.l10n.commonRetry
                            : _cancelling
                            ? context.l10n.commonCancelling
                            : isLedger
                            ? context.l10n.sendReviewConfirmWithLedger
                            : signerKind == HardwareSignerKind.vault
                            ? context.l10n.vaultConfirmWithVizorVault
                            : isHardware
                            ? context.l10n.commonConfirmWithKeystone
                            : context.l10n.sendReviewConfirmDonation,
                        confirmIcon: isHardware
                            ? (isLedger ? AppIcons.ledger : AppIcons.qr)
                            : AppIcons.donation,
                        onConfirm:
                            _cancelling ||
                                (_proposalAbandoned && !_reviewRecoveryFailed)
                            ? null
                            : () => unawaited(_handleSend()),
                      )
                    : SendReviewContentView(
                        fundingSource: reviewFundingSource(
                          context.l10n,
                          _reviewArgs.flowKind,
                          _reviewArgs.fundingPool,
                        ),
                        isPaymentRequest: _reviewArgs.isPaymentRequest,
                        titleOverride:
                            _reviewArgs.flowKind == SendFlowKind.consolidation
                            ? context.l10n.sendConsolidateAction
                            : null,
                        recipientRow:
                            _reviewArgs.flowKind == SendFlowKind.consolidation
                            ? ReviewInfoRow(
                                label: context.l10n.commonTo,
                                value:
                                    context.l10n.sendConsolidateYourOwnWallet,
                                leading: const ReviewInfoIconCircle(
                                  iconName: AppIcons.wallet,
                                ),
                                bottomLeftIconName: AppIcons.shieldKeyhole,
                                bottomLeftIconColor:
                                    context.colors.text.brandCrimson,
                                bottomLeftText: context.l10n.poolShielded,
                              )
                            : null,
                        requestedAmountText: requestedAmountZatoshi == null
                            ? null
                            : _formatAmount(requestedAmountZatoshi),
                        amountText: _formatAmount(_reviewArgs.amountZatoshi),
                        fiatText: fiatTextForZatoshi(
                          _reviewArgs.amountZatoshi,
                          zecUsdUnitPrice: zecUsdUnitPrice,
                        ),
                        hybridEncryption: usesHybridEncryption(
                          _reviewArgs.address,
                        ),
                        recipient: recipient,
                        feeText: _formatFee(_reviewArgs.feeZatoshi),
                        isShieldedRecipient: _reviewArgs.isShielded,
                        recipientAddressType: _reviewArgs.addressType,
                        memoText: hasMemo ? memo : null,
                        memoExpanded: _messageExpanded,
                        movedText: _movedZatoshi > BigInt.zero
                            ? poolMigrationAmountText(ref, _movedZatoshi)
                            : null,
                        signingTimeText: isLedger
                            ? ledgerSigningTimeText(context.l10n, ledgerCoins)
                            : _keystoneSigningTime == null
                            ? null
                            : keystoneSigningTimeText(
                                context.l10n,
                                _keystoneSigningTime!,
                              ),
                        confirmLabel: _reviewRecoveryFailed
                            ? context.l10n.commonRetry
                            : _cancelling
                            ? context.l10n.commonCancelling
                            : isLedger
                            ? context.l10n.sendReviewConfirmWithLedger
                            : signerKind == HardwareSignerKind.vault
                            ? context.l10n.vaultConfirmWithVizorVault
                            : isHardware
                            ? context.l10n.commonConfirmWithKeystone
                            : context.l10n.sendReviewConfirmAndSend,
                        confirmLeadingIconName: isHardware
                            ? (isLedger ? AppIcons.ledger : AppIcons.qr)
                            : AppIcons.plane,
                        onConfirm:
                            _cancelling ||
                                (_proposalAbandoned && !_reviewRecoveryFailed)
                            ? null
                            : () => unawaited(_handleSend()),
                        onCancel: _cancelling ? null : _handleCancel,
                        onShowFullAddress:
                            _reviewArgs.flowKind == SendFlowKind.consolidation
                            ? null
                            : () => setState(() => _showVerifyAddress = true),
                        onExpandMemo: _toggleMessageExpanded,
                      ),
              ),
              if (_showVerifyAddress &&
                  keystonePhase == null &&
                  _ledgerPhase == null)
                SendVerifyAddressOverlay(
                  accountUuid: _reviewArgs.proposalAccountUuid,
                  address: _reviewArgs.address.trim(),
                  isShieldedAddress: _reviewArgs.isShielded,
                  isQuantumSafeAddress:
                      _reviewArgs.addressType == 'quantum_safe',
                  onClose: () => setState(() => _showVerifyAddress = false),
                ),
              ..._ledgerOverlays(),
              ..._keystoneOverlays(keystonePhase),
            ],
          ),
        ),
      ),
    );
  }
}

class _LedgerProofFailure implements Exception {
  const _LedgerProofFailure(this.cause);
  final Object cause;
  @override
  String toString() => cause.toString();
}
