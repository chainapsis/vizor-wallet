import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/account_models.dart';
import '../../rust/api/sync.dart' as rust_sync;

/// Whether this build signs Quantum vault payments with a hardware wallet. Only
/// a build of the Rust library with the `bonsai-hardware` feature does
/// (`VIZOR_BONSAI_HARDWARE=1`; see `docs/bonsai-regtest.md`). Widget tests run
/// without the Rust library, which reads as off.
final bonsaiHardwareEnabledProvider = Provider<bool>((_) {
  try {
    return rust_sync.bonsaiHardwareEnabled();
  } catch (_) {
    return false;
  }
});

/// Whether [account] can hold Quantum-Safe funds: any software account, and a
/// Keystone account when [bonsaiHardware] is on.
bool quantumSafeAccountSupported(AccountInfo? account, bool bonsaiHardware) =>
    account != null &&
    (!account.isHardware || (bonsaiHardware && account.isKeystone));
