import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/account_models.dart';
import '../../providers/signer_capabilities.dart';
import '../../rust/api/sync.dart' as rust_sync;
import '../ledger/ledger_capability.dart'
    show ledgerSupportsBonsaiNetwork, ledgerSupportsUsb, isLedgerMobilePlatform;

/// Whether this build signs Quantum vault payments with a hardware wallet. Only
/// a build of the Rust library with the `bonsai-hardware` feature does (on by
/// default in `rust/Cargo.toml`). Widget tests run without the Rust library,
/// which reads as off.
bool readBonsaiHardwareEnabled() {
  try {
    return rust_sync.bonsaiHardwareEnabled();
  } catch (_) {
    return false;
  }
}

/// [readBonsaiHardwareEnabled] for widgets and providers.
final bonsaiHardwareEnabledProvider = Provider<bool>(
  (_) => readBonsaiHardwareEnabled(),
);

/// Whether [account] can hold Quantum-Safe funds: any software account, and
/// when [bonsaiHardware] is on, a Keystone account or a Ledger account where
/// it connects over USB or Bluetooth.
bool quantumSafeAccountSupported(
  AccountInfo? account,
  bool bonsaiHardware, {
  required String networkName,
}) =>
    account != null &&
    (!account.isHardware ||
        (account.isVaultSigner &&
            SignerCapabilities.of(
              account,
              network: networkName,
            ).allows(SignerCapability.quantumSafeSend)) ||
        (bonsaiHardware &&
            (account.isKeystone ||
                (account.isLedger &&
                    ledgerSupportsBonsaiNetwork(networkName) &&
                    (ledgerSupportsUsb(defaultTargetPlatform) ||
                        isLedgerMobilePlatform(defaultTargetPlatform))))));
