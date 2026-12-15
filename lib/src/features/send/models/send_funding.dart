import '../../../core/zcash/send_funding.dart';
import 'payment_request_check_issue.dart';

/// Only the wallet's entry point decides which balance can fund a Send.
/// PQ recipients require the Ironwood subset of the ordinary shielded balance.
enum SendFunding {
  shielded(kShieldedOnlyFundingPool),
  ironwood('ironwood'),
  vault('quantum_safe_only');

  const SendFunding(this.pool);
  final String pool;

  static SendFunding resolve({
    required bool fromVault,
    required String addressType,
  }) => fromVault
      ? vault
      : addressType == 'quantum_safe'
      ? ironwood
      : shielded;

  PaymentRequestCheckIssue? recipientIssue({
    required String addressType,
    required bool vaultUnsupported,
    required bool available,
  }) {
    if (this == shielded) return null;
    if (!available) return PaymentRequestCheckIssue.postQuantumUnavailable;
    if (this == vault) {
      if (addressType == 'tex') return PaymentRequestCheckIssue.vaultTex;
      if (vaultUnsupported || addressType == 'sapling') {
        return PaymentRequestCheckIssue.vaultUnsupported;
      }
    }
    return null;
  }
}
