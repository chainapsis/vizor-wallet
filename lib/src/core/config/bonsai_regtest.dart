import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'network_config.dart';
import 'app_version_config.dart';
import '../../features/quantum_safe/post_quantum_native.dart'
    show postQuantumBackendAvailable;

const kBonsaiNu71Height = int.fromEnvironment(
  'ZCASH_REGTEST_NU7_1_ACTIVATION_HEIGHT',
  defaultValue: -1,
);
const kBonsaiActivationHeight = int.fromEnvironment(
  'ZCASH_REGTEST_BONSAI_ACTIVATION_HEIGHT',
  defaultValue: -1,
);

/// NU8 and Bonsai height of a private fork of public Testnet. Ordinary Testnet
/// builds leave it unset: they follow Common's Testnet NU8 height and offer no
/// Bonsai payments.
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

/// Internal SDK capability only. UI exposure uses postQuantumActiveProvider.
/// The Regtest and Testnet-fork heights above only move activation; Common's
/// NU8 height turns post-quantum support on everywhere else.
bool get bonsaiConfigured => postQuantumBackendAvailable;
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
  if ((!validRegtest && !bonsaiTestnetConfigured) ||
      uri == null ||
      !uri.hasAuthority ||
      uri.scheme != 'https') {
    throw StateError('Invalid Bonsai preview network configuration');
  }
}
