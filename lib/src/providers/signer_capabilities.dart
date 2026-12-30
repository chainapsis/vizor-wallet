import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/config/network_config.dart';
import '../core/l10n/l10n.dart';
import 'account_provider.dart';
import 'rpc_endpoint_provider.dart';

/// A feature that needs something from the account's signer.
///
/// Rust `wallet/signer_capability.rs` carries the same table under the same
/// names and is where a refusal is enforced. This one hides entry points and
/// refuses before anything is stored or shown to a device.
enum SignerCapability {
  ordinarySend,
  transparentShielding,
  shieldedToQuantumSafe,
  quantumSafeSend,

  /// Requires signing both the funding transaction and the TEX payment.
  quantumSafeToTex,
  quantumSafeDeposit,
  quantumSafeToOwnShielded,

  /// A Quantum-Safe payment to the account's own transparent address. Rust
  /// tells it from [quantumSafeSend] by ownership when it plans the payment.
  /// Dart cannot see that ownership, so `sendCapabilities` requires both for
  /// any transparent recipient.
  quantumSafeToOwnTransparent,
  donation,
  swapDeposit,
  privateSwap,
  giftCard,
  giftCardBatch,
  voting,
  ironwoodMigrationImmediate,
  ironwoodMigrationPrivate,
  walletLinkExport,

  /// Vault accounts stay at ZIP 32 account zero.
  multipleAccounts,
}

/// Turning a Vault feature on is one line here and one in the Rust table.
const _vault = <SignerCapability>{
  SignerCapability.ordinarySend,
  SignerCapability.transparentShielding,
  SignerCapability.shieldedToQuantumSafe,
  SignerCapability.quantumSafeSend,
  SignerCapability.quantumSafeToTex,
  SignerCapability.quantumSafeDeposit,
  SignerCapability.quantumSafeToOwnShielded,
  SignerCapability.quantumSafeToOwnTransparent,
  SignerCapability.donation,
  SignerCapability.swapDeposit,
  // NU9 HWKS v14 does not cover per-swap one-time keys.
  SignerCapability.giftCard,
  SignerCapability.giftCardBatch,
  SignerCapability.voting,
  SignerCapability.ironwoodMigrationImmediate,
  // SignerCapability.walletLinkExport,
  // SignerCapability.multipleAccounts,
};

/// What one account's signer can do.
///
/// Limits that depend on a request or a connected device (Ledger app versions
/// in `ledger_capability.dart`, signature budgets, the `bonsai-hardware`
/// build) stay with the code that builds the request.
class SignerCapabilities {
  const SignerCapabilities._(this._signer, {required bool usable})
    : _usable = usable;

  factory SignerCapabilities.of(
    AccountInfo account, {
    required String network,
  }) {
    final signer = account.isHardware ? account.hardwareSignerKind : null;
    return SignerCapabilities._(
      signer,
      usable: switch (signer) {
        // The native profile admits ZIP 32 account zero on mainnet and
        // testnet. Native preparation checks the account and the PCZT again.
        HardwareSignerKind.vault =>
          account.zip32AccountIndex == 0 && supportsVaultWalletNetwork(network),
        HardwareSignerKind.unavailable => false,
        _ => true,
      },
    );
  }

  final HardwareSignerKind? _signer;
  final bool _usable;

  /// A Vault account this wallet can sign with at all.
  bool get isUsableVault => _usable && _signer == HardwareSignerKind.vault;

  /// Vault can still recover swaps quoted before one-time issuance was disabled.
  bool get canRecoverPrivateSwaps =>
      isUsableVault || allows(SignerCapability.privateSwap);

  /// Software, Keystone and Ledger accounts are not limited by the shape of a
  /// payment; Vault and unknown signers are.
  bool get limitsPaymentShapes =>
      _signer == HardwareSignerKind.vault ||
      _signer == HardwareSignerKind.unavailable;

  bool allows(SignerCapability capability) {
    if (!_usable) {
      return false;
    }
    return switch (_signer) {
      null => true,
      // Keystone and Ledger cannot sign one-time Ironwood spends.
      HardwareSignerKind.keystone => capability != SignerCapability.privateSwap,
      HardwareSignerKind.ledger =>
        capability != SignerCapability.privateSwap &&
            capability != SignerCapability.ironwoodMigrationPrivate,
      HardwareSignerKind.vault => _vault.contains(capability),
      HardwareSignerKind.unavailable => false,
    };
  }

  /// The refusal for a feature this account does not have.
  SignerCapabilityException get refused =>
      SignerCapabilityException(comingToVault: isUsableVault);

  /// Why [capability] is refused, or null when the account has it.
  SignerCapabilityException? refusal(SignerCapability capability) =>
      allows(capability) ? null : refused;
}

class SignerCapabilityException implements Exception {
  const SignerCapabilityException({this.comingToVault = false});

  /// A working Vault account asked for a feature Wallet has not built for it.
  final bool comingToVault;

  String text(AppLocalizations l10n) => comingToVault
      ? l10n.signerComingToVault
      : l10n.vaultThisAccountSSignerIsUnavailable;

  /// Matches the Rust refusals, so one mapping covers both.
  @override
  String toString() => comingToVault
      ? 'This feature is coming to Vizor Vault' // l10n-ignore: diagnostic
      : 'This account’s signer is unavailable.'; // l10n-ignore: diagnostic
}

/// The shared entry check. [account] is null when it could not be resolved.
void requireCapability(
  AccountInfo? account,
  SignerCapability capability, {
  required String network,
}) {
  if (account == null) throw const SignerCapabilityException();
  final refusal = SignerCapabilities.of(
    account,
    network: network,
  ).refusal(capability);
  if (refusal != null) throw refusal;
}

/// Why an account cannot use a feature, for entry points that hold its UUID.
/// Null only when it can. An account that is not listed is refused, as
/// [requireCapability] refuses it, so no entry falls through to another
/// signer's path while the account list is missing or changing.
final signerRefusalProvider =
    Provider.family<SignerCapabilityException?, (String?, SignerCapability)>((
      ref,
      request,
    ) {
      final (accountUuid, capability) = request;
      final account = ref
          .watch(accountProvider)
          .value
          ?.accounts
          .where((account) => account.uuid == accountUuid)
          .firstOrNull;
      if (account == null) return const SignerCapabilityException();
      return SignerCapabilities.of(
        account,
        network: ref.watch(
          rpcEndpointProvider.select((endpoint) => endpoint.networkName),
        ),
      ).refusal(capability);
    });
