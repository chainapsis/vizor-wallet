import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/account_models.dart';
import '../../rust/api/ledger.dart' as rust_ledger;

/// Whether this build signs Quantum-Safe (Bonsai) payments with a Ledger. Only
/// a desktop build of the Rust library with `ledger-bonsai` does; see
/// `docs/ledger/bonsai.md`. Widget tests run without the Rust library, which
/// reads as off.
final ledgerBonsaiEnabledProvider = Provider<bool>((_) {
  try {
    return rust_ledger.ledgerBonsaiEnabled();
  } catch (_) {
    return false;
  }
});

/// Whether [account] can hold Quantum-Safe funds: any software account, and a
/// Ledger account when [ledgerBonsai] is on. Keystone accounts never can.
bool quantumSafeAccountSupported(AccountInfo? account, bool ledgerBonsai) =>
    account != null &&
    (!account.isHardware || (ledgerBonsai && account.isLedger));

/// The Zcash app version Rust checks again before using the device:
/// [readyVersion] from app readiness, or read from the device when readiness
/// has not run.
Future<String> ledgerBonsaiAppVersion(String? readyVersion) async =>
    readyVersion ?? (await rust_ledger.ledgerDeviceApp()).appVersion;
