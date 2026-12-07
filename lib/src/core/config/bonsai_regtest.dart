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

/// NU8 and Bonsai height of a private fork of public Testnet. Public Testnet
/// has no NU8, so this stays unset for ordinary Testnet builds.
const kTestnetBonsaiActivationHeight = int.fromEnvironment(
  'ZCASH_TESTNET_BONSAI_ACTIVATION_HEIGHT',
  defaultValue: -1,
);

bool get bonsaiRegtestConfigured =>
    kZcashDefaultNetworkName == 'regtest' &&
    kBonsaiNu71Height > 0 &&
    kBonsaiActivationHeight >= kBonsaiNu71Height;

bool get bonsaiTestnetConfigured =>
    kZcashDefaultNetworkName == 'test' && kTestnetBonsaiActivationHeight > 0;

/// Whether this build activates Bonsai payments on its default network.
bool get bonsaiConfigured => bonsaiRegtestConfigured || bonsaiTestnetConfigured;

/// Observable presentation gate, overridden only by deterministic UI fixtures.
final bonsaiConfiguredProvider = Provider<bool>((_) => bonsaiConfigured);
