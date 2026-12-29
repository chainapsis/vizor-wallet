import '../../../../core/l10n/l10n.dart';
import '../../../../core/navigation/mobile_sidebar_exit.dart';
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
import '../../../keystone/services/keystone_batch_signing.dart';
import '../../../keystone/widgets/mobile_keystone_pczt_signing_flow.dart';
import '../../../send/screens/mobile/mobile_send_screen.dart'
    show MobileSaplingParamsSheet;
import '../../../send/services/sapling_params.dart';
import '../../models/swap_models.dart';
import '../../providers/swap_hardware_signing_service.dart';

/// The deposit page pushes the signing screen with this, and gets the
/// [SwapSignedKeystoneDeposit] back, or null when signing was cancelled.
class MobileSwapKeystoneSignArgs {
  const MobileSwapKeystoneSignArgs({required this.intent});

  final SwapIntent intent;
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
          return mounted;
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

    if (!context.mounted) return;
    // The deposit page owns the proposal from here, so disposal must not
    // release it.
    _draft = null;
    context.pop(
      SwapSignedKeystoneDeposit(
        draft: draft,
        pcztWithProofs: pcztWithProofs,
        signatures: signedPczt,
        saplingParams: saplingParams,
      ),
    );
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
    context.pop();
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
    if (lower.contains('pczt') || lower.contains('signature')) {
      return context.l10n.commonKeystoneSignatureCouldNotBeApplied;
    }
    return context.l10n.swapKeystoneIncomplete;
  }
}
