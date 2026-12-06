import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'network_config.dart' show kZcashDefaultNetworkName;

const kBonsaiActivationHeight = int.fromEnvironment(
  'ZCASH_REGTEST_BONSAI_ACTIVATION_HEIGHT',
  defaultValue: -1,
);
bool get bonsaiRegtestConfigured =>
    kZcashDefaultNetworkName == 'regtest' && kBonsaiActivationHeight > 0;

/// Observable presentation gate, overridden only by deterministic UI fixtures.
final bonsaiRegtestConfiguredProvider = Provider<bool>(
  (_) => bonsaiRegtestConfigured,
);
