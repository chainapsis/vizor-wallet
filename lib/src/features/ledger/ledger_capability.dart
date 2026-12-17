import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/l10n/l10n.dart' show AppLocalizations;
import '../../providers/rpc_endpoint_provider.dart';
import '../../core/config/network_config.dart';
import '../../rust/wallet/ledger.dart' show LedgerAppSupport;
import '../quantum_safe/quantum_safe_hardware.dart'
    show bonsaiHardwareEnabledProvider;

/// Device-reported name of the Ledger app for Bonsai Testnet and Regtest.
const kLedgerZcashTestAppName =
    'Zcash Test'; // l10n-ignore: device-reported product name

/// What Vizor may ask a connected Ledger Zcash app to do, by app version.
/// Transaction budgets are enforced by Rust `ledger/limits.rs`;
/// see `docs/ledger/limitations.md` for the full support/enforcement map.
///
/// | Version   | New account | Signing | Memo shown as a hash | NU7 branch, Orchard to Ironwood | NU8 branch |
/// |-----------|-------------|---------|----------------------|---------------------------------|------------|
/// | < 3.9.3   | refused     | refused | —                    | —                               | —          |
/// | 3.9.3     | refused     | yes     | refused              | refused                         | refused    |
/// | 3.9.4     | refused     | yes     | yes                  | refused                         | refused    |
/// | 3.10–3.11 | refused     | yes     | yes                  | yes                             | refused    |
/// | >= 3.12.0 | yes         | yes     | yes                  | yes                             | yes        |
///
/// The app shows a memo as text only when every byte is printable ASCII, and
/// as a hash otherwise.
///
/// Signing starts at 3.9.3 because Vizor builds transactions to that app's
/// limits. Ledger Wallet still installs older versions on older firmware.
const kMinimumLedgerZcashAppVersion = '3.9.3';

/// Before this version the app crashed while hashing a memo for display, so
/// Vizor refuses to send such a memo to an older app.
const kLedgerMemoHashAppVersion = '3.9.4';

/// Shown when signing is refused because the connected app predates
/// [kLedgerMemoHashAppVersion]. Keep this identical to
/// `LEDGER_MEMO_HASH_UNSUPPORTED` in `rust/src/wallet/ledger/parse.rs`, which is
/// the error Rust returns and `ledgerFailureGuidance` matches on.
const ledgerMemoHashUnsupportedError =
    'Update the Ledger Zcash app to sign non-English memos'; // l10n-ignore: matches the Rust error; shown via ledgerFailureMsgMemoHashUnsupported

/// Before this version the app rejects the NU7 consensus branch and an Orchard
/// spend into Ironwood, and Ledger Wallet offers it only on each device's
/// latest firmware.
const kLedgerNu7AppVersion = '3.10.0';

/// The app can reproduce the entered unified address from output metadata.
const kLedgerUserAddressAppVersion = '3.11.0';

bool ledgerSupportsUserAddress(String? appVersion) =>
    appVersion != null && _atLeast(appVersion, kLedgerUserAddressAppVersion);

bool ledgerDefersOutputRefusal(String? appVersion) =>
    appVersion != null && _atLeast(appVersion, '3.11.1');

/// Shown when Rust refuses either for an older app. Keep this identical to
/// `LEDGER_APP_UPDATE_REQUIRED` in `rust/src/wallet/ledger/parse.rs`.
const ledgerAppUpdateRequiredError =
    'Update your Ledger and its Zcash app to $kLedgerNu7AppVersion or newer ' // l10n-ignore: matches the Rust error; shown via ledgerFailureMsgAppUpdateRequired
    'in Ledger Wallet.';

/// Before this version the app rejects the NU8 consensus branch.
const kLedgerNu8AppVersion = '3.12.0';

/// Shown when Rust refuses an NU8 transaction for an older app. Keep this
/// identical to `LEDGER_NU8_APP_UPDATE_REQUIRED` in
/// `rust/src/wallet/ledger/parse.rs`.
const ledgerNu8AppUpdateRequiredError =
    'Update your Ledger and its Zcash app to $kLedgerNu8AppVersion or newer ' // l10n-ignore: matches the Rust error; shown via ledgerFailureMsgAppUpdateRequired
    'in Ledger Wallet.';

/// Shown when Rust refuses a transaction that keeps change in Orchard: the app
/// will not sign the zero-valued spend paired with that change. Keep this
/// identical to `LEDGER_ORCHARD_CHANGE_UNSUPPORTED` in
/// `rust/src/wallet/ledger/parse.rs`.
const ledgerOrchardChangeUnsupportedError =
    "Ledger can't sign a transaction that keeps change in Orchard. Migrate " // l10n-ignore: matches the Rust error; shown via ledgerFailureMsgOrchardChange
    'your Orchard balance to Ironwood first.';

/// New accounts must be able to sign on NU8. Existing accounts keep their
/// transaction-specific signing checks.
const kMinimumLedgerZcashAppVersionForNewAccounts = kLedgerNu8AppVersion;

/// Later releases may support Bonsai. Only the device can confirm support.
bool ledgerCanRequestBonsaiKey(String version) {
  final parsed = _parseVersion(version);
  return parsed != null &&
      _compareVersion(parsed, _parseVersion('3.12.0')!) > 0;
}

class LedgerBonsaiUpdateRequired implements Exception {
  const LedgerBonsaiUpdateRequired();
}

/// Ledger's device-review budget, shared by the supported 3.9.3 to 3.10.0 apps.
/// This is independent of the 32-action budget per shielded pool: internal
/// change is excluded, external Orchard and Ironwood outputs are combined.
/// Rust enforces it when preparing a Gift Card batch. See
/// `docs/ledger/limitations.md` for all constraints.
const kLedgerMaxExternalShieldedOutputs = 4;

bool ledgerAppVersionAllowsNewAccounts(String appVersion) =>
    _atLeast(appVersion, kMinimumLedgerZcashAppVersionForNewAccounts);

/// Whether the app at `appVersion` can show a memo as a hash. Callers pass this
/// into the Rust signing entry points, which hold the memo bytes; an unknown
/// version fails closed.
bool ledgerSupportsMemoHash(String? appVersion) =>
    appVersion != null && _atLeast(appVersion, kLedgerMemoHashAppVersion);

bool ledgerSupportsNu7Branch(String? appVersion) =>
    appVersion != null && _atLeast(appVersion, kLedgerNu7AppVersion);

bool ledgerSupportsNu8Branch(String? appVersion) =>
    appVersion != null && _atLeast(appVersion, kLedgerNu8AppVersion);

/// What the Rust signing entry points may send to the app at `appVersion`.
LedgerAppSupport ledgerAppSupport(String? appVersion) {
  final fromNu7App = ledgerSupportsNu7Branch(appVersion);
  return LedgerAppSupport(
    memoHash: ledgerSupportsMemoHash(appVersion),
    nu7Branch: fromNu7App,
    orchardToIronwood: fromNu7App,
    userAddress: ledgerSupportsUserAddress(appVersion),
    nu8Branch: ledgerSupportsNu8Branch(appVersion),
  );
}

bool isLedgerMemoHashUnsupported(Object error) =>
    error.toString().contains(ledgerMemoHashUnsupportedError);

/// The app version that Rust's update refusal names, or null for any other
/// error.
String? ledgerAppUpdateRequiredVersion(Object error) {
  final message = error.toString();
  if (message.contains(ledgerNu8AppUpdateRequiredError)) {
    return kLedgerNu8AppVersion;
  }
  if (message.contains(ledgerAppUpdateRequiredError)) {
    return kLedgerNu7AppVersion;
  }
  return null;
}

bool isLedgerAppUpdateRequired(Object error) =>
    ledgerAppUpdateRequiredVersion(error) != null;

bool isLedgerOrchardChangeUnsupported(Object error) =>
    error.toString().contains(ledgerOrchardChangeUnsupportedError);

enum LedgerBluetoothCapability { supported, unsupported, unknown }

LedgerBluetoothCapability ledgerBluetoothCapabilityForModel(String? model) {
  final normalized = (model ?? '').toLowerCase().replaceAll(
    RegExp('[^a-z0-9]'),
    '',
  );
  if (normalized.isEmpty) return LedgerBluetoothCapability.unknown;
  if (normalized.contains('nanox') ||
      normalized.contains('stax') ||
      normalized.contains('flex') ||
      normalized.contains('nanogen5') ||
      normalized.contains('nanogeneration5') ||
      normalized.contains('apex')) {
    return LedgerBluetoothCapability.supported;
  }
  if (normalized.contains('nanos') || normalized.contains('nanosplus')) {
    return LedgerBluetoothCapability.unsupported;
  }
  return LedgerBluetoothCapability.unknown;
}

LedgerBluetoothCapability ledgerBluetoothTransportCapabilityForModel({
  required String? model,
  required TargetPlatform platform,
}) {
  if (!ledgerSupportsBluetooth(platform)) {
    return LedgerBluetoothCapability.unsupported;
  }
  final hardware = ledgerBluetoothCapabilityForModel(model);
  if (hardware != LedgerBluetoothCapability.supported) return hardware;
  return LedgerBluetoothCapability.supported;
}

String ledgerBluetoothSupportedModels(
  AppLocalizations l10n,
  TargetPlatform platform,
) => l10n.ledgerBluetoothModelsList;

class LedgerCapability {
  const LedgerCapability._({required this.supported, this.reason});

  const LedgerCapability.supported() : this._(supported: true);

  const LedgerCapability.unsupported(String reason)
    : this._(supported: false, reason: reason);

  final bool supported;
  final String? reason;

  void requireSupported() {
    if (!supported) {
      throw UnsupportedError(
        reason ??
            'Ledger is not supported in this build.', // l10n-ignore: exception text
      );
    }
  }
}

/// Ledger Bonsai uses the Zcash Test app and coin type 1.
bool ledgerSupportsBonsaiNetwork(String networkName) =>
    switch (zcashNetworkFromName(networkName)) {
      ZcashNetwork.regtest || ZcashNetwork.testnet => true,
      ZcashNetwork.mainnet => false,
    };

/// What this build lets a Ledger do on [networkName]. Mainnet only, except that
/// a build with hardware vault signing ([bonsaiHardware]) also supports USB or Bluetooth
/// on Regtest, and on Testnet when it serves a Bonsai Testnet
/// ([bonsaiTestnet]), through the testnet build of the Zcash app.
LedgerCapability ledgerStaticCapability({
  required TargetPlatform platform,
  required String networkName,
  bool bonsaiTestnet = false,
  bool bonsaiHardware = false,
}) {
  if (!ledgerSupportsUsb(platform) && !isLedgerMobilePlatform(platform)) {
    return const LedgerCapability.unsupported(
      'Ledger is supported on Vizor for macOS, Windows, Linux, iOS, and Android.', // l10n-ignore: exception text
    );
  }
  final network = zcashNetworkFromName(networkName);
  final bonsaiPairs =
      bonsaiHardware &&
      (ledgerSupportsUsb(platform) || isLedgerMobilePlatform(platform)) &&
      (network == ZcashNetwork.regtest ||
          (bonsaiTestnet && network == ZcashNetwork.testnet));
  if (network != ZcashNetwork.mainnet && !bonsaiPairs) {
    return const LedgerCapability.unsupported(
      'Ledger is currently supported only for Zcash mainnet.', // l10n-ignore: exception text
    );
  }
  return const LedgerCapability.supported();
}

bool ledgerSupportsUsb(TargetPlatform platform) =>
    platform == TargetPlatform.macOS ||
    platform == TargetPlatform.windows ||
    platform == TargetPlatform.linux;

bool ledgerSupportsBluetooth(TargetPlatform platform) =>
    platform == TargetPlatform.macOS || isLedgerMobilePlatform(platform);

bool isLedgerMobilePlatform(TargetPlatform platform) =>
    platform == TargetPlatform.iOS || platform == TargetPlatform.android;

void requireSupportedLedgerAppVersion(String version) {
  if (!_atLeast(version, kMinimumLedgerZcashAppVersion)) {
    throw UnsupportedError(
      'Update the Ledger Zcash app to version ' // l10n-ignore: exception text
      '$kMinimumLedgerZcashAppVersion or newer.',
    );
  }
}

final ledgerTargetPlatformProvider = Provider<TargetPlatform>(
  (_) => defaultTargetPlatform,
);

final ledgerStaticCapabilityProvider = Provider<LedgerCapability>((ref) {
  final platform = ref.watch(ledgerTargetPlatformProvider);
  final networkName = ref.watch(
    rpcEndpointProvider.select((endpoint) => endpoint.networkName),
  );
  return ledgerStaticCapability(
    platform: platform,
    networkName: networkName,
    bonsaiTestnet: networkName == 'test',
    bonsaiHardware: ref.watch(bonsaiHardwareEnabledProvider),
  );
});

/// The number the app at `appVersion` shows for `accountIndex` when sharing a
/// viewing key: 3.10.0 numbers accounts from 1. Null for an unknown version.
int? ledgerDeviceAccountNumber(int accountIndex, String? appVersion) {
  final version = appVersion == null ? null : _parseVersion(appVersion);
  if (version == null) return null;
  final fromOne =
      _compareVersion(version, _parseVersion(kLedgerNu7AppVersion)!) >= 0;
  return fromOne ? accountIndex + 1 : accountIndex;
}

bool _atLeast(String version, String minimum) {
  final parsed = _parseVersion(version);
  return parsed != null &&
      _compareVersion(parsed, _parseVersion(minimum)!) >= 0;
}

({int major, int minor, int patch})? _parseVersion(String value) {
  final match = RegExp(r'^(\d+)\.(\d+)\.(\d+)$').firstMatch(value.trim());
  if (match == null) return null;
  return (
    major: int.parse(match.group(1)!),
    minor: int.parse(match.group(2)!),
    patch: int.parse(match.group(3)!),
  );
}

int _compareVersion(
  ({int major, int minor, int patch}) left,
  ({int major, int minor, int patch}) right,
) {
  final major = left.major.compareTo(right.major);
  if (major != 0) return major;
  final minor = left.minor.compareTo(right.minor);
  if (minor != 0) return minor;
  return left.patch.compareTo(right.patch);
}
