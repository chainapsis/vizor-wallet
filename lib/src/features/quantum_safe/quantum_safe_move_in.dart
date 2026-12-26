/// Move-in to Quantum-Safe storage (Bonsai Regtest): a payment of all confirmed
/// legacy transparent funds to the account's own Quantum-Safe address. Rust
/// funds a payment to the account's own Quantum-Safe address from legacy
/// transparent coins only, so storage coins are never re-spent into storage.
/// Review, authentication, broadcast and the result reuse the Send flow.
library;

import '../../providers/privacy_mode_provider.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../main.dart' show log;
import '../../core/formatting/zec_amount.dart';
import '../../core/layout/app_form_factor.dart';
import '../../core/l10n/l10n.dart';
import '../../core/storage/wallet_paths.dart';
import '../../providers/receive_address_provider.dart';
import '../../providers/rpc_endpoint_provider.dart';
import '../../providers/sync_provider.dart';
import 'post_quantum_native.dart' as rust_sync;
import 'private_retrieval.dart';
import '../send/screens/mobile/mobile_send_screen.dart'
    show MobileSendReviewDraftArgs;
import '../send/services/send_flow.dart';

export 'quantum_safe_navigation.dart';

/// What a move-in sends: everything movable, to the own Quantum-Safe address.
class QuantumSafeMoveIn {
  const QuantumSafeMoveIn({
    required this.accountUuid,
    required this.address,
    required this.amountZatoshi,
    required this.feeZatoshi,
  });

  final String accountUuid;
  final String address;
  final BigInt amountZatoshi;
  final BigInt feeZatoshi;
}

typedef QuantumSafeMoveInLoader =
    Future<QuantumSafeMoveIn> Function(WidgetRef ref, String accountUuid);

/// Overridden by deterministic UI fixtures and tests.
final quantumSafeMoveInLoaderProvider = Provider<QuantumSafeMoveInLoader>(
  (_) => loadQuantumSafeMoveIn,
);

/// Completes Quantum-Safe discovery, then quotes Max to the own address.
/// Quotes issue no keys and reserve no inputs.
Future<QuantumSafeMoveIn> loadQuantumSafeMoveIn(
  WidgetRef ref,
  String accountUuid,
) async {
  ref.read(refusePostQuantumPaymentProvider)();
  final address = await ref
      .read(receiveAddressServiceProvider)
      .prepareBonsaiReceiveAddress(accountUuid);
  final estimate = await ref
      .read(syncProvider.notifier)
      .runWithAuthoritativeSpendable(
        accountUuid: accountUuid,
        quantumSafe: true,
        operation: () async => rust_sync.estimateSendMax(
          dbPath: await getWalletDbPath(),
          network: ref.read(rpcEndpointProvider).networkName,
          accountUuid: accountUuid,
          toAddress: address,
          fundingPool: 'transparent',
        ),
      );
  return QuantumSafeMoveIn(
    accountUuid: accountUuid,
    address: address,
    amountZatoshi: estimate.amountZatoshi,
    feeZatoshi: estimate.feeZatoshi,
  );
}

/// Opens the Send review for [move]. Mobile's review step owns its proposal;
/// desktop proposes here and releases the proposal if the review never opens.
/// Returns an error to show, or null.
Future<String?> openQuantumSafeMoveInReview(
  BuildContext context,
  WidgetRef ref,
  QuantumSafeMoveIn move,
) async {
  final flowId = newSendFlowId();
  if (kAppFormFactor == AppFormFactor.mobile) {
    await context.push(
      '/send/review',
      extra: MobileSendReviewDraftArgs(
        sendFlowId: flowId,
        recipient: move.address,
        addressType: 'quantum_safe',
        fundingPool: 'transparent',
        amountText: ZecAmount.fromZatoshi(
          move.amountZatoshi,
        ).activityDetail.amountText,
        feeZatoshi: move.feeZatoshi,
        isMaxMode: true,
        flowKind: SendFlowKind.quantumSafeMoveIn,
      ),
    );
    return null;
  }
  final syncNotifier = ref.read(syncProvider.notifier);
  BigInt? proposalId;
  var openedReview = false;
  try {
    final args = await proposeSendTransfer(
      ref: ref,
      accountUuid: move.accountUuid,
      sendFlowId: flowId,
      address: move.address,
      addressType: 'quantum_safe',
      fundingPool: 'transparent',
      amountZatoshi: move.amountZatoshi,
      flowKind: SendFlowKind.quantumSafeMoveIn,
    );
    proposalId = args.proposalId;
    if (!context.mounted) return null;
    ref.read(sendStatusRoutePayloadProvider.notifier).retain(args);
    openedReview = true;
    await context.push(sendReviewRouteLocation(flowId), extra: args);
    return null;
  } catch (error) {
    log('QuantumSafeMoveIn: proposal failed: $error');
    if (!context.mounted) return null;
    return friendlyProposeSendError(
      context.l10n,
      error,
      privacyModeEnabled: ref.read(privacyModeProvider),
    );
  } finally {
    if (proposalId != null && !openedReview) {
      await discardSendProposal(
        proposalId: proposalId,
        sendFlowId: flowId,
        logContext: 'QuantumSafeMoveIn(review not opened)',
        syncNotifier: syncNotifier,
        accountUuid: move.accountUuid,
      );
    }
  }
}
