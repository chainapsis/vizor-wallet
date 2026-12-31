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
  bool get requestDiscoveryTags => this == pir;

  /// The saved [name], or [scanning] for anything else, which misses nothing.
  static PqDiscoveryMode decode(String? saved) =>
      values.asNameMap()[saved] ?? scanning;
}
