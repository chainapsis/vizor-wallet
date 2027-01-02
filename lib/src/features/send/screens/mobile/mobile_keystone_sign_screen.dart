import '../../../quantum_safe/quantum_safe_hardware.dart';
import '../../../../core/l10n/l10n.dart';
import '../../../../core/navigation/mobile_sidebar_exit.dart';
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../../main.dart' show log;
import '../../../../core/navigation/external_action_guard_hold.dart';
import '../../../../core/layout/mobile/app_mobile_sheet.dart';
import '../../../../core/storage/wallet_paths.dart';
import '../../../../providers/rpc_endpoint_failover_provider.dart';
import '../../../../providers/sync_provider.dart';
import '../../../../rust/api/keystone.dart' as rust_keystone;
import '../../../../rust/api/sync.dart' as rust_sync;
import '../../../keystone/services/keystone_batch_signing.dart';
import '../../../keystone/services/keystone_qr_config.dart';
import '../../../keystone/widgets/mobile_keystone_pczt_signing_flow.dart';
import '../../services/sapling_params.dart';
import '../../services/send_flow.dart';
import 'mobile_send_screen.dart' show MobileSaplingParamsSheet;
import '../../../../core/zcash/network_upgrade_hold.dart';

/// Mobile Keystone signing. The send-specific work here is only PCZT
/// preparation and the result payload; the QR display and signed-PCZT scan are
/// shared by every mobile Keystone signing surface.
class MobileKeystoneSignScreen extends ConsumerStatefulWidget {
  const MobileKeystoneSignScreen({
    required this.args,
    this.loadWalletDbPath = getWalletDbPath,
    super.key,
  });

  final SendReviewArgs args;
  final Future<String> Function() loadWalletDbPath;

  @override
  ConsumerState<MobileKeystoneSignScreen> createState() =>
      _MobileKeystoneSignScreenState();
}

class MobileKeystoneSigningRounds {
  MobileKeystoneSigningRounds({required this.args})
    : count = args.usesTexFlow || args.vaultTex ? 2 : 1;

  final SendReviewArgs args;
  final int count;
  int index = 0;
  bool quantumSafe = false;
  final List<List<int>> proofs = [];
  final List<List<int>> signatures = [];

  String title(AppLocalizations l10n) => count == 2
      ? l10n.sendSignConfirmTransactionOfTwo(index + 1)
      : l10n.sendSignConfirmTransaction;

  bool add(List<int> proof, List<int> signature) {
    proofs.add(proof);
    signatures.add(signature);
    if (index + 1 < count) {
      index++;
      return false;
    }
    return true;
  }

  KeystoneBroadcastArgs result() => KeystoneBroadcastArgs(
    reviewArgs: args,
    quantumSafe: quantumSafe,
    pcztWithProofs: quantumSafe ? const [] : List<List<int>>.of(proofs),
    pcztWithSignatures: List<List<int>>.of(signatures),
  );
}

// Held at the screen rather than inside the signing flow: the flow is keyed
// per signing round, so a hold taken there would fall back to zero between
// rounds and let a parked link through in the gap.
class _MobileKeystoneSignScreenState
    extends ConsumerState<MobileKeystoneSignScreen>
    with ExternalActionGuardHoldMixin {
  bool _proposalOwnershipTransferred = false;
  bool _cancelRequested = false;
  Future<Object?>? _proposalConsumption;
  late final SyncNotifier _syncNotifier;
  late final MobileKeystoneSigningRounds _rounds;
  List<MobileKeystonePcztSigningPayload>? _payloads;
  List<KeystoneBatchSigningRequest?>? _batchRequests;

  @override
  void initState() {
    super.initState();
    _syncNotifier = ref.read(syncProvider.notifier);
    _rounds = MobileKeystoneSigningRounds(args: widget.args);
  }

  @override
  void dispose() {
    if (!_proposalOwnershipTransferred) {
      unawaited(
        discardSendProposal(
          syncNotifier: _syncNotifier,
          accountUuid: widget.args.proposalAccountUuid,
          proposalId: widget.args.proposalId,
          sendFlowId: widget.args.sendFlowId,
          logContext: 'MobileKeystoneSign(dispose)',
        ),
      );
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MobileSidebarExitScope(
      canNavigate: !_cancelRequested && !_proposalOwnershipTransferred,
      onExit: _leaveViaSidebar,
      child: PopScope<void>(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) _proposalOwnershipTransferred = true;
        },
        child: AbsorbPointer(
          absorbing: _cancelRequested,
          child: MobileKeystonePcztSigningFlow(
            key: ValueKey('mobile_keystone_sign_round_${_rounds.index}'),
            title: _cancelRequested
                ? context.l10n.commonCancelling
                : _rounds.title(context.l10n),
            description: _rounds.count == 2
                ? context.l10n.sendKeystoneTexTwoApprovals(_rounds.index + 1)
                : context.l10n.commonKeystoneScanTransaction,
            preparePczt: _preparePczt,
            onSigned: _handleSignedPczt,
            signedPcztDecoder: _decodeKeystoneResponse,
            expectedSignedUrType: widget.args.usesTexFlow || _rounds.quantumSafe
                ? 'zcash-pczt'
                : 'zcash-batch-sig-result',
            friendlyError: _friendlyError,
            keyPrefix: 'mobile_keystone_sign',
            scanCaption: context.l10n.sendKeystoneScanToFinish,
            logTag: 'MobileKeystoneSign',
            onCancel: _cancelSigning,
          ),
        ),
      ),
    );
  }

  Future<bool> _leaveViaSidebar() async {
    if (_cancelRequested || _proposalOwnershipTransferred) return false;
    setState(() => _cancelRequested = true);
    try {
      await _proposalConsumption;
    } catch (_) {
      /* Cleanup is idempotent. */
    }
    final released = await discardSendProposal(
      syncNotifier: _syncNotifier,
      accountUuid: widget.args.proposalAccountUuid,
      proposalId: widget.args.proposalId,
      sendFlowId: widget.args.sendFlowId,
      logContext: 'MobileKeystoneSign(sidebar)',
    );
    if (!mounted) return false;
    setState(() {
      _cancelRequested = false;
      _proposalOwnershipTransferred = released;
    });
    return released;
  }

  Future<void> _cancelSigning() async {
    if (_cancelRequested || _proposalOwnershipTransferred) return;
    setState(() => _cancelRequested = true);
    // Finish an in-flight creator before the review releases its input lock.
    try {
      await _proposalConsumption;
    } catch (_) {
      // The review handles idempotent cleanup of failed creation as well.
    }
    if (!mounted) return;
    _proposalOwnershipTransferred = true;
    context.pop();
  }

  Future<MobileKeystonePcztSigningPayload> _preparePczt(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final cached = _payloads;
    if (cached != null) return cached[_rounds.index];
    final dbPath = await widget.loadWalletDbPath();
    if (!mounted || _cancelRequested || _proposalOwnershipTransferred) {
      throw const MobileKeystonePcztSigningAborted();
    }
    if (_rounds.quantumSafe && _rounds.index > 0) {
      // Leg B spends leg A's output, so its request needs the signed leg A.
      final payment = await rust_sync.bonsaiKeystoneSignRequest(
        dbPath: dbPath,
        lightwalletdUrl: ref
            .read(rpcEndpointFailoverProvider)
            .current
            .normalizedLightwalletdUrl,
        proposalId: widget.args.proposalId,
        sendFlowId: widget.args.sendFlowId,
        signedPczt: Uint8List.fromList(_rounds.signatures.first),
      );
      if (payment == null) throw StateError('Missing Keystone TEX request.');
      final parts = await rust_keystone.encodePcztUrParts(
        pcztBytes: payment,
        maxFragmentLen: BigInt.from(keystoneQrFragmentLength),
      );
      if (!mounted || _cancelRequested || _proposalOwnershipTransferred) {
        throw const MobileKeystonePcztSigningAborted();
      }
      return MobileKeystonePcztSigningPayload(
        urParts: parts,
        pcztWithProofs: Future.value(const []),
      );
    }
    var saplingParams = await loadSaplingParamsStatus();
    if (!mounted || _cancelRequested || _proposalOwnershipTransferred) {
      throw const MobileKeystonePcztSigningAborted();
    }

    if (widget.args.needsSaplingParams && !saplingParams.complete) {
      if (!context.mounted) {
        throw const MobileKeystonePcztSigningAborted();
      }
      final confirmed = await _confirmSaplingParamsDownload(context);
      if (!confirmed) {
        throw const MobileKeystonePcztSigningAborted();
      }
      await downloadMissingSaplingParams(
        saplingParams,
        log: (message) => log('MobileKeystoneSign: $message'),
      );
      saplingParams = await loadSaplingParamsStatus();
    }

    if (!mounted || _cancelRequested || _proposalOwnershipTransferred) {
      throw const MobileKeystonePcztSigningAborted();
    }
    final endpoint = await ref
        .read(rpcEndpointFailoverProvider.notifier)
        .ensureReady();
    if (!mounted || _cancelRequested || _proposalOwnershipTransferred) {
      throw const MobileKeystonePcztSigningAborted();
    }
    if (!widget.args.usesTexFlow && ref.read(bonsaiHardwareEnabledProvider)) {
      final Uint8List? request;
      try {
        request = await prepareKeystoneSignRequest(
          ref,
          proposalId: widget.args.proposalId,
          sendFlowId: widget.args.sendFlowId,
          accountUuid: widget.args.proposalAccountUuid,
          dbPath: dbPath,
          lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
        );
      } on PublicRecoveryCancelled {
        throw const MobileKeystonePcztSigningAborted();
      }
      if (!mounted || _cancelRequested || _proposalOwnershipTransferred) {
        throw const MobileKeystonePcztSigningAborted();
      }
      if (request != null) {
        final parts = await rust_keystone.encodePcztUrParts(
          pcztBytes: request,
          maxFragmentLen: BigInt.from(keystoneQrFragmentLength),
        );
        if (!mounted || _cancelRequested || _proposalOwnershipTransferred) {
          throw const MobileKeystonePcztSigningAborted();
        }
        setState(() => _rounds.quantumSafe = true);
        _batchRequests = List.filled(_rounds.count, null);
        // The Bonsai signer returns a signed PCZT. Rust proves it after scanning.
        return MobileKeystonePcztSigningPayload(
          urParts: parts,
          pcztWithProofs: Future.value(const []),
        );
      }
    }
    final texFuture = widget.args.usesTexFlow
        ? rust_sync.createTexPcztsFromProposal(
            dbPath: dbPath,
            lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
            network: endpoint.networkName,
            proposalId: widget.args.proposalId,
            sendFlowId: widget.args.sendFlowId,
          )
        : null;
    _proposalConsumption = texFuture;
    final texPczts = await texFuture;
    if (!mounted || _cancelRequested || _proposalOwnershipTransferred) {
      throw const MobileKeystonePcztSigningAborted();
    }
    final pcztFuture = texPczts == null
        ? rust_sync.createPcztFromProposal(
            dbPath: dbPath,
            lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
            network: endpoint.networkName,
            proposalId: widget.args.proposalId,
            sendFlowId: widget.args.sendFlowId,
          )
        : null;
    if (pcztFuture != null) _proposalConsumption = pcztFuture;
    final pczts = texPczts?.pczts ?? [await pcztFuture!];
    if (!mounted || _cancelRequested || _proposalOwnershipTransferred) {
      throw const MobileKeystonePcztSigningAborted();
    }
    final payloads = <MobileKeystonePcztSigningPayload>[];
    final batchRequests = <KeystoneBatchSigningRequest?>[];
    final signerPczts = texPczts?.signerPczts;
    for (var index = 0; index < pczts.length; index++) {
      final pczt = pczts[index];
      final KeystoneBatchSigningRequest? batchRequest;
      final List<String> urParts;
      if (widget.args.usesTexFlow) {
        batchRequest = null;
        urParts = await rust_keystone.encodePcztUrParts(
          pcztBytes: signerPczts![index],
          maxFragmentLen: BigInt.from(keystoneQrFragmentLength),
        );
      } else {
        batchRequest = await buildKeystoneBatchSigningRequest(
          requestId:
              'vizor-send-${widget.args.sendFlowId}-transaction-${index + 1}',
          pczts: [
            KeystoneBatchPcztSource(
              id: 'send-transaction-${index + 1}',
              pcztBytes: pczt,
            ),
          ],
        );
        urParts = batchRequest.urParts;
      }
      payloads.add(
        MobileKeystonePcztSigningPayload(
          urParts: urParts,
          pcztWithProofs: rust_sync.addProofsToPczt(
            pcztBytes: pczt,
            spendParamsPath: widget.args.needsSaplingParams
                ? saplingParams.spendPath
                : null,
            outputParamsPath: widget.args.needsSaplingParams
                ? saplingParams.outputPath
                : null,
          ),
        ),
      );
      batchRequests.add(batchRequest);
    }
    _payloads = payloads;
    _batchRequests = batchRequests;
    return payloads[_rounds.index];
  }

  Future<Uint8List> _decodeKeystoneResponse(List<int> cbor) async {
    final batchRequest = _batchRequests?[_rounds.index];
    if (batchRequest == null) {
      final reply = Uint8List.fromList(
        await rust_keystone.decodePcztFromCbor(cbor: cbor),
      );
      if (_rounds.quantumSafe) {
        try {
          await rust_sync.bonsaiKeystoneCheckReply(
            proposalId: widget.args.proposalId,
            sendFlowId: widget.args.sendFlowId,
            reply: reply,
          );
        } catch (error) {
          throw KeystoneReplyMismatch(error);
        }
      }
      return reply;
    }
    final signatureBlobs = await batchRequest.decodeResponse(cbor);
    if (signatureBlobs.length != 1) {
      throw StateError('Keystone returned an invalid send signature count.');
    }
    return Uint8List.fromList(signatureBlobs.single);
  }

  Future<bool> _confirmSaplingParamsDownload(BuildContext context) async {
    final confirmed = await showAppMobileSheet<bool>(
      context: context,
      isDismissible: false,
      builder: (_) => const MobileSaplingParamsSheet(),
    );
    return confirmed == true;
  }

  Future<void> _handleSignedPczt(
    BuildContext context,
    WidgetRef ref,
    List<int> pcztWithProofs,
    Uint8List signedPczt,
  ) async {
    if (_cancelRequested || _proposalOwnershipTransferred) return;
    if (!_rounds.add(pcztWithProofs, signedPczt)) {
      if (mounted) setState(() {});
      return;
    }
    // The status route now owns the retained proposal lock and decides whether
    // to release it or keep it through an ambiguous broadcast result.
    _proposalOwnershipTransferred = true;
    context.pop(_rounds.result());
  }

  String _friendlyError(Object error) {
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
    return context.l10n.sendKeystonePrepareFailedGoBack;
  }
}
