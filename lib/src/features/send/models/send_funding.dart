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

  /// [saplingClosed] is whether NU8 is active: from then on only Sapling notes
  /// can pay a Sapling address, and no send spends those. [privateQueries] is
  /// whether that setting is on, which rules out every post-quantum payment
  /// (`refusePostQuantumPaymentProvider`).
  PaymentRequestCheckIssue? recipientIssue({
    required String addressType,
    required bool vaultUnsupported,
    required bool available,
    required bool saplingClosed,
    required bool privateQueries,
  }) {
    if (this == shielded) {
      return saplingClosed && addressType == 'sapling'
          ? PaymentRequestCheckIssue.saplingClosed
          : null;
    }
    if (!available) return PaymentRequestCheckIssue.postQuantumUnavailable;
    if (this == vault && (vaultUnsupported || addressType == 'sapling')) {
      return PaymentRequestCheckIssue.vaultUnsupported;
    }
    // Last: turning the setting off helps only an otherwise payable recipient.
    return privateQueries
        ? PaymentRequestCheckIssue.postQuantumPrivateQueries
        : null;
  }
}
