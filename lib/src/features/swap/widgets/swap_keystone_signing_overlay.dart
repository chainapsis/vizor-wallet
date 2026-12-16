import '../../keystone/providers/keystone_network_upgrade_notice_provider.dart';
import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/l10n/l10n.dart';
import '../../../../main.dart' show log;
import '../../../core/navigation/external_action_guard_hold.dart';
import '../../../core/widgets/app_pane_modal_overlay.dart';
import '../../../rust/api/sync.dart' as rust_sync;
import '../../keystone/services/keystone_batch_signing.dart';
import '../../keystone/widgets/keystone_signing_modal.dart';
import '../../send/services/sapling_params.dart';
import '../../send/screens/keystone_send_scan_screen.dart';
import '../../send/widgets/sapling_params_prompt.dart';
import '../models/swap_deposit_broadcast_result.dart';
import '../models/swap_hardware_broadcast_result.dart';
import '../models/swap_models.dart';
import '../providers/swap_hardware_signing_service.dart';
import '../../../core/zcash/broadcast_notice_text.dart';
import '../../../core/zcash/network_upgrade_hold.dart';

class SwapKeystoneSigningOverlay extends ConsumerStatefulWidget {
  const SwapKeystoneSigningOverlay({
    required this.intent,
    required this.onCancel,
    required this.onDepositBroadcast,
    super.key,
  });

  final SwapIntent intent;
  final VoidCallback onCancel;
  final Future<void> Function(SwapHardwareBroadcastResult) onDepositBroadcast;

  @override
  ConsumerState<SwapKeystoneSigningOverlay> createState() =>
      _SwapKeystoneSigningOverlayState();
}

enum _SwapKeystonePhase { preparing, ready, broadcasting, failed }

// The overlay drives a device approval over an animated PCZT QR while
// `matchedLocation` stays on the swap pane, so only a busy-surface hold can
// tell the payment-URI drain that this surface is mid-session.
class _SwapKeystoneSigningOverlayState
    extends ConsumerState<SwapKeystoneSigningOverlay>
    with ExternalActionGuardHoldMixin {
  _SwapKeystonePhase _phase = _SwapKeystonePhase.preparing;
  bool _showSaplingParamsPrompt = false;
  Completer<bool>? _saplingParamsPromptCompleter;
  String? _error;
  SwapHardwareSigningService? _signingService;
  SwapHardwarePcztDraft? _draft;
  Future<SwapHardwarePcztDraft>? _draftCreation;
  Future<void>? _discardFuture;
  bool _cancelling = false;
  bool _cancelled = false;
  List<String> _urParts = const [];
  List<int>? _pcztWithProofs;
  SaplingParamsStatus? _saplingParams;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_preparePczt());
    });
  }

  @override
  void dispose() {
    final completer = _saplingParamsPromptCompleter;
    _saplingParamsPromptCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete(false);
    }
    unawaited(
      _discardDraft().catchError((Object e) {
        log('SwapKeystoneSigning: cleanup failed: $e');
      }),
    );
    super.dispose();
  }

  Future<void> _preparePczt() async {
    try {
      final accountUuid = widget.intent.accountUuid;
      if (accountUuid == null || accountUuid.trim().isEmpty) {
        throw StateError('Swap account is missing.');
      }

      final service = ref.read(swapHardwareSigningServiceProvider);
      _signingService = service;
      final creation = service.createZecDepositPczt(
        accountUuid: accountUuid,
        intent: widget.intent,
      );
      _draftCreation = creation;
      final draft = await creation;
      _draft = draft;
      if (!mounted || _cancelled) {
        await _discardDraft();
        return;
      }

      SaplingParamsStatus? saplingParams;
      if (draft.needsSaplingParams) {
        saplingParams = await loadSaplingParamsStatus();
        if (!saplingParams.complete) {
          final confirmed = await _showDownloadPrompt();
          if (!confirmed) {
            await _discardDraft();
            if (!mounted) return;
            setState(() {
              _phase = _SwapKeystonePhase.failed;
              _error = context.l10n.commonSigningCancelledBeforeParams;
            });
            return;
          }
          await downloadMissingSaplingParams(
            saplingParams,
            log: (message) => log('SwapKeystoneSigning: $message'),
          );
          saplingParams = await loadSaplingParamsStatus();
        }
      }

      final urParts = await service.encodeSigningUrParts(draft: draft);
      if (!mounted || _cancelled) return;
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
        _phase = _SwapKeystonePhase.ready;
        _draft = draft;
        _urParts = urParts;
        _saplingParams = saplingParams;
        _pcztWithProofs = pcztWithProofs;
      });
    } catch (e, st) {
      log('SwapKeystoneSigning._preparePczt: ERROR: $e\n$st');
      if (_cancelling) return;
      if (!mounted) {
        unawaited(
          _discardDraft().catchError((Object e) {
            log('SwapKeystoneSigning: cleanup failed: $e');
          }),
        );
        return;
      }
      setState(() {
        _phase = _SwapKeystonePhase.failed;
        _error = _friendlyError(e);
      });
    }
  }

  Future<bool> _showDownloadPrompt() {
    if (!mounted) return Future.value(false);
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

  Future<void> _getSignature() async {
    if (_cancelled ||
        _phase != _SwapKeystonePhase.ready ||
        _pcztWithProofs == null) {
      return;
    }
    setState(() => _error = null);
    final responseCbor = await context.push<List<int>>(
      '/send/keystone/scan',
      extra: const KeystoneSendScanArgs.batch(),
    );
    if (responseCbor == null || !mounted || _cancelled) return;
    final service = _signingService;
    final draft = _draft;
    if (service == null || draft == null) return;
    try {
      final signatures = await service.decodeSigningResponse(
        draft: draft,
        responseCbor: responseCbor,
      );
      if (!mounted || _cancelled) return;
      await _broadcast(signatures);
    } catch (e, st) {
      log('SwapKeystoneSigning._getSignature: ERROR: $e\n$st');
      if (!mounted) return;
      setState(() {
        _error = context.l10n.commonThisQRCodeDoesNotMatch;
      });
    }
  }

  Future<void> _broadcast(List<int> signatures) async {
    final draft = _draft;
    final pcztWithProofs = _pcztWithProofs;
    final saplingParams = _saplingParams;
    if (draft == null ||
        pcztWithProofs == null ||
        (draft.needsSaplingParams && saplingParams == null)) {
      return;
    }

    setState(() {
      _phase = _SwapKeystonePhase.broadcasting;
      _error = null;
    });

    try {
      final service = _signingService;
      if (service == null) {
        throw StateError('Keystone signing service is unavailable.');
      }
      // The service owns proposal-lock cleanup from this point onward. Clear
      // the overlay's reference before awaiting network I/O so dispose cannot
      // concurrently release a lock whose broadcast result is still unknown.
      _draft = null;
      final result = await service.broadcastSignedPczt(
        draft: draft,
        pcztWithProofsBytes: pcztWithProofs,
        pcztWithSignaturesBytes: signatures,
        spendParamsPath: draft.needsSaplingParams
            ? saplingParams!.spendPath
            : null,
        outputParamsPath: draft.needsSaplingParams
            ? saplingParams!.outputPath
            : null,
      );
      log(
        'SwapKeystoneSigning: broadcast complete kind=zecDeposit '
        'tx=${_shortSwapValue(result.txid)} status=${result.status}',
      );
      if (!_hasBroadcastTxid(result)) {
        if (!mounted) return;
        setState(() {
          _phase = _SwapKeystonePhase.failed;
          _error =
              networkUpgradeHoldMessage(context.l10n, result.message ?? '') ??
              broadcastResultText(
                context.l10n,
                notices: result.notices,
                message: result.message,
              ) ??
              context.l10n.swapKeystoneStatusUncertain;
        });
        return;
      }
      if (result.status != SwapDepositBroadcastStatus.broadcasted) {
        log(
          'SwapKeystoneSigning: broadcast returned ${result.status} '
          'with tx=${_shortSwapValue(result.txid)}; recording txid for swap tracking',
        );
      }
      final broadcast = SwapHardwareBroadcastResult(
        txHash: result.txid,
        status: result.status,
        message: result.message,
        notices: result.notices,
      );
      await widget.onDepositBroadcast(broadcast);
    } catch (e, st) {
      log('SwapKeystoneSigning._broadcast: ERROR: $e\n$st');
      if (!mounted) return;
      setState(() {
        _phase = _SwapKeystonePhase.failed;
        _error = _friendlyError(e);
      });
    }
  }

  bool _hasBroadcastTxid(rust_sync.ExtractAndBroadcastPcztResult result) {
    return switch (result.status) {
      SwapDepositBroadcastStatus.broadcasted ||
      SwapDepositBroadcastStatus.broadcastUnknown ||
      SwapDepositBroadcastStatus.broadcastedStorageFailed =>
        result.txid.trim().isNotEmpty,
      _ => false,
    };
  }

  Future<void> _cancel() async {
    if (_cancelling || _phase == _SwapKeystonePhase.broadcasting) return;
    setState(() {
      _cancelling = true;
      _cancelled = true;
    });
    try {
      await _discardDraft();
      if (mounted) widget.onCancel();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _cancelling = false;
        _phase = _SwapKeystonePhase.failed;
        _error = context.l10n.commonCancelFailedRetry;
      });
    }
  }

  Future<void> _discardDraft() =>
      _discardFuture ??= _releaseDraft().catchError((Object error) {
        _discardFuture = null;
        throw error;
      });

  Future<void> _releaseDraft() async {
    try {
      await _draftCreation;
    } catch (_) {
      // Failed creation owns cleanup of any partial proposal.
    }
    final draft = _draft;
    if (draft == null) return;
    await _signingService?.discardPcztDraft(draft: draft);
    _draft = null;
  }

  @override
  Widget build(BuildContext context) {
    final modalPhase = switch (_phase) {
      _SwapKeystonePhase.ready => KeystoneSigningModalPhase.ready,
      _SwapKeystonePhase.failed => KeystoneSigningModalPhase.failed,
      _SwapKeystonePhase.preparing ||
      _SwapKeystonePhase.broadcasting => KeystoneSigningModalPhase.preparing,
    };
    final isBroadcasting = _phase == _SwapKeystonePhase.broadcasting;

    return Stack(
      key: const ValueKey('swap_keystone_signing_overlay_surface'),
      fit: StackFit.expand,
      children: [
        AppPaneModalOverlay(
          onDismiss: _cancel,
          child: KeystoneSigningModal(
            networkUpgradeNotice: ref.watch(
              keystoneNetworkUpgradeNoticeProvider,
            ),
            phase: modalPhase,
            urParts: _urParts,
            error: _error,
            title: isBroadcasting
                ? context.l10n.swapKeystoneBroadcastingTitle
                : context.l10n.swapKeystoneSignTitle,
            subtitle: isBroadcasting
                ? context.l10n.commonSubmittingTransaction
                : context.l10n.commonScanToSign,
            instruction: isBroadcasting
                ? context.l10n.commonKeepVizorOpenWhileTheTransaction
                : _phase == _SwapKeystonePhase.failed
                ? null
                : _error ?? context.l10n.commonKeystoneAfterScan,
            primaryLabel: _phase == _SwapKeystonePhase.failed || isBroadcasting
                ? null
                : context.l10n.commonGetSignature,
            onPrimary:
                !_cancelling &&
                    _phase == _SwapKeystonePhase.ready &&
                    _pcztWithProofs != null
                ? () => unawaited(_getSignature())
                : null,
            secondaryLabel: _cancelling
                ? context.l10n.commonCancelling
                : isBroadcasting
                ? null
                : context.l10n.commonCancel,
            onSecondary: _cancel,
          ),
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

  String _friendlyError(Object error) {
    final upgradeHold = networkUpgradeHoldMessage(context.l10n, error);
    if (upgradeHold != null) return upgradeHold;
    final lower = error.toString().toLowerCase();
    if (lower.contains('does not support tex')) {
      return context.l10n.swapKeystoneNoTex;
    }
    final batchError = keystoneBatchSigningFriendlyError(
      context.l10n,
      error,
      subject: KeystoneBatchSubject.deposit,
    );
    if (batchError != null) return batchError;
    if (lower.contains('sapling') || lower.contains('download')) {
      return context.l10n.commonProvingParamsFailed;
    }
    if (lower.contains('proposal not found')) {
      return context.l10n.commonSigningExpired;
    }
    if (lower.contains('broadcast') || lower.contains('sendtransaction')) {
      return context.l10n.swapKeystoneBroadcastFailed;
    }
    if (lower.contains('pczt') || lower.contains('signature')) {
      return context.l10n.commonKeystoneSignatureCouldNotBeApplied;
    }
    return context.l10n.swapKeystoneIncomplete;
  }
}

String _shortSwapValue(String? value) {
  if (value == null) return 'null';
  if (value.length <= 16) return value;
  return '${value.substring(0, 7)}...${value.substring(value.length - 6)}';
}
