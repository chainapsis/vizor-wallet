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

/// Optional NU8 and Bonsai height override for a private fork of public Testnet.
/// Ordinary Testnet builds leave it unset and use the Rust SDK's NU8 schedule.
const kTestnetBonsaiActivationHeight = int.fromEnvironment(
  'ZCASH_TESTNET_BONSAI_ACTIVATION_HEIGHT',
  defaultValue: -1,
);

bool get bonsaiRegtestConfigured =>
    kZcashDefaultNetworkName == 'regtest' &&
    kBonsaiNu71Height > 0 &&
    kBonsaiActivationHeight >= kBonsaiNu71Height;

bool get bonsaiTestnetConfigured => kZcashDefaultNetworkName == 'test';

/// Whether this build activates Bonsai payments on its default network.
bool get bonsaiConfigured => bonsaiRegtestConfigured || bonsaiTestnetConfigured;

/// Observable presentation gate, overridden only by deterministic UI fixtures.
final bonsaiConfiguredProvider = Provider<bool>((_) => bonsaiConfigured);

/// Reject a mispackaged preview before any wallet storage or network is opened.
void validateBonsaiReleaseConfiguration() {
  if (kVizorReleaseFlavor != 'bonsai') return;
  final uri = Uri.tryParse(kBonsaiReleaseEndpoint);
  final validRegtest =
      bonsaiRegtestConfigured &&
      kZcashRegtestIronwoodActivationHeight == 2 &&
      kZcashRegtestNu7ActivationHeight == 2 &&
      kBonsaiNu71Height == 2 &&
      kBonsaiActivationHeight == 2;
  // The isolated preview still targets a private fork with its own schedule.
  final validTestnet =
      bonsaiTestnetConfigured && kTestnetBonsaiActivationHeight > 0;
  if ((!validRegtest && !validTestnet) ||
      uri == null ||
      !uri.hasAuthority ||
      uri.scheme != 'https') {
    throw StateError('Invalid Bonsai preview network configuration');
  }
}
