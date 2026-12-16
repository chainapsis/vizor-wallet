import '../../../../core/l10n/l10n.dart';
import '../../../../core/navigation/mobile_sidebar_exit.dart';
import '../../../keystone/providers/keystone_network_upgrade_notice_provider.dart';
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../../main.dart' show log;
import '../../../../core/layout/mobile/app_mobile_sheet.dart';
import '../../../../core/navigation/external_action_guard_hold.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../../core/widgets/app_icon.dart';
import '../../../../core/zcash/network_upgrade_hold.dart';
import '../../../../rust/api/sync.dart' as rust_sync;
import '../../../keystone/services/keystone_batch_signing.dart';
import '../../../keystone/widgets/mobile_keystone_pczt_signing_flow.dart';
import '../../../send/screens/mobile/mobile_send_screen.dart'
    show MobileSaplingParamsSheet;
import '../../../send/services/sapling_params.dart';
import '../../models/swap_deposit_broadcast_result.dart';
import '../../models/swap_activity_navigation.dart';
import '../../models/swap_hardware_broadcast_result.dart';
import '../../models/swap_models.dart';
import '../../providers/swap_state_provider.dart';
import '../../providers/swap_hardware_signing_service.dart';

class MobileSwapKeystoneSignArgs {
  const MobileSwapKeystoneSignArgs({
    required this.intent,
    this.startedFromReview = false,
    this.returnTarget = SwapActivityReturnTarget.activity,
  });

  const MobileSwapKeystoneSignArgs.fromReview({
    required this.intent,
    this.returnTarget = SwapActivityReturnTarget.swap,
  }) : startedFromReview = true;

  final SwapIntent intent;
  final bool startedFromReview;
  final SwapActivityReturnTarget returnTarget;
}

sealed class MobileSwapKeystoneSignResult {
  const MobileSwapKeystoneSignResult();
}

class MobileSwapKeystoneSignSuccess extends MobileSwapKeystoneSignResult {
  const MobileSwapKeystoneSignSuccess(this.broadcast);

  final SwapHardwareBroadcastResult broadcast;
}

class MobileSwapKeystoneSignFailure extends MobileSwapKeystoneSignResult {
  const MobileSwapKeystoneSignFailure(this.message);

  final String message;
}

class MobileSwapKeystoneSignScreen extends ConsumerStatefulWidget {
  const MobileSwapKeystoneSignScreen({
    required this.args,
    this.scannerBuilder,
    this.signedPcztDecoder,
    this.forceScannerActiveForTesting = false,
    super.key,
  });

  final MobileSwapKeystoneSignArgs args;
  final MobileKeystonePcztScannerBuilder? scannerBuilder;
  final MobileKeystonePcztDecoder? signedPcztDecoder;
  final bool forceScannerActiveForTesting;

  @override
  ConsumerState<MobileSwapKeystoneSignScreen> createState() =>
      _MobileSwapKeystoneSignScreenState();
}

// The whole screen is one signing session: a deposit PCZT QR the Keystone
// camera reads, then the signed result scanned back. The hold covers both.
class _MobileSwapKeystoneSignScreenState
    extends ConsumerState<MobileSwapKeystoneSignScreen>
    with ExternalActionGuardHoldMixin {
  SwapHardwareSigningService? _signingService;
  SwapHardwarePcztDraft? _draft;
  Future<SwapHardwarePcztDraft>? _draftCreation;
  Future<void>? _discardFuture;
  SaplingParamsStatus? _saplingParams;

  @override
  void dispose() {
    unawaited(
      _discardDraft().catchError((Object e) {
        log('MobileSwapKeystoneSign: cleanup failed: $e');
      }),
    );
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MobileSidebarExitScope(
      canNavigate: !_cancelling && !_cancelled,
      onExit: () async {
        setState(() {
          _cancelling = true;
          _cancelled = true;
        });
        try {
          await _discardDraft();
          if (!mounted) return false;
          ref
              .read(swapStateProvider.notifier)
              .clearPendingHardwareSigningIntent(widget.args.intent.id);
          return true;
        } catch (_) {
          if (mounted) {
            setState(() {
              _cancelling = false;
              _cancelled = false;
            });
          }
          return false;
        }
      },
      child: PopScope<void>(
        canPop: false,
        child: AbsorbPointer(
          absorbing: _cancelling,
          child: MobileKeystonePcztSigningFlow(
            networkUpgradeNotice: ref.watch(
              keystoneNetworkUpgradeNoticeProvider,
            ),
            title: _cancelling
                ? context.l10n.commonCancelling
                : context.l10n.swapSignZecDeposit,
            failedTitle: context.l10n.swapKeystoneFailedTitle,
            description: context.l10n.commonKeystoneScanTransaction,
            preparePczt: _preparePczt,
            onSigned: _handleSignedPczt,
            friendlyError: _friendlyError,
            onCancel: _handleCancel,
            signedPcztDecoder:
                widget.signedPcztDecoder ?? _decodeSigningResponse,
            expectedSignedUrType: 'zcash-batch-sig-result',
            unexpectedUrMessage: context.l10n.commonKeystoneScanSignatureResult,
            scannerBuilder: widget.scannerBuilder,
            forceScannerActiveForTesting: widget.forceScannerActiveForTesting,
            keyPrefix: 'mobile_swap_keystone_sign',
            scanCaption: context.l10n.swapKeystoneScanCaption,
            finalizingSignatureLabel: context.l10n.swapKeystoneFinalizing,
            logTag: 'MobileSwapKeystoneSign',
          ),
        ),
      ),
    );
  }

  Future<MobileKeystonePcztSigningPayload> _preparePczt(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final accountUuid = widget.args.intent.accountUuid;
    if (accountUuid == null || accountUuid.trim().isEmpty) {
      throw StateError('Swap account is missing.');
    }

    final service = ref.read(swapHardwareSigningServiceProvider);
    _signingService = service;
    final creation = service.createZecDepositPczt(
      accountUuid: accountUuid,
      intent: widget.args.intent,
    );
    _draftCreation = creation;
    final draft = await creation;
    _draft = draft;
    if (!mounted || _cancelled) {
      await _discardDraft();
      throw const MobileKeystonePcztSigningAborted();
    }

    try {
      SaplingParamsStatus? saplingParams;
      if (draft.needsSaplingParams) {
        saplingParams = await loadSaplingParamsStatus();
        if (!saplingParams.complete) {
          if (!context.mounted) {
            throw const MobileKeystonePcztSigningAborted();
          }
          final confirmed = await _confirmSaplingParamsDownload(context);
          if (!confirmed) {
            throw const MobileKeystonePcztSigningAborted();
          }
          await downloadMissingSaplingParams(
            saplingParams,
            log: (message) => log('MobileSwapKeystoneSign: $message'),
          );
          saplingParams = await loadSaplingParamsStatus();
        }
      }

      final urParts = await service.encodeSigningUrParts(draft: draft);
      if (!mounted || _cancelled) {
        throw const MobileKeystonePcztSigningAborted();
      }
      _saplingParams = saplingParams;

      return MobileKeystonePcztSigningPayload(
        urParts: urParts,
        pcztWithProofs: service.addProofsForSigning(
          draft: draft,
          spendParamsPath: draft.needsSaplingParams
              ? saplingParams!.spendPath
              : null,
          outputParamsPath: draft.needsSaplingParams
              ? saplingParams!.outputPath
              : null,
        ),
      );
    } catch (_) {
      await _discardDraft();
      rethrow;
    }
  }

  Future<bool> _confirmSaplingParamsDownload(BuildContext context) async {
    final confirmed = await showAppMobileSheet<bool>(
      context: context,
      isDismissible: false,
      builder: (_) => const MobileSaplingParamsSheet(),
    );
    return confirmed == true;
  }

  Future<Uint8List> _decodeSigningResponse(List<int> responseCbor) async {
    if (_cancelled) {
      throw StateError(
        'Signing was cancelled. Return to the composer to try again.',
      );
    }
    final service = _signingService;
    final draft = _draft;
    if (service == null || draft == null) {
      throw StateError('Keystone signing could not be prepared.');
    }
    return Uint8List.fromList(
      await service.decodeSigningResponse(
        draft: draft,
        responseCbor: responseCbor,
      ),
    );
  }

  Future<void> _handleSignedPczt(
    BuildContext context,
    WidgetRef ref,
    List<int> pcztWithProofs,
    Uint8List signedPczt,
  ) async {
    if (_cancelled) {
      throw StateError(
        'Signing was cancelled. Return to the composer to try again.',
      );
    }
    final draft = _draft;
    final saplingParams = _saplingParams;
    if (draft == null || (draft.needsSaplingParams && saplingParams == null)) {
      throw StateError('Keystone signing could not be prepared.');
    }

    late final rust_sync.ExtractAndBroadcastPcztResult result;
    try {
      final service = _signingService;
      if (service == null) {
        throw StateError('Keystone signing service is unavailable.');
      }
      // The service owns proposal-lock cleanup from this point onward. Clear
      // the UI's reference before awaiting network I/O so dispose cannot
      // concurrently release a lock whose broadcast result is still unknown.
      _draft = null;
      result = await service.broadcastSignedPczt(
        draft: draft,
        pcztWithProofsBytes: pcztWithProofs,
        pcztWithSignaturesBytes: signedPczt,
        spendParamsPath: draft.needsSaplingParams
            ? saplingParams!.spendPath
            : null,
        outputParamsPath: draft.needsSaplingParams
            ? saplingParams!.outputPath
            : null,
      );
      log(
        'MobileSwapKeystoneSign: broadcast complete kind=zecDeposit '
        'tx=${_shortSwapValue(result.txid)} status=${result.status}',
      );
    } catch (e, st) {
      log('MobileSwapKeystoneSign._broadcast: ERROR: $e\n$st');
      if (!context.mounted) return;
      await _completeWithFailure(context, _friendlyError(e));
      return;
    }

    if (!context.mounted) return;
    if (!_hasBroadcastTxid(result)) {
      await _completeWithFailure(
        context,
        _friendlyBroadcastFailureMessage(result.message),
      );
      return;
    }
    if (result.status != SwapDepositBroadcastStatus.broadcasted) {
      log(
        'MobileSwapKeystoneSign: broadcast returned ${result.status} '
        'with tx=${_shortSwapValue(result.txid)}; recording txid for swap tracking',
      );
    }
    if (!context.mounted) return;
    await _completeWithBroadcast(
      context,
      SwapHardwareBroadcastResult(
        txHash: result.txid,
        status: result.status,
        message: result.message,
        notices: result.notices,
      ),
    );
  }

  Future<void> _completeWithBroadcast(
    BuildContext context,
    SwapHardwareBroadcastResult broadcast,
  ) async {
    if (!widget.args.startedFromReview) {
      if (!context.mounted) return;
      context.pop(MobileSwapKeystoneSignSuccess(broadcast));
      return;
    }

    await ref
        .read(swapStateProvider.notifier)
        .recordHardwareDepositBroadcast(
          intent: widget.args.intent,
          broadcast: broadcast,
        );
    if (!context.mounted) return;
    if (context.canPop()) {
      context.pop(MobileSwapKeystoneSignSuccess(broadcast));
      return;
    }
    // Pay reviews land on the branded submitted screen, matching the
    // software pay path; swap reviews keep the activity-detail landing.
    if (widget.args.returnTarget == SwapActivityReturnTarget.pay) {
      context.go(
        '/pay/submitted/${Uri.encodeComponent(widget.args.intent.id)}',
      );
      return;
    }
    context.go(
      swapActivityDetailUri(
        intentId: widget.args.intent.id,
        returnTarget: widget.args.returnTarget,
      ).toString(),
    );
  }

  Future<void> _completeWithFailure(
    BuildContext context,
    String message,
  ) async {
    if (widget.args.startedFromReview) {
      throw _MobileSwapKeystoneSignFailureException(message);
    }
    if (!context.mounted) return;
    context.pop(MobileSwapKeystoneSignFailure(message));
  }

  var _cancelling = false;
  var _cancelled = false;

  Future<void> _handleCancel() async {
    if (_cancelling) return;
    setState(() {
      _cancelling = true;
      _cancelled = true;
    });
    // Awaited: the busy hold lifts on dispose, and a parked link must not be
    // pre-checked against inputs the draft's proposal still holds.
    try {
      await _discardDraft();
    } catch (e) {
      if (mounted) setState(() => _cancelling = false);
      log('MobileSwapKeystoneSign: cancellation failed: $e');
      if (mounted) {
        showAppToast(
          context,
          context.l10n.commonCancelFailedRetry,
          iconName: AppIcons.warningCircle,
          tone: AppToastTone.destructive,
        );
      }
      return;
    }
    if (!mounted) return;
    if (widget.args.startedFromReview) {
      ref
          .read(swapStateProvider.notifier)
          .clearPendingHardwareSigningIntent(widget.args.intent.id);
      context.go(widget.args.returnTarget.path);
      return;
    }
    if (context.canPop()) {
      context.pop();
      return;
    }
    context.go(widget.args.returnTarget.path);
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

  bool _hasBroadcastTxid(rust_sync.ExtractAndBroadcastPcztResult result) {
    return switch (result.status) {
      SwapDepositBroadcastStatus.broadcasted ||
      SwapDepositBroadcastStatus.broadcastUnknown ||
      SwapDepositBroadcastStatus.broadcastedStorageFailed =>
        result.txid.trim().isNotEmpty,
      _ => false,
    };
  }

  String _friendlyBroadcastFailureMessage(String? message) {
    final trimmed = message?.trim();
    if (trimmed == null || trimmed.isEmpty) {
      return context.l10n.swapKeystoneBroadcastFailed;
    }
    return _friendlyError(trimmed);
  }

  String _friendlyError(Object error) {
    if (error is _MobileSwapKeystoneSignFailureException) {
      return error.message;
    }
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
    if (lower.contains('pczt') || lower.contains('signature')) {
      return context.l10n.commonKeystoneSignatureCouldNotBeApplied;
    }
    if (lower.contains('broadcast') || lower.contains('sendtransaction')) {
      return context.l10n.swapKeystoneBroadcastFailed;
    }
    return context.l10n.swapKeystoneIncomplete;
  }
}

class _MobileSwapKeystoneSignFailureException implements Exception {
  const _MobileSwapKeystoneSignFailureException(this.message);

  final String message;

  @override
  String toString() => message;
}

String _shortSwapValue(String? value) {
  if (value == null) return 'null';
  if (value.length <= 16) return value;
  return '${value.substring(0, 7)}...${value.substring(value.length - 6)}';
}
