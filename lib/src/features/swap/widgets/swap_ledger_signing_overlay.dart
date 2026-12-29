import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/l10n/l10n.dart';
import '../../ledger/services/ledger_failure_guidance.dart';
import '../../../../main.dart' show log;
import '../../../core/layout/mobile/app_mobile_sheet.dart';
import '../../../core/widgets/app_pane_modal_overlay.dart';
import '../../../core/zcash/network_upgrade_hold.dart';
import '../../../providers/rpc_endpoint_provider.dart';
import '../../../providers/sync_provider.dart';
import '../../ledger/services/ledger_signing_service.dart';
import '../../ledger/services/ledger_device_selection.dart';
import '../../ledger/services/ledger_operation_lifecycle.dart';
import '../../ledger/services/ledger_operation_recovery.dart';
import '../../ledger/services/ledger_signed_operation_service.dart';
import '../../ledger/widgets/ledger_device_app_prompt.dart';
import '../../ledger/widgets/ledger_signing_modal.dart';
import '../../ledger/widgets/mobile_ledger_signing_surface.dart';
import '../../send/services/sapling_params.dart';
import '../../send/screens/mobile/mobile_send_screen.dart'
    show MobileSaplingParamsSheet;
import '../../send/widgets/sapling_params_prompt.dart';
import '../models/swap_deposit_broadcast_result.dart';
import '../models/swap_deposit_deadline.dart';
import '../models/swap_hardware_broadcast_result.dart';
import '../models/swap_models.dart';
import '../providers/swap_hardware_signing_service.dart';
import '../providers/swap_ledger_completion_service.dart';
import '../providers/swap_state_provider.dart';

class SwapLedgerSigningOverlay extends ConsumerStatefulWidget {
  const SwapLedgerSigningOverlay({
    required this.intent,
    required this.onCancel,
    required this.onDepositBroadcast,
    this.mobile = false,
    super.key,
  });

  final SwapIntent intent;
  final VoidCallback onCancel;
  final Future<void> Function(SwapHardwareBroadcastResult) onDepositBroadcast;
  final bool mobile;

  @override
  ConsumerState<SwapLedgerSigningOverlay> createState() =>
      _SwapLedgerSigningOverlayState();
}

class _SwapLedgerSigningOverlayState
    extends ConsumerState<SwapLedgerSigningOverlay> {
  final LedgerConnectionScope _connectionScope = LedgerConnectionScope();
  LedgerSigningModalPhase _phase = LedgerSigningModalPhase.preparing;
  bool _showSaplingParamsPrompt = false;
  bool _cancelled = false;
  Completer<bool>? _saplingParamsPromptCompleter;
  String? _errorText;

  /// The upgrade hold [_error] explains, kept beside the localized text so
  /// the modal can tell a hold apart without comparing copy.
  NetworkUpgradeHold? _errorHold;

  String? get _error => _errorText;

  set _error(String? text) {
    _errorText = text;
    _errorHold = null;
  }

  void _setError(String text, NetworkUpgradeHold? hold) {
    _errorText = text;
    _errorHold = hold;
  }

  LedgerFailureGuidance? _deviceGuidance;
  LedgerRequestFailure? _requestFailure;
  SwapHardwareSigningService? _signingService;
  SwapHardwarePcztDraft? _draft;
  List<int>? _pcztWithProofs;
  SaplingParamsStatus? _saplingParams;
  String? _operationId;
  bool _operationCheckpointed = false;

  /// The signed deposit this surface saved the order with. The deposit page
  /// shows its send, so this surface only comes back for a failure.
  String? _savedDepositTxid;
  LedgerSignedOperationBroadcastResult? _pendingBroadcastResult;
  late final SwapNotifier _swapNotifier;
  late final LedgerOperationCanceller _cancelLedgerOperation;
  late final SwapLedgerCompletionService _completionService;
  late final LedgerOperationLifecycle _lifecycle;
  late final LedgerSignedOperationService _operations;
  late final LedgerOperationClaimRegistry _claimRegistry;
  LedgerOperationClaim? _operationClaim;
  bool _operationClaimUnavailable = false;

  bool get _isBroadcasting =>
      _phase == LedgerSigningModalPhase.broadcasting ||
      _phase == LedgerSigningModalPhase.saving;

  @override
  void initState() {
    super.initState();
    _cancelLedgerOperation = ref.read(ledgerOperationCancellerProvider);
    _completionService = ref.read(swapLedgerCompletionServiceProvider);
    _lifecycle = ref.read(ledgerOperationLifecycleProvider);
    _operations = ref.read(ledgerSignedOperationServiceProvider);
    _claimRegistry = ref.read(ledgerOperationClaimRegistryProvider);
    _swapNotifier = ref.read(swapStateProvider.notifier);
    _ensureOperationClaim();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_prepareAndSign());
    });
  }

  @override
  void dispose() {
    final shouldCancelDevice = !_cancelled && !_isBroadcasting;
    _cancelled = true;
    if (shouldCancelDevice) {
      unawaited(_cancelLedgerOperationSafely());
    }
    final completer = _saplingParamsPromptCompleter;
    _saplingParamsPromptCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete(false);
    }
    if (!_isBroadcasting) {
      unawaited(
        _discardDraft()
            .catchError((Object error, StackTrace stackTrace) {
              log(
                'SwapLedgerSigning.disposeCleanup: ERROR: '
                '$error\n$stackTrace',
              );
            })
            .whenComplete(_releaseOperationClaim),
      );
    }
    super.dispose();
  }

  Future<void> _prepareAndSign() async {
    try {
      final accountUuid = widget.intent.accountUuid;
      if (accountUuid == null || accountUuid.trim().isEmpty) {
        throw StateError('Swap account is missing.');
      }
      if (!_ensureOperationClaim()) {
        throw StateError('Ledger operation recovery is still running.');
      }
      final operationKind = widget.intent.payMode
          ? LedgerSignedOperationKind.payDeposit
          : LedgerSignedOperationKind.swapDeposit;
      final operationId = _operationId ??= newLedgerSignedOperationId(
        kind: operationKind,
        accountUuid: accountUuid,
        externalRef: widget.intent.id,
      );
      final existingOperation = await _findExistingOperation(operationId);
      if (existingOperation != null) {
        _operationCheckpointed = true;
        if (existingOperation.state == 'result_pending_ack') {
          await _resumeRecoveredResult(
            _broadcastResultFromMetadata(existingOperation),
          );
          return;
        }
        await _broadcastCheckpointed();
        return;
      }

      final service = ref.read(swapHardwareSigningServiceProvider);
      _signingService = service;
      final draft = await service.createZecDepositPczt(
        accountUuid: accountUuid,
        intent: widget.intent,
      );
      _draft = draft;
      if (!mounted || _cancelled) {
        try {
          await _discardDraft();
        } catch (error, stackTrace) {
          log(
            'SwapLedgerSigning.lateDraftCleanup: ERROR: '
            '$error\n$stackTrace',
          );
        }
        return;
      }

      SaplingParamsStatus? saplingParams;
      if (draft.needsSaplingParams) {
        saplingParams = await loadSaplingParamsStatus();
        if (!saplingParams.complete) {
          final confirmed = await _showDownloadPrompt();
          if (!confirmed) {
            throw StateError(
              'Signing was cancelled before proving parameters were downloaded.',
            );
          }
          await downloadMissingSaplingParams(
            saplingParams,
            log: (message) => log('SwapLedgerSigning: $message'),
          );
          saplingParams = await loadSaplingParamsStatus();
        }
      }

      final pcztWithProofs = await service.addProofsForSigning(
        draft: draft,
        spendParamsPath: draft.needsSaplingParams
            ? saplingParams!.spendPath
            : null,
        outputParamsPath: draft.needsSaplingParams
            ? saplingParams!.outputPath
            : null,
      );
      if (!mounted || _cancelled) return;
      setState(() {
        _phase = LedgerSigningModalPhase.awaitingDevice;
        _saplingParams = saplingParams;
        _pcztWithProofs = pcztWithProofs;
      });

      final signedPczt = await _connectionScope.run(
        () => ref.read(ledgerPcztSignerProvider)(accountUuid, draft.pcztBytes),
      );
      if (!mounted || _cancelled) return;
      await _checkpointAndBroadcast(
        operationId: operationId,
        accountUuid: accountUuid,
        operationKind: operationKind,
        proofs: pcztWithProofs,
        signatures: signedPczt,
      );
    } catch (e, st) {
      log('SwapLedgerSigning._prepareAndSign: ERROR: $e\n$st');
      _failed(e);
    }
  }

  /// Ends a failed attempt, back on this surface. An order whose deposit may
  /// still be sent stays saved.
  void _failed(Object error) {
    _swapNotifier.endHardwareDepositSending(widget.intent.id);
    if (!mounted || _cancelled) {
      if (!mounted) _releaseOperationClaim();
      return;
    }
    setState(() {
      _phase = LedgerSigningModalPhase.failed;
      _setError(_friendlyError(error), networkUpgradeHoldKind(error));
    });
    // The deposit page explains a passed deadline.
    if (error is SwapDepositDeadlinePassed) unawaited(_cancel());
  }

  Future<void> _retry() async {
    if (_phase != LedgerSigningModalPhase.failed || _isBroadcasting) return;
    if (!_ensureOperationClaim()) return;
    if (_operationCheckpointed) {
      _swapNotifier.beginHardwareDepositSending(widget.intent.id);
      setState(() {
        _phase = LedgerSigningModalPhase.saving;
        _error = null;
        _deviceGuidance = null;
        _requestFailure = null;
      });
      try {
        var pendingResult = _pendingBroadcastResult;
        if (pendingResult == null) {
          final existingOperation = await _findExistingOperation(_operationId!);
          if (existingOperation != null &&
              existingOperation.state == 'result_pending_ack') {
            pendingResult = _broadcastResultFromMetadata(existingOperation);
          }
        }
        if (pendingResult != null) {
          await _resumeRecoveredResult(pendingResult);
        } else {
          await _broadcastCheckpointed();
        }
      } catch (e, st) {
        log('SwapLedgerSigning._retryCheckpoint: ERROR: $e\n$st');
        _failed(e);
      }
      return;
    }
    final draft = _draft;
    final proofs = _pcztWithProofs;
    if (draft == null || proofs == null) {
      setState(() {
        _phase = LedgerSigningModalPhase.preparing;
        _error = null;
        _deviceGuidance = null;
        _requestFailure = null;
      });
      await _prepareAndSign();
      return;
    }

    setState(() {
      _phase = LedgerSigningModalPhase.awaitingDevice;
      _error = null;
      _deviceGuidance = null;
      _requestFailure = null;
    });
    try {
      final accountUuid = widget.intent.accountUuid!;
      final signedPczt = await _connectionScope.run(
        () => ref.read(ledgerPcztSignerProvider)(accountUuid, draft.pcztBytes),
      );
      if (!mounted || _cancelled) return;
      final operationKind = widget.intent.payMode
          ? LedgerSignedOperationKind.payDeposit
          : LedgerSignedOperationKind.swapDeposit;
      final operationId = _operationId!;
      await _checkpointAndBroadcast(
        operationId: operationId,
        accountUuid: accountUuid,
        operationKind: operationKind,
        proofs: proofs,
        signatures: signedPczt,
      );
    } catch (e, st) {
      log('SwapLedgerSigning._retry: ERROR: $e\n$st');
      _failed(e);
    }
  }

  Future<void> _checkpointAndBroadcast({
    required String operationId,
    required String accountUuid,
    required LedgerSignedOperationKind operationKind,
    required List<int> proofs,
    required List<int> signatures,
  }) => _lifecycle.run(() async {
    setState(() => _phase = LedgerSigningModalPhase.saving);
    final txid = _signingService!.depositTxid(proofs);
    try {
      // Before the outbox row: recovery sends every row it finds, and needs
      // the saved order to record the result on.
      await _swapNotifier.saveHardwareDepositBeforeSending(
        intent: widget.intent,
        txid: txid,
      );
      _savedDepositTxid = txid;
      if (mounted) setState(() {});
      await _operations.checkpoint(
        operationId: operationId,
        accountUuid: accountUuid,
        kind: operationKind,
        externalRef: widget.intent.id,
        pcztWithProofsBytes: proofs,
        pcztWithSignaturesBytes: signatures,
      );
    } catch (_) {
      if (_savedDepositTxid != null) {
        if (await _mayHaveCheckpointed(operationId)) {
          _operationCheckpointed = true;
        } else {
          await _dropSavedOrder();
        }
      }
      if (!mounted) await _discardDraft();
      rethrow;
    }
    _operationCheckpointed = true;
    // A reset/delete must drain this entire approved transaction, including
    // provider persistence and acknowledgement, without a gap after checkpoint.
    await _broadcastCheckpointedWithLease();
  });

  /// Whether a checkpoint that failed may still have written its row.
  Future<bool> _mayHaveCheckpointed(String operationId) async {
    try {
      return await _findExistingOperation(operationId) != null;
    } catch (_) {
      return true;
    }
  }

  /// Takes back the order this surface saved, once its deposit is proven
  /// unsent. An operation left by an earlier launch proves nothing, and has no
  /// [_savedDepositTxid] here.
  Future<void> _dropSavedOrder() async {
    final txid = _savedDepositTxid;
    if (txid == null) {
      _swapNotifier.endHardwareDepositSending(widget.intent.id);
      return;
    }
    _savedDepositTxid = null;
    await _swapNotifier.dropUnsentHardwareDeposit(
      intent: widget.intent,
      txid: txid,
    );
  }

  Future<void> _broadcastCheckpointed() =>
      _lifecycle.run(_broadcastCheckpointedWithLease);

  Future<void> _broadcastCheckpointedWithLease() async {
    final operationId = _operationId;
    if (operationId == null || !_operationCheckpointed) {
      throw StateError('Ledger deposit transaction is not checkpointed.');
    }
    if (mounted) {
      setState(() {
        _phase = LedgerSigningModalPhase.broadcasting;
        _error = null;
        _deviceGuidance = null;
        _requestFailure = null;
      });
    }
    late final LedgerSignedOperationBroadcastResult result;
    try {
      final draft = _draft;
      final saplingParams = _saplingParams;
      result = await _operations.broadcast(
        operationId: operationId,
        spendParamsPath: draft?.needsSaplingParams == true
            ? saplingParams?.spendPath
            : null,
        outputParamsPath: draft?.needsSaplingParams == true
            ? saplingParams?.outputPath
            : null,
      );
    } catch (error) {
      final terminal = isTerminalLedgerSignedOperationError(error);
      final draft = _draft;
      if (draft != null) {
        await _signingService?.settlePcztDraftAfterLedgerBroadcast(
          draft: draft,
          status: terminal ? 'terminal_failure' : null,
        );
        _draft = null;
      }
      if (terminal) {
        _operationCheckpointed = false;
        _operationId = null;
        _pendingBroadcastResult = null;
        _releaseOperationClaim();
        await _dropSavedOrder();
      }
      rethrow;
    }
    final disposition = classifyLedgerDepositBroadcastResult(result);
    if (disposition == LedgerDepositBroadcastDisposition.expired) {
      _pendingBroadcastResult = result;
      await _finishExpiredResult(result);
      return;
    }
    if (disposition != LedgerDepositBroadcastDisposition.accepted) {
      final draft = _draft;
      _draft = null;
      if (draft != null) {
        await _signingService?.settlePcztDraftAfterLedgerBroadcast(
          draft: draft,
          status: result.status,
        );
      }
      throw StateError(
        result.message ?? 'The ZEC deposit could not be broadcast.',
      );
    }
    _pendingBroadcastResult = result;
    try {
      await ref.read(syncProvider.notifier).refreshAfterSend();
    } catch (e) {
      log('SwapLedgerSigning: refreshAfterSend failed: $e');
    }
    await _completeProviderCheckpoint(result);
  }

  Future<void> _resumeRecoveredResult(
    LedgerSignedOperationBroadcastResult result,
  ) async {
    switch (classifyLedgerDepositBroadcastResult(result)) {
      case LedgerDepositBroadcastDisposition.accepted:
        _pendingBroadcastResult = result;
        await _completeProviderCheckpoint(result);
      case LedgerDepositBroadcastDisposition.expired:
        _pendingBroadcastResult = result;
        await _finishExpiredResult(result);
      case LedgerDepositBroadcastDisposition.invalid:
        throw StateError(
          'Ledger deposit result was not accepted for broadcast.',
        );
    }
  }

  Future<void> _finishExpiredResult(
    LedgerSignedOperationBroadcastResult result,
  ) => _lifecycle.run(() async {
    if (mounted) {
      setState(() {
        _phase = LedgerSigningModalPhase.saving;
        _error = null;
        _deviceGuidance = null;
        _requestFailure = null;
      });
    }
    final draft = _draft;
    if (draft != null) {
      await _signingService?.settlePcztDraftAfterLedgerBroadcast(
        draft: draft,
        status: result.status,
      );
      if (identical(_draft, draft)) {
        _draft = null;
      }
    }
    if (result.requiresAck) {
      await _operations.acknowledge(result.operationId);
    }
    await _dropSavedOrder();
    _operationCheckpointed = false;
    _operationId = null;
    _pendingBroadcastResult = null;
    _releaseOperationClaim();
    if (!mounted) return;
    // Explain an upgrade hold instead of closing without a word.
    final upgradeHold = networkUpgradeHoldKind(result.message ?? '');
    if (upgradeHold != null) {
      setState(() {
        _phase = LedgerSigningModalPhase.failed;
        _setError(upgradeHold.message(context.l10n), upgradeHold);
      });
      return;
    }
    _cancelled = true;
    widget.onCancel();
  });

  Future<void> _completeProviderCheckpoint(
    LedgerSignedOperationBroadcastResult result,
  ) => _lifecycle.run(() async {
    if (mounted) {
      setState(() {
        _phase = LedgerSigningModalPhase.saving;
        _error = null;
        _deviceGuidance = null;
        _requestFailure = null;
      });
    }
    final draft = _draft;
    if (draft != null) {
      await _signingService?.settlePcztDraftAfterLedgerBroadcast(
        draft: draft,
        status: result.status,
      );
      _draft = null;
    }
    await _completionService.complete(widget.intent, result);
    _pendingBroadcastResult = null;
    _releaseOperationClaim();
    if (!mounted) return;
    try {
      await widget.onDepositBroadcast(
        SwapHardwareBroadcastResult(
          txHash: result.txid,
          status: result.status,
          message: result.message,
          notices: result.notices,
        ),
      );
    } catch (error) {
      // A navigation/toast failure must not repeat a durably completed deposit.
      log('SwapLedgerSigning: result presentation failed: $error');
    }
  });

  LedgerSignedOperationBroadcastResult _broadcastResultFromMetadata(
    LedgerSignedOperationMetadata operation,
  ) {
    final txid = operation.txid?.trim() ?? '';
    final status = operation.status?.trim() ?? '';
    if (txid.isEmpty || status.isEmpty) {
      throw StateError('Ledger deposit result is incomplete.');
    }
    return LedgerSignedOperationBroadcastResult(
      operationId: operation.operationId,
      txid: txid,
      status: status,
      message: operation.message,
      notices: operation.notices,
      requiresAck: true,
    );
  }

  Future<LedgerSignedOperationMetadata?> _findExistingOperation(
    String operationId,
  ) async {
    final operations = await _operations.list();
    for (final operation in operations) {
      if (operation.operationId == operationId) return operation;
    }
    return null;
  }

  Future<bool> _showDownloadPrompt() {
    if (!mounted) return Future.value(false);
    if (widget.mobile) {
      return showAppMobileSheet<bool>(
        context: context,
        isDismissible: false,
        builder: (_) => const MobileSaplingParamsSheet(),
      ).then((confirmed) => confirmed == true);
    }
    final existing = _saplingParamsPromptCompleter;
    if (existing != null && !existing.isCompleted) return existing.future;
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

  Future<void> _cancel() async {
    if (_isBroadcasting) return;
    setState(() {
      _phase = LedgerSigningModalPhase.saving;
      _error = null;
      _deviceGuidance = null;
      _requestFailure = null;
    });
    _cancelled = true;
    await _cancelLedgerOperationSafely();
    try {
      await _lifecycle.run(_discardDraft);
    } catch (error, stackTrace) {
      log('SwapLedgerSigning.cancelDiscard: ERROR: $error\n$stackTrace');
      if (!mounted) {
        _releaseOperationClaim();
        return;
      }
      _cancelled = false;
      setState(() {
        _phase = LedgerSigningModalPhase.failed;
        _setError(_friendlyError(error), networkUpgradeHoldKind(error));
      });
      return;
    }
    if (!mounted) {
      _releaseOperationClaim();
      return;
    }
    final shouldRecoverCheckpoint = _operationCheckpointed;
    final recoveryCoordinator = shouldRecoverCheckpoint
        ? ref.read(ledgerOperationRecoveryCoordinatorProvider)
        : null;
    _releaseOperationClaim();
    if (recoveryCoordinator != null) {
      unawaited(
        recoveryCoordinator.recover().catchError((Object error, StackTrace st) {
          log('SwapLedgerSigning.cancelRecovery: ERROR: $error\n$st');
        }),
      );
    }
    widget.onCancel();
  }

  bool _ensureOperationClaim() {
    if (_operationClaim != null) return true;
    final accountUuid = widget.intent.accountUuid?.trim();
    if (accountUuid == null || accountUuid.isEmpty) return false;
    final operationKind = widget.intent.payMode
        ? LedgerSignedOperationKind.payDeposit
        : LedgerSignedOperationKind.swapDeposit;
    final operationId = _operationId ??= newLedgerSignedOperationId(
      kind: operationKind,
      accountUuid: accountUuid,
      externalRef: widget.intent.id,
    );
    final claim = _claimRegistry.tryClaim(operationId);
    if (claim == null) {
      _operationClaimUnavailable = true;
      return false;
    }
    _operationClaimUnavailable = false;
    _operationClaim = claim;
    return true;
  }

  void _releaseOperationClaim() {
    _operationClaim?.release();
    _operationClaim = null;
  }

  Future<void> _cancelLedgerOperationSafely() async {
    try {
      await _cancelLedgerOperation();
    } catch (e, st) {
      log('SwapLedgerSigning.cancel: ERROR: $e\n$st');
    }
  }

  Future<void> _discardDraft() async {
    final draft = _draft;
    if (draft == null) return;
    if (_operationCheckpointed) {
      await _signingService?.settlePcztDraftAfterLedgerBroadcast(
        draft: draft,
        status: _pendingBroadcastResult?.status,
      );
      if (identical(_draft, draft)) {
        _draft = null;
      }
      return;
    }
    await _signingService?.discardPcztDraft(draft: draft);
    if (identical(_draft, draft)) {
      _draft = null;
    }
  }

  String _friendlyError(Object error) {
    _requestFailure = LedgerRequestFailure.fromError(error);
    _deviceGuidance = ledgerFailureGuidance(
      context.l10n,
      error,
      requestKind: widget.intent.payMode
          ? LedgerRequestKind.payment
          : LedgerRequestKind.swap,
    );
    final upgradeHold = networkUpgradeHoldMessage(context.l10n, error);
    if (upgradeHold != null) return upgradeHold;
    final lower = error.toString().toLowerCase();
    final appInstruction = ledgerZcashAppOpenErrorInstruction(
      context.l10n,
      ref.read(rpcEndpointProvider).networkName,
    );
    if (_deviceGuidance != null) return _deviceGuidance!.message;
    if (LedgerRequestFailure.fromError(error) ==
        LedgerRequestFailure.declined) {
      return context.l10n.swapLedgerDeclined;
    }
    final usb = ledgerUsbErrorMessage(
      context.l10n,
      error,
      appInstruction: appInstruction,
    );
    if (usb != null) return usb;
    if (lower.contains('sapling')) {
      return context.l10n.ledgerFailureMsgSaplingRecipient;
    }
    if (lower.contains('broadcast') || lower.contains('sendtransaction')) {
      return context.l10n.swapLedgerBroadcastFailed;
    }
    return context.l10n.swapLedgerSigningIncomplete;
  }

  @override
  Widget build(BuildContext context) {
    // The deposit page below shows the send, locked as this is.
    if (_savedDepositTxid != null && _isBroadcasting) {
      return const PopScope<Object?>(
        canPop: false,
        child: AbsorbPointer(
          key: ValueKey('swap_ledger_sending_barrier'),
          child: SizedBox.expand(),
        ),
      );
    }
    final canLeave = !_isBroadcasting;
    final upgradeHold = _errorHold == NetworkUpgradeHold.hold;
    final pendingBroadcastResult = _pendingBroadcastResult;
    final postBroadcastRecovery = pendingBroadcastResult != null;
    // Retrying the same request fails the same way on the device.
    final requestNeedsRebuilding =
        _deviceGuidance?.retryable == false &&
        !postBroadcastRecovery &&
        !_operationClaimUnavailable;
    final expiredRecovery =
        pendingBroadcastResult != null &&
        classifyLedgerDepositBroadcastResult(pendingBroadcastResult) ==
            LedgerDepositBroadcastDisposition.expired;
    final broadcastConfirmed =
        pendingBroadcastResult?.status ==
            SwapDepositBroadcastStatus.broadcasted ||
        pendingBroadcastResult?.status ==
            SwapDepositBroadcastStatus.broadcastedStorageFailed;
    final modal = LedgerSigningModal(
      cancelling: _cancelled,
      connectionScope: _connectionScope,
      accountUuid: widget.intent.accountUuid,
      phase: _phase,
      failure: _phase == LedgerSigningModalPhase.failed
          ? LedgerSigningFailurePresentation(
              requestFailure: _requestFailure,
              pairingInvalid: _deviceGuidance?.pairingInvalid ?? false,
              pairingRecovery:
                  !postBroadcastRecovery &&
                  !_operationClaimUnavailable &&
                  (_deviceGuidance?.pairingRecovery ?? false),
              bluetoothRecovery:
                  !postBroadcastRecovery &&
                  !_operationClaimUnavailable &&
                  (_deviceGuidance?.bluetoothRecovery ?? false),
              title: postBroadcastRecovery
                  ? expiredRecovery
                        ? context.l10n.commonTransactionExpired
                        : broadcastConfirmed
                        ? context.l10n.swapLedgerTitleSent
                        : context.l10n.swapLedgerTitlePending
                  : _operationClaimUnavailable
                  ? context.l10n.swapLedgerTitleRecovery
                  : upgradeHold
                  ? networkUpgradeHoldActionLabel(context.l10n)
                  : context.l10n.commonLedgerSigningFailed,
              statusLabel: postBroadcastRecovery
                  ? expiredRecovery
                        ? context.l10n.swapLedgerStatusCleanup
                        : context.l10n.swapLedgerStatusSaving
                  : _operationClaimUnavailable
                  ? context.l10n.commonPleaseWait
                  : context.l10n.commonActionNeeded,
              actionNeeded:
                  !postBroadcastRecovery && !_operationClaimUnavailable,
              message: postBroadcastRecovery
                  ? expiredRecovery
                        ? context.l10n.swapLedgerMessageExpired
                        : broadcastConfirmed
                        ? context.l10n.swapLedgerMessageSentNotSaved
                        : context.l10n.swapLedgerMessageUncertain
                  : _operationClaimUnavailable
                  ? context.l10n.swapLedgerMessageBackground
                  : _error ?? context.l10n.swapLedgerSigningIncomplete,
              showDeviceAppPrompt:
                  !postBroadcastRecovery &&
                  !_operationClaimUnavailable &&
                  (_deviceGuidance?.showDeviceAppPrompt ?? false),
              showConnectionPicker:
                  !postBroadcastRecovery &&
                  !_operationClaimUnavailable &&
                  !upgradeHold,
              actionLabel: _operationClaimUnavailable || requestNeedsRebuilding
                  ? null
                  : postBroadcastRecovery
                  ? expiredRecovery
                        ? context.l10n.swapLedgerRetryCleanup
                        : context.l10n.commonRetrySaving
                  : context.l10n.commonTryAgain,
            )
          : null,
      onCancel: canLeave ? () => unawaited(_cancel()) : null,
      cancelLabel: _operationCheckpointed
          ? context.l10n.swapLedgerBackToActivity
          : context.l10n.commonCancel,
      onFailureAction:
          _phase == LedgerSigningModalPhase.failed &&
              !_operationClaimUnavailable &&
              !requestNeedsRebuilding
          ? () => unawaited(_retry())
          : null,
    );
    if (widget.mobile) {
      return Stack(
        key: const ValueKey('mobile_swap_ledger_signing_surface'),
        fit: StackFit.expand,
        children: [
          MobileLedgerSigningSurface(
            title: widget.intent.payMode
                ? context.l10n.swapSignPayment
                : context.l10n.swapSignZecDeposit,
            canLeave: canLeave,
            onBack: () => unawaited(_cancel()),
            child: modal,
          ),
          if (_showSaplingParamsPrompt)
            Positioned.fill(
              child: SaplingParamsPrompt(
                onDownload: () => _resolveSaplingParamsDialog(true),
                onCancel: () => _resolveSaplingParamsDialog(false),
              ),
            ),
        ],
      );
    }
    return Stack(
      key: const ValueKey('swap_ledger_signing_overlay_surface'),
      fit: StackFit.expand,
      children: [
        AppPaneModalOverlay(
          onDismiss: _isBroadcasting ? () {} : () => unawaited(_cancel()),
          child: modal,
        ),
        if (_showSaplingParamsPrompt)
          Positioned.fill(
            child: SaplingParamsPrompt(
              onDownload: () => _resolveSaplingParamsDialog(true),
              onCancel: () => _resolveSaplingParamsDialog(false),
            ),
          ),
      ],
    );
  }
}
