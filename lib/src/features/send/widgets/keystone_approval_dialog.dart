import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/navigation/external_action_guard_hold.dart';
import '../../../core/storage/wallet_paths.dart';
import '../../../providers/rpc_endpoint_failover_provider.dart';
import '../../../rust/api/keystone.dart' as rust_keystone;
import '../../../rust/api/sync.dart' as rust_sync;
import '../../keystone/services/keystone_qr_config.dart';
import '../../airgapped_signing/widgets/airgapped_signing_modal.dart';
import '../screens/keystone_send_scan_screen.dart';
import '../services/send_flow.dart';

/// Asks the account's Keystone to approve the reserved transaction [args],
/// whose request Rust builds. Returns what [runSendBroadcast] finishes it with,
/// or null if the user cancels. The caller then releases the reservation.
Future<KeystoneBroadcastArgs?> approveWithKeystone(
  WidgetRef ref,
  SendReviewArgs args,
) async {
  if (kAppFormFactor == AppFormFactor.mobile) {
    return ref.context.push<KeystoneBroadcastArgs>(
      '/send/keystone-sign',
      extra: args,
    );
  }
  final endpoint = await ref
      .read(rpcEndpointFailoverProvider.notifier)
      .ensureReady();
  final Uint8List? request;
  try {
    request = await prepareKeystoneSignRequest(
      ref,
      proposalId: args.proposalId,
      sendFlowId: args.sendFlowId,
      accountUuid: args.proposalAccountUuid,
      dbPath: await getWalletDbPath(),
      lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
    );
  } on PublicRecoveryCancelled {
    return null;
  }
  if (request == null) throw StateError('Nothing for the Keystone to approve');
  final urParts = await rust_keystone.encodePcztUrParts(
    pcztBytes: request,
    maxFragmentLen: BigInt.from(keystoneQrFragmentLength),
  );
  if (!ref.context.mounted) return null;
  final reply = await showDialog<List<int>>(
    context: ref.context,
    barrierDismissible: false,
    builder: (_) => KeystoneApprovalDialog(
      urParts: urParts,
      check: (reply) => rust_sync.bonsaiKeystoneCheckReply(
        proposalId: args.proposalId,
        sendFlowId: args.sendFlowId,
        reply: reply,
      ),
    ),
  );
  return reply == null
      ? null
      : KeystoneBroadcastArgs(
          reviewArgs: args,
          quantumSafe: true,
          pcztWithProofs: const [],
          pcztWithSignatures: [reply],
        );
}

/// Shows a request on desktop, and pops with the Keystone's scanned reply that
/// passes [check], or null if the user cancels.
class KeystoneApprovalDialog extends StatelessWidget {
  const KeystoneApprovalDialog({
    required this.urParts,
    required this.check,
    super.key,
  });

  final List<String> urParts;
  final Future<void> Function(Uint8List reply) check;

  Future<void> _scan(BuildContext context) async {
    final reply = await context.push<List<int>>(
      '/send/keystone/scan',
      extra: KeystoneSendScanArgs(check: check),
    );
    if (reply != null && context.mounted) Navigator.of(context).pop(reply);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return ExternalActionGuardHold(
      child: Material(
        type: MaterialType.transparency,
        child: Center(
          child: AirgappedSigningModal(
            phase: AirgappedSigningModalPhase.ready,
            urParts: urParts,
            error: null,
            title: l10n.commonConfirmWithKeystone,
            subtitle: l10n.commonScanWithYourKeystone,
            instruction: l10n.commonKeystoneAfterScan,
            primaryLabel: l10n.commonGetSignature,
            onPrimary: () => unawaited(_scan(context)),
            secondaryLabel: l10n.commonCancel,
            onSecondary: () => Navigator.of(context).pop(),
          ),
        ),
      ),
    );
  }
}
