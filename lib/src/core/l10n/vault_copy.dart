import '../zcash/network_upgrade_hold.dart';
import 'l10n.dart';

/// Fixed Companion notices. State retains the cause; widgets choose the locale.
enum VaultCopy {
  couldNotFinishThePreviousScanTry,
  couldNotReadThisAccountQRStart,
  couldNotStartTheScannerTryAgain,
  onVizorVaultOpenConnectAWallet,
  scanTheVizorVaultAccountQR,
  scanningStoppedStartANewScan,
  thisQRExceedsTheAccountScanLimit,
  thisWalletNetworkDoesNotSupportVizor,
  updateVizorToReadThisQR,
  useTheSameNetworkInVizorAnd;

  String text(AppLocalizations l10n) => switch (this) {
    couldNotFinishThePreviousScanTry =>
      l10n.vaultCouldNotFinishThePreviousScanTry,
    couldNotReadThisAccountQRStart => l10n.vaultCouldNotReadThisAccountQRStart,
    couldNotStartTheScannerTryAgain =>
      l10n.vaultCouldNotStartTheScannerTryAgain,
    onVizorVaultOpenConnectAWallet => l10n.vaultOnVizorVaultOpenConnectAWallet,
    scanTheVizorVaultAccountQR => l10n.vaultScanTheVizorVaultAccountQR,
    scanningStoppedStartANewScan => l10n.vaultScanningStoppedStartANewScan,
    thisQRExceedsTheAccountScanLimit =>
      l10n.vaultThisQRExceedsTheAccountScanLimit,
    thisWalletNetworkDoesNotSupportVizor =>
      l10n.vaultThisWalletNetworkDoesNotSupportVizor,
    updateVizorToReadThisQR => l10n.vaultUpdateVizorToReadThisQR,
    useTheSameNetworkInVizorAnd => l10n.vaultUseTheSameNetworkInVizorAnd,
  };
}

/// Fixed app copy uses [VaultCopy] instead, so it is never frozen to a locale;
/// the network upgrade hold keeps the copy every other signer shows.
String vaultCopyText(AppLocalizations l10n, Object value) => switch (value) {
  VaultCopy copy => copy.text(l10n),
  NetworkUpgradeHold hold => hold.message(l10n),
  String text => text,
  _ => throw StateError('Unsupported Vault UI message type.'),
};
