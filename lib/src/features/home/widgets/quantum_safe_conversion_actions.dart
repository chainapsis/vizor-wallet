import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/formatting/zec_amount.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/privacy/privacy_mask.dart';
import '../../../core/storage/wallet_paths.dart';
import '../../../core/theme/app_theme.dart';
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

/// Review a fee-adjusted conversion between this account's exclusive pools.
/// Every dismissal releases the proposal; broadcast uses the ordinary Send receipt.
class QuantumSafeConversionActions extends ConsumerStatefulWidget {
  const QuantumSafeConversionActions({
    required this.quantumSafeEnabled,
    required this.ironwoodEnabled,
    required this.transparentEnabled,
    super.key,
  });
  final bool quantumSafeEnabled;
  final bool ironwoodEnabled;
  final bool transparentEnabled;

  @override
  ConsumerState<QuantumSafeConversionActions> createState() =>
      _QuantumSafeConversionActionsState();
}

class _QuantumSafeConversionActionsState
    extends ConsumerState<QuantumSafeConversionActions> {
  bool _busy = false;
  SendReviewArgs? _pendingRelease;

  Future<void> _review(String source) async {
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
        logContext: 'QuantumSafeConversion(retry release)',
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
                return rust_sync.proposeQuantumSafeConversion(
                  sourcePool: source,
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
        addressType: source == 'quantum_safe' ? 'unified' : 'quantum_safe',
        amountZatoshi: proposal.amountZatoshi,
        feeZatoshi: proposal.feeZatoshi,
        needsSaplingParams: false,
        fundingPool: source,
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
              title: Text(_label(context, source)),
              content: SizedBox(
                width: 420,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (source != 'quantum_safe') ...[
                        Text(
                          context.l10n.homeQuantumSafePublic,
                          style: AppTypography.bodyMedium,
                        ),
                        const SizedBox(height: AppSpacing.s),
                      ],
                      SendReviewContentView(
                        amountText: amount(proposal.amountZatoshi),
                        recipient: SendReviewAddressRecipient(
                          address: proposal.toAddress,
                        ),
                        recipientAddressType: source == 'quantum_safe'
                            ? 'unified'
                            : 'quantum_safe',
                        feeText: amount(proposal.feeZatoshi),
                        fundingSource: switch (source) {
                          'ironwood' => context.l10n.poolShielded,
                          'transparent' => context.l10n.poolTransparent,
                          _ => context.l10n.poolQuantumSafe,
                        },
                        onConfirm: current
                            ? () => Navigator.of(dialogContext).pop(true)
                            : null,
                        onCancel: () => Navigator.of(dialogContext).pop(false),
                      ),
                    ],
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
      final navigation = context.push<void>(
        sendStatusRouteLocation(flow),
        extra: args,
      );
      handedOff = true;
      // The status route owns signing/broadcast from here. A go(Home) return
      // need not pop this route's future, so it must not retain the Home lock.
      unawaited(navigation);
    } catch (error) {
      if (mounted) {
        await showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(context.l10n.homeQuantumSafeConversionFailed),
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
          logContext: 'QuantumSafeConversion',
          syncNotifier: syncNotifier,
          accountUuid: uuid,
        );
        if (!released) _pendingRelease = pending;
      }
      if (mounted) setState(() => _busy = false);
    }
  }

  String _label(BuildContext context, String source) => switch (source) {
    'ironwood' => context.l10n.homeShieldedToQuantumSafe,
    'transparent' => context.l10n.homeTransparentToQuantumSafe,
    _ => context.l10n.homeQuantumSafeToShielded,
  };

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      for (final (source, enabled, key) in [
        ('quantum_safe', widget.quantumSafeEnabled, 'home_quantum_safe_shield'),
        ('ironwood', widget.ironwoodEnabled, 'home_shielded_to_quantum_safe'),
        (
          'transparent',
          widget.transparentEnabled,
          'home_transparent_to_quantum_safe',
        ),
      ]) ...[
        AppButton(
          key: ValueKey(key),
          variant: AppButtonVariant.ghost,
          size: AppButtonSize.medium,
          growWithContent: true,
          constrainContent: true,
          onPressed:
              !_busy &&
                  (_pendingRelease != null
                      ? _pendingRelease!.fundingPool == source
                      : enabled)
              ? () => _review(source)
              : null,
          child: Text(_label(context, source)),
        ),
        if (source != 'transparent') const SizedBox(height: AppSpacing.xxs),
      ],
    ],
  );
}
