import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/account_models.dart';
import '../../rust/api/sync.dart' as rust_sync;

final bonsaiHardwareEnabledProvider = Provider<bool>((_) {
  try {
    return rust_sync.bonsaiHardwareEnabled();
  } catch (_) {
    // Widget previews and tests may have no native library.
    return false;
  }
});

bool quantumSafeAccountSupported(AccountInfo? account, bool enabled) =>
    account != null && (!account.isHardware || (enabled && account.isKeystone));
