import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/formatting/zec_amount.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/privacy/privacy_mask.dart';
import '../../../core/storage/wallet_paths.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/untranslated_details.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/privacy_mode_provider.dart';
import '../../../providers/rpc_endpoint_provider.dart';
import '../../../providers/sync_provider.dart';
import '../../../rust/api/sync.dart' as rust_sync;
import '../../send/services/quantum_safe_operation_lifecycle.dart';
import '../../send/services/send_flow.dart';
import '../../send/widgets/send_review_content_view.dart';
import '../../send/widgets/send_review_layout.dart';

/// Review a reserved, fee-adjusted transfer to this account's Ironwood receiver.
/// Every dismissal releases the proposal; broadcast uses the ordinary Send receipt.
class QuantumSafeShieldButton extends ConsumerStatefulWidget {
  const QuantumSafeShieldButton({required this.enabled, super.key});
  final bool enabled;

  @override
  ConsumerState<QuantumSafeShieldButton> createState() =>
      _QuantumSafeShieldButtonState();
}

class _QuantumSafeShieldButtonState
    extends ConsumerState<QuantumSafeShieldButton> {
  bool _busy = false;
  SendReviewArgs? _pendingRelease;

  Future<void> _review() async {
    if (_busy) return;
    final uuid = ref.read(accountProvider).value?.activeAccountUuid;
    if (uuid == null) return;
    final syncNotifier = ref.read(syncProvider.notifier);
    final pendingRelease = _pendingRelease;
    if (pendingRelease != null) {
      setState(() => _busy = true);
      final released = await discardSendProposal(
        proposalId: pendingRelease.proposalId,
        sendFlowId: pendingRelease.sendFlowId,
        logContext: 'QuantumSafeShield(retry release)',
        syncNotifier: syncNotifier,
        accountUuid: pendingRelease.proposalAccountUuid,
      );
      if (released) _pendingRelease = null;
      if (mounted) setState(() => _busy = false);
      return;
    }
    final flow = newSendFlowId();
    SendReviewArgs? args;
    var handedOff = false;
    setState(() => _busy = true);
    try {
      await prepareQuantumSafeSend(ref, uuid);
      if (!mounted ||
          ref.read(accountProvider).value?.activeAccountUuid != uuid) {
        return;
      }
      final proposal = await ref
          .read(quantumSafeOperationLifecycleProvider)
          .run(
            () => syncNotifier.runWithAuthoritativeSpendable(
              accountUuid: uuid,
              operation: () async {
                final path = await getWalletDbPath();
                return rust_sync.proposeQuantumSafeShield(
                  dbPath: path,
                  network: ref.read(rpcEndpointProvider).networkName,
                  accountUuid: uuid,
                  sendFlowId: flow,
                );
              },
            ),
          );
      args = SendReviewArgs(
        proposalId: proposal.proposalId,
        sendFlowId: flow,
        proposalAccountUuid: uuid,
        address: proposal.toAddress,
        addressType: 'unified',
        amountZatoshi: proposal.amountZatoshi,
        feeZatoshi: proposal.feeZatoshi,
        needsSaplingParams: false,
        fundingPool: 'quantum_safe',
      );
      if (!mounted ||
          ref.read(accountProvider).value?.activeAccountUuid != uuid) {
        return;
      }
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => Consumer(
          builder: (context, ref, _) {
            final current =
                ref.watch(accountProvider).value?.activeAccountUuid == uuid;
            final hidden = ref.watch(privacyModeProvider);
            String amount(BigInt value) => hideAmountIfPrivacyMode(
              ZecAmount.fromZatoshi(value).activityDetail.toString(),
              privacyModeEnabled: hidden,
            );
            return AlertDialog(
              title: Text(context.l10n.homeQuantumSafeToShield),
              content: SizedBox(
                width: 420,
                child: SingleChildScrollView(
                  child: SendReviewContentView(
                    amountText: amount(proposal.amountZatoshi),
                    recipient: SendReviewAddressRecipient(
                      address: proposal.toAddress,
                    ),
                    recipientAddressType: 'unified',
                    feeText: amount(proposal.feeZatoshi),
                    fundingSource: context.l10n.poolQuantumSafe,
                    onConfirm: current
                        ? () => Navigator.of(dialogContext).pop(true)
                        : null,
                    onCancel: () => Navigator.of(dialogContext).pop(false),
                  ),
                ),
              ),
            );
          },
        ),
      );
      if (confirmed != true ||
          !mounted ||
          ref.read(accountProvider).value?.activeAccountUuid != uuid) {
        return;
      }
      ref.read(sendStatusRoutePayloadProvider.notifier).retain(args);
      final navigation = context.push(
        sendStatusRouteLocation(flow),
        extra: args,
      );
      handedOff = true;
      await navigation;
    } catch (error) {
      if (mounted) {
        await showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(context.l10n.homeShieldFailedTitle),
            content: UntranslatedDetailsButton(details: error.toString()),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: Text(context.l10n.commonClose),
              ),
            ],
          ),
        );
      }
    } finally {
      final pending = args;
      if (pending != null && !handedOff) {
        final released = await discardSendProposal(
          proposalId: pending.proposalId,
          sendFlowId: flow,
          logContext: 'QuantumSafeShield',
          syncNotifier: syncNotifier,
          accountUuid: uuid,
        );
        if (!released) _pendingRelease = pending;
      }
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AppButton(
    key: const ValueKey('home_quantum_safe_shield'),
    variant: AppButtonVariant.ghost,
    size: AppButtonSize.medium,
    growWithContent: true,
    constrainContent: true,
    onPressed: (widget.enabled || _pendingRelease != null) && !_busy
        ? _review
        : null,
    child: Text(context.l10n.homeQuantumSafeToShield),
  );
}
