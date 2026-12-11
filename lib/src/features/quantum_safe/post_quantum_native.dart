/// UI-side boundary for the deferred Post-quantum SDK integration.
/// Do not edit generated FRB code or silently route an exclusive PQ/legacy
/// funding choice through main's unrestricted selector.
library;

import 'dart:typed_data';
import '../../rust/api/sync.dart' as native;
export '../../rust/api/sync.dart'
    hide proposeSend, estimateFee, estimateSendMax;

const postQuantumBackendAvailable = false;
void ensurePostQuantumBackendAvailable() {
  if (!postQuantumBackendAvailable) _unavailable();
}

Never _unavailable() => throw UnsupportedError(
  'Post-quantum SDK integration is not available in this build.',
);

class QuantumSafeShieldProposal {
  const QuantumSafeShieldProposal({
    required this.proposalId,
    required this.amountZatoshi,
    required this.feeZatoshi,
    required this.toAddress,
  });
  final BigInt proposalId, amountZatoshi, feeZatoshi;
  final String toAddress;
}

extension DeferredPostQuantumBalance on native.WalletBalance {
  BigInt? get quantumSafeTotal => null;
  BigInt? get quantumSafeSpendable => null;
}

Future<String?> getCachedBonsaiReceiveAddress({
  required String dbPath,
  required String network,
  required String accountUuid,
}) async => null;
Future<String?> getBonsaiReceiveAddress({
  required String dbPath,
  required String network,
  required String accountUuid,
  Uint8List? mnemonicBytes,
  String? password,
}) async => _unavailable();
Future<bool> refreshBonsaiAccount({
  required String dbPath,
  required String network,
  required String lightwalletdUrl,
  required String accountUuid,
  Uint8List? mnemonicBytes,
  String? password,
}) async => _unavailable();
Future<QuantumSafeShieldProposal> proposeQuantumSafeConversion({
  required String dbPath,
  required String network,
  required String accountUuid,
  required String sendFlowId,
  required String sourcePool,
}) async => _unavailable();
Future<native.ProposalResult> proposeSend({
  required String dbPath,
  required String network,
  required String accountUuid,
  required String sendFlowId,
  required String toAddress,
  required BigInt amountZatoshi,
  String? memo,
  String? fundingPool,
}) {
  if (fundingPool != null) _unavailable();
  return native.proposeSend(
    dbPath: dbPath,
    network: network,
    accountUuid: accountUuid,
    sendFlowId: sendFlowId,
    toAddress: toAddress,
    amountZatoshi: amountZatoshi,
    memo: memo,
  );
}

Future<BigInt> estimateFee({
  required String dbPath,
  required String network,
  required String accountUuid,
  required String toAddress,
  required BigInt amountZatoshi,
  String? memo,
  String? fundingPool,
}) {
  if (fundingPool != null) _unavailable();
  return native.estimateFee(
    dbPath: dbPath,
    network: network,
    accountUuid: accountUuid,
    toAddress: toAddress,
    amountZatoshi: amountZatoshi,
    memo: memo,
  );
}

Future<native.SendMaxEstimateResult> estimateSendMax({
  required String dbPath,
  required String network,
  required String accountUuid,
  required String toAddress,
  String? memo,
  String? fundingPool,
}) {
  if (fundingPool != null) _unavailable();
  return native.estimateSendMax(
    dbPath: dbPath,
    network: network,
    accountUuid: accountUuid,
    toAddress: toAddress,
    memo: memo,
  );
}
