import '../../rust/api/ledger.dart' as rust_ledger;

/// The Zcash app version Rust checks again before using the device:
/// [readyVersion] from app readiness, or read from the device when readiness
/// has not run.
Future<String> ledgerBonsaiAppVersion(String? readyVersion) async =>
    readyVersion ?? (await rust_ledger.ledgerDeviceApp()).appVersion;
