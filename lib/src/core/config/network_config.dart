enum ZcashNetwork {
  mainnet,
  testnet,
  regtest;

  String get name => switch (this) {
    mainnet => 'main',
    testnet => 'test',
    regtest => 'regtest',
  };

  int get coinType => switch (this) {
    mainnet => 133,
    testnet => 1,
    regtest => 1,
  };

  String get tAddrPrefix => switch (this) {
    mainnet => 't1',
    testnet => 'tm',
    regtest => 'tm',
  };

  String get saplingPrefix => switch (this) {
    mainnet => 'zs',
    testnet => 'ztestsapling',
    regtest => 'zregtestsapling',
  };

  String get uaPrefix => switch (this) {
    mainnet => 'u1',
    testnet => 'utest1',
    regtest => 'uregtest1',
  };

  String get texPrefix => switch (this) {
    mainnet => 'tex1',
    testnet => 'textest1',
    regtest => 'texregtest1',
  };

  int get defaultPort => switch (this) {
    mainnet => 9067,
    testnet => 18232,
    regtest => 9067,
  };

  String get lightwalletdHost => switch (this) {
    mainnet => 'us.zec.stardust.rest',
    testnet =>
      kZcashNu9Devnet ? 'nu9-devnet.valargroup.dev' : 'testnet.fastz.cash',
    regtest => '127.0.0.1',
  };

  int get lightwalletdPort => switch (this) {
    mainnet => 443,
    testnet => 443,
    regtest => 9067,
  };

  String get currencyTicker => switch (this) {
    mainnet => 'ZEC', // l10n-ignore: currency ticker
    testnet => 'TAZ', // l10n-ignore: currency ticker
    regtest => 'TAZ', // l10n-ignore: currency ticker
  };

  String get lightwalletdUrl => switch (this) {
    regtest => 'http://$lightwalletdHost:$lightwalletdPort',
    _ => 'https://$lightwalletdHost:$lightwalletdPort',
  };

  int get saplingActivationHeight => switch (this) {
    mainnet => 419200,
    testnet => 280000,
    regtest => 1,
  };
}

const kZcashDefaultNetworkEnvKey = 'ZCASH_DEFAULT_NETWORK';
const kZcashDefaultNetworkRaw = String.fromEnvironment(
  kZcashDefaultNetworkEnvKey,
  defaultValue: 'main',
);

const kZcashRegtestIronwoodActivationHeightEnvKey =
    'ZCASH_REGTEST_IRONWOOD_ACTIVATION_HEIGHT';
const kZcashRegtestIronwoodActivationHeight = int.fromEnvironment(
  kZcashRegtestIronwoodActivationHeightEnvKey,
  defaultValue: 0xFFFFFFFF,
);

const kZcashRegtestNu7ActivationHeightEnvKey =
    'ZCASH_REGTEST_NU7_ACTIVATION_HEIGHT';
const kZcashRegtestNu7ActivationHeight = int.fromEnvironment(
  kZcashRegtestNu7ActivationHeightEnvKey,
  defaultValue: 0xFFFFFFFF,
);

const kZcashRegtestNu8ActivationHeight = int.fromEnvironment(
  'ZCASH_REGTEST_NU8_ACTIVATION_HEIGHT',
);
const kZcashRegtestNu9ActivationHeight = int.fromEnvironment(
  'ZCASH_REGTEST_NU9_ACTIVATION_HEIGHT',
);

/// The NU9 height of a private fork of public Testnet, which has none. Setting it on a Testnet
/// build points the app at that fork and keeps its wallets apart from Testnet's.
const kZcashTestnetNu9ActivationHeight = int.fromEnvironment(
  'ZCASH_TESTNET_NU9_ACTIVATION_HEIGHT',
);
const kZcashNu9Devnet =
    kZcashDefaultNetworkRaw == 'test' && kZcashTestnetNu9ActivationHeight > 0;

/// The private lookup server that an NU9 test network build uses. That network has no signed
/// server list.
const kZcashNu9DevnetPirServer =
    'https://recovery-pir-devnet.valargroup.dev'; // l10n-ignore: test network server URL

/// Whether a wallet on [network] is on that fork, which has PQ payments. An
/// empty name stands for the build's own network.
bool isNu9Devnet(String network, {bool nu9Devnet = kZcashNu9Devnet}) =>
    nu9Devnet && (network.isEmpty || network == 'test');

const kZcashFastTestnetMigrationEnvKey = 'ZCASH_FAST_TESTNET_MIGRATION';
const kZcashFastTestnetMigration = bool.fromEnvironment(
  kZcashFastTestnetMigrationEnvKey,
  defaultValue: false,
);

final String kZcashDefaultNetworkName = normalizeZcashNetworkName(
  kZcashDefaultNetworkRaw,
);

final String kZcashDefaultCurrencyTicker = zcashNetworkFromName(
  kZcashDefaultNetworkName,
).currencyTicker;

String normalizeZcashNetworkName(String networkName) {
  return switch (networkName.trim()) {
    'test' => 'test',
    'regtest' => 'regtest',
    _ => 'main',
  };
}

String resolveStoredOrDefaultZcashNetworkName(String? storedNetworkName) {
  final stored = storedNetworkName?.trim();
  if (stored == null || stored.isEmpty) return kZcashDefaultNetworkName;
  return normalizeZcashNetworkName(stored);
}

ZcashNetwork zcashNetworkFromName(String networkName) {
  return switch (normalizeZcashNetworkName(networkName)) {
    'test' => ZcashNetwork.testnet,
    'regtest' => ZcashNetwork.regtest,
    _ => ZcashNetwork.mainnet,
  };
}

String secureStoreServiceForNetwork(String networkName) {
  final network = normalizeZcashNetworkName(networkName);
  // The macOS signer reads the same names in `rust/src/wallet/secret_store.rs`.
  if (kZcashNu9Devnet && network == 'test') {
    return 'com.keplr.vizor.nu9.secure_store';
  }
  return network == 'main'
      ? 'com.keplr.vizor.secure_store'
      : 'com.keplr.vizor.$network.secure_store';
}

/// Public Zcash networks supported by the Vault account exchange.
bool supportsVaultWalletNetwork(String network) =>
    network == 'main' || network == 'test';
