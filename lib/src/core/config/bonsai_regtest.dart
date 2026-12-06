import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'network_config.dart';
import 'app_version_config.dart';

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

/// Reject a mispackaged preview before any wallet storage or network is opened.
void validateBonsaiReleaseConfiguration() {
  if (kVizorReleaseFlavor != 'bonsai') return;
  final uri = Uri.tryParse(kBonsaiReleaseEndpoint);
  if (!bonsaiRegtestConfigured ||
      kZcashRegtestIronwoodActivationHeight != 2 ||
      kZcashRegtestNu7ActivationHeight != 2 ||
      kBonsaiNu71Height != 2 ||
      kBonsaiActivationHeight != 2 ||
      uri == null ||
      !uri.hasAuthority ||
      !const {'http', 'https'}.contains(uri.scheme)) {
    throw StateError('Invalid Bonsai preview network configuration');
  }
}
