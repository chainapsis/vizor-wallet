import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/formatting/zec_amount.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/privacy/privacy_mask.dart';
import '../../../core/storage/wallet_paths.dart';
import '../../../core/theme/app_theme.dart';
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
import '../../quantum_safe/quantum_safe_navigation.dart';

/// Same-account conversions between the exclusive pools (Bonsai Regtest),
/// reviewed in a dialog; broadcast uses the ordinary Send receipt.
String quantumSafeConversionLabel(BuildContext context, String source) =>
    switch (source) {
      'ironwood' => context.l10n.homeShieldedToQuantumSafe,
      'transparent' => context.l10n.homeTransparentToQuantumSafe,
      _ => context.l10n.homeQuantumSafeToShielded,
    };

/// Releases a proposal an earlier [reviewQuantumSafeConversion] kept.
Future<bool> retryQuantumSafeConversionRelease(
  WidgetRef ref,
  SendReviewArgs pending,
) => discardSendProposal(
  proposalId: pending.proposalId,
  sendFlowId: pending.sendFlowId,
  logContext: 'QuantumSafeConversion(retry release)',
  syncNotifier: ref.read(syncProvider.notifier),
  accountUuid: pending.proposalAccountUuid,
);

/// Proposes moving everything in [source] (`ironwood`, `transparent` or
/// `quantum_safe`) to this account's other pool, after Quantum-Safe
/// discovery. The caller owns releasing the returned proposal.
Future<SendReviewArgs> proposeQuantumSafeConversionArgs(
  WidgetRef ref,
  String uuid,
  String source,
  String flow,
) async {
  await prepareQuantumSafeSend(ref, uuid);
  final syncNotifier = ref.read(syncProvider.notifier);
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
  return SendReviewArgs(
    proposalId: proposal.proposalId,
    sendFlowId: flow,
    proposalAccountUuid: uuid,
    address: proposal.toAddress,
    addressType: source == 'quantum_safe' ? 'unified' : 'quantum_safe',
    amountZatoshi: proposal.amountZatoshi,
    feeZatoshi: proposal.feeZatoshi,
    needsSaplingParams: false,
    fundingPool: source,
    flowKind: SendFlowKind.quantumSafeMoveIn,
  );
}

/// Reviews a fee-adjusted conversion of everything in [source]
/// (`ironwood`, `transparent` or `quantum_safe`) and hands a confirmed one to
/// the Send status route. Returns a proposal that could not be released, for
/// the caller to retry with [retryQuantumSafeConversionRelease].
Future<SendReviewArgs?> reviewQuantumSafeConversion(
  BuildContext context,
  WidgetRef ref,
  String source,
) async {
  final uuid = ref.read(accountProvider).value?.activeAccountUuid;
  if (uuid == null) return null;
  final syncNotifier = ref.read(syncProvider.notifier);
  final flow = newSendFlowId();
  SendReviewArgs? args;
  var handedOff = false;
  SendReviewArgs? unreleased;
  // A closure so early returns still run the release in `finally`.
  await () async {
    try {
      args = await proposeQuantumSafeConversionArgs(ref, uuid, source, flow);
      if (!context.mounted ||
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
              title: Text(quantumSafeConversionLabel(context, source)),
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
                        amountText: amount(args!.amountZatoshi),
                        recipient: SendReviewAddressRecipient(
                          address: args!.address,
                        ),
                        recipientAddressType: source == 'quantum_safe'
                            ? 'unified'
                            : 'quantum_safe',
                        feeText: amount(args!.feeZatoshi),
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
          !context.mounted ||
          ref.read(accountProvider).value?.activeAccountUuid != uuid) {
        return;
      }
      ref.read(sendStatusRoutePayloadProvider.notifier).retain(args!);
      final router = GoRouter.of(context);
      if (kAppFormFactor == AppFormFactor.mobile) {
        returnToQuantumSafeStorage(context);
      }
      final navigation = router.push<void>(
        sendStatusRouteLocation(flow),
        extra: args,
      );
      handedOff = true;
      // The status route owns signing/broadcast from here. A go(Home) return
      // need not pop this route's future, so it must not retain the Home lock.
      unawaited(navigation);
    } catch (error) {
      if (context.mounted) {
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
        if (!released) unreleased = pending;
      }
    }
  }();
  return unreleased;
}
