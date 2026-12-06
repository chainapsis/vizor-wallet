import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'network_config.dart' show kZcashDefaultNetworkName;

const kBonsaiNu71Height = int.fromEnvironment(
  'ZCASH_REGTEST_NU7_1_ACTIVATION_HEIGHT',
  defaultValue: -1,
);
const kBonsaiActivationHeight = int.fromEnvironment(
  'ZCASH_REGTEST_BONSAI_ACTIVATION_HEIGHT',
  defaultValue: -1,
);
bool get bonsaiRegtestConfigured =>
    kZcashDefaultNetworkName == 'regtest' &&
    kBonsaiNu71Height > 0 &&
    kBonsaiActivationHeight >= kBonsaiNu71Height;

/// Observable presentation gate, overridden only by deterministic UI fixtures.
final bonsaiRegtestConfiguredProvider = Provider<bool>(
  (_) => bonsaiRegtestConfigured,
);

// shortcut: local Bonsai build only — the shared dev droplet's lightwalletd
// reports chain "test" for a Regtest chain; drop once it reports "regtest".
bool chainNameMatches(String reported, String expected) =>
    reported == expected ||
    (bonsaiRegtestConfigured && expected == 'regtest' && reported == 'test');
