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
