import '../../rust/api/sync.dart' as rust_sync;
import '../l10n/l10n.dart';
import 'wallet_error_code.dart';

/// Rust's network upgrade refusals.
enum NetworkUpgradeHold {
  /// Rust refuses new migrations and transactions in the last blocks before a
  /// network upgrade; the same action works again once it activates.
  hold,

  /// Rust refuses to start a migration whose approved schedule was drawn before
  /// the upgrade activated; a newly drawn plan can start.
  scheduleChanged;

  String message(AppLocalizations l10n) => switch (this) {
    NetworkUpgradeHold.hold => l10n.sendPaymentRequestCheckUpgradeHold,
    NetworkUpgradeHold.scheduleChanged =>
      l10n.sendPaymentRequestCheckUpgradeScheduleChanged,
  };
}

/// Classifies Rust's network upgrade refusals; null for any other error.
NetworkUpgradeHold? networkUpgradeHoldKind(Object error) {
  final text = error.toString();
  if (text.contains('this close to the network upgrade')) {
    return NetworkUpgradeHold.hold;
  }
  if (text.contains('drawn before the network upgrade')) {
    return NetworkUpgradeHold.scheduleChanged;
  }
  return null;
}

/// User copy for Rust's network upgrade refusals, or null for other errors.
/// Retrying cannot help a hardware wallet that can't shield after NU9 or whose
/// new keys the wallet lacks, so those refusals are no [NetworkUpgradeHold].
String? networkUpgradeHoldMessage(AppLocalizations l10n, Object error) =>
    switch (walletErrorCode(error)) {
      rust_sync.ApiWalletErrorCode.hardwareShieldingAfterNu9 =>
        l10n.homeShieldErrorHardware,
      rust_sync.ApiWalletErrorCode.keystoneNewKeysMissing =>
        l10n.keystoneNewKeysNeeded,
      _ => networkUpgradeHoldKind(error)?.message(l10n),
    };

/// Recovery instructions for a reviewed Keystone payment before showing a QR.
String? keystoneRequestErrorMessage(AppLocalizations l10n, Object error) =>
    switch (walletErrorCode(error)) {
      rust_sync.ApiWalletErrorCode.retryAfterRecovery => l10n.sendErrorNetwork,
      rust_sync.ApiWalletErrorCode.paymentBranchChanged =>
        l10n.sendLedgerExpiredMessage,
      rust_sync.ApiWalletErrorCode.paymentExpired => l10n.commonSigningExpired,
      _ => networkUpgradeHoldMessage(l10n, error),
    };

/// User copy for the hold before an upgrade.
String networkUpgradeHoldText(AppLocalizations l10n) =>
    NetworkUpgradeHold.hold.message(l10n);

/// User copy for Rust's refusal to pay into Sapling after NU8, or null for
/// other errors. Unlike a hold, retrying cannot help.
String? saplingRecipientClosedMessage(AppLocalizations l10n, Object error) =>
    walletErrorCode(error) ==
        rust_sync.ApiWalletErrorCode.saplingDepositAfterNu8
    ? l10n.sendErrorSaplingRecipientClosed
    : null;

/// Label for an action held until the upgrade activates.
String networkUpgradeHoldActionLabel(AppLocalizations l10n) =>
    l10n.commonPausedForNetworkUpgrade;
