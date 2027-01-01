import 'network_config.dart';

/// Lets the user choose how PQ payments are found. Without it the wallet always scans.
const kPqDiscoveryEnabled = bool.fromEnvironment('VIZOR_PQ_DISCOVERY');

/// Whether this build offers the choice on [network].
bool supportsPqDiscovery(
  String network, {
  bool enabled = kPqDiscoveryEnabled,
  bool nu9Devnet = kZcashNu9Devnet,
}) => enabled && nu9Devnet && (network.isEmpty || network == 'test');

/// How the wallet finds the post-quantum (PQ) payments that it receives.
enum PqDiscoveryMode {
  /// Downloads everyone's payment payloads and tries each.
  scanning,

  /// Looks the wallet's payments up on a private server instead.
  pir,

  /// Scans, and compares the result with the private server.
  both;

  bool get scanningEnabled => this != pir;
  bool get pirEnabled => this != scanning;

  /// Whether a copied address asks senders for a tag that the private server
  /// can look up. Payments to either address reach the same account.
  bool get requestDiscoveryTags => pirEnabled;

  /// Only a wallet with no saved preference starts in scanning mode.
  /// An unrecognized value needs a fresh choice before sync can run.
  static PqDiscoveryMode? decode(String? saved) =>
      saved == null ? scanning : values.asNameMap()[saved];
}
