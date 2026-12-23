import '../../../core/config/network_config.dart';
import '../../../rust/wallet/keystone.dart' show KeystoneAccountInfo;

/// Whether a scanned Keystone QR holds a viewing key for a network other than
/// the wallet's [networkName].
///
/// Importing such a key fails at the end of onboarding, so the scan step stops
/// it there. A key whose prefix names no known network passes: the import
/// reports what is wrong with it.
bool keystoneAccountsUseOtherNetwork(
  List<KeystoneAccountInfo> accounts,
  String networkName,
) {
  final expected = zcashNetworkFromName(networkName);
  return accounts.any((account) {
    final network = _ufvkNetwork(account.ufvk);
    return network != null && network != expected;
  });
}

/// The name Keystone shows for [networkName].
String keystoneNetworkLabel(String networkName) {
  return switch (zcashNetworkFromName(networkName)) {
    ZcashNetwork.mainnet => 'Mainnet', // l10n-ignore: network name
    ZcashNetwork.testnet => 'Testnet', // l10n-ignore: network name
    ZcashNetwork.regtest => 'Regtest', // l10n-ignore: network name
  };
}

// ZIP 316 unified full viewing key prefixes, each with its bech32 separator.
ZcashNetwork? _ufvkNetwork(String ufvk) {
  if (ufvk.startsWith('uview1')) return ZcashNetwork.mainnet;
  if (ufvk.startsWith('uviewtest1')) return ZcashNetwork.testnet;
  if (ufvk.startsWith('uviewregtest1')) return ZcashNetwork.regtest;
  return null;
}
