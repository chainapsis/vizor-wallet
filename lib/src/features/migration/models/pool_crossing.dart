import 'package:flutter/painting.dart' show Alignment, Offset;

import '../../../core/l10n/l10n.dart';
import '../../../providers/account_models.dart';
import '../../../providers/sync_provider.dart';
import '../../../rust/api/sync.dart' as rust_sync;

/// The picture a crossing is told with: what the funds leave stands on the
/// left, what they reach on the right, and light runs from one to the other.
class PoolCrossingScene {
  const PoolCrossingScene({
    required this.picture,
    required this.banner,
    required this.arrival,
    required this.light,
  });

  /// A 16:9 asset.
  final String picture;

  /// The part behind Home's banner.
  final Alignment banner;

  /// The part behind the page that says the move is out.
  final Alignment arrival;

  /// The path of the light, in fractions of the picture's size.
  final List<Offset> light;
}

/// Funds an upgrade leaves behind, and where they move to: out of a closing
/// pool, or from the account's old keys to its new ones.
///
/// Screens and providers read what differs between moves from here instead of
/// branching on a pool's name. A new crossing is a value here and in Rust's
/// `api::pool_migration`.
enum PoolCrossing {
  /// From NU9 on Rust plans nothing for it. [oldKeysToNewKeys] moves these
  /// funds then.
  orchardToIronwood(
    id: 'orchard_to_ironwood',
    sourcePool: 'orchard',
    routeBase: '/migration',
    hasPrivateWay: true,
  ),

  /// From NU9 on it ends in the post-quantum vault, see [endsInVault].
  saplingToIronwood(
    id: 'sapling_to_ironwood',
    sourcePool: 'sapling',
    scene: PoolCrossingScene(
      picture: 'assets/illustrations/sapling_migration.webp',
      banner: Alignment(0, 0.14),
      arrival: Alignment(0.82, 0),
      light: [
        Offset(0.170, 0.642),
        Offset(0.216, 0.610),
        Offset(0.262, 0.585),
        Offset(0.308, 0.575),
        Offset(0.354, 0.580),
        Offset(0.400, 0.603),
        Offset(0.446, 0.627),
        Offset(0.492, 0.627),
        Offset(0.538, 0.624),
        Offset(0.584, 0.607),
        Offset(0.630, 0.570),
        Offset(0.676, 0.539),
        Offset(0.722, 0.507),
        Offset(0.744, 0.469),
        Offset(0.763, 0.409),
      ],
    ),
    routeBase: '/migration/sapling',
  ),

  /// From NU9 on. It takes the account's Orchard funds along.
  oldKeysToNewKeys(
    id: 'old_keys_to_new_keys',
    sourcePool: 'old_keys',
    scene: PoolCrossingScene(
      picture: 'assets/illustrations/key_switch.webp',
      banner: Alignment(0, -0.1),
      arrival: Alignment(0.55, 0),
      light: [
        Offset(0.164, 0.636),
        Offset(0.231, 0.696),
        Offset(0.305, 0.636),
        Offset(0.357, 0.544),
        Offset(0.423, 0.517),
        Offset(0.490, 0.575),
        Offset(0.557, 0.557),
        Offset(0.601, 0.451),
        Offset(0.660, 0.399),
        Offset(0.734, 0.412),
        Offset(0.809, 0.465),
        Offset(0.853, 0.557),
        Offset(0.838, 0.662),
        Offset(0.794, 0.754),
        Offset(0.749, 0.838),
      ],
    ),
    routeBase: '/migration/keys',
  );

  const PoolCrossing({
    required this.id,
    required this.sourcePool,
    required this.routeBase,
    this.scene,
    this.hasPrivateWay = false,
  });

  /// The crossings Home offers with a banner and an introduction built from
  /// their [scene]. Orchard's has its own of both.
  static const introduced = [saplingToIronwood, oldKeysToNewKeys];

  /// Rust's name for the crossing.
  final String id;

  /// Rust's name for the source, in history rows and node refusals.
  final String sourcePool;

  final PoolCrossingScene? scene;

  /// Whether the funds can also move in parts over time, which tells an
  /// observer less than moving them at once.
  final bool hasPrivateWay;

  final String routeBase;
  String get introRoute => '$routeBase/intro';
  String get optionsRoute => '$routeBase/options';
  String get reviewRoute => switch (this) {
    orchardToIronwood => '$routeBase/immediate/review',
    saplingToIronwood || oldKeysToNewKeys => '$routeBase/review',
  };

  /// What the funds leave, inside a sentence.
  String from(AppLocalizations l10n) => switch (this) {
    orchardToIronwood => 'Orchard', // l10n-ignore: product name
    saplingToIronwood => 'Sapling', // l10n-ignore: product name
    oldKeysToNewKeys => l10n.keySwitchFrom,
  };

  /// The pool whose funds this move makes public as they leave it.
  String get publicPool => switch (this) {
    saplingToIronwood => 'Sapling', // l10n-ignore: product name
    orchardToIronwood ||
    oldKeysToNewKeys => 'Orchard', // l10n-ignore: product name
  };

  /// Whether the move ends in the account's post-quantum vault. From NU9 on
  /// Sapling funds can leave only that way.
  bool endsInVault(SyncState sync) =>
      this == saplingToIronwood && sync.oldKeys != null;

  /// The two sides of the diagram. [vault] is [endsInVault], here and below.
  ({String source, String destination}) sides(
    AppLocalizations l10n, {
    required bool vault,
  }) => switch (this) {
    orchardToIronwood => (
      source: l10n.migrationPoolOrchard,
      destination: l10n.migrationPoolIronwood,
    ),
    saplingToIronwood => (
      source: l10n.migrationPoolSapling,
      destination: vault
          ? l10n.quantumSafeStorageTitle
          : l10n.migrationPoolIronwood,
    ),
    oldKeysToNewKeys => (
      source: l10n.keySwitchOldKeys,
      destination: l10n.keySwitchNewKeys,
    ),
  };

  /// What the introduction says under the picture. Only for [introduced].
  ({String title, String tagline, String body}) introduction(
    AppLocalizations l10n,
    String amount, {
    required bool vault,
  }) => switch (this) {
    orchardToIronwood => throw UnsupportedError(
      'Orchard has an introduction of its own', // l10n-ignore: exception text
    ),
    saplingToIronwood => (
      title: l10n.saplingMigrationTitle,
      tagline: vault
          ? l10n.saplingMigrationVaultTagline
          : l10n.saplingMigrationTagline,
      body: vault
          ? l10n.saplingMigrationVaultBody(amount)
          : l10n.saplingMigrationBody(amount),
    ),
    oldKeysToNewKeys => (
      title: l10n.keySwitchTitle,
      tagline: l10n.keySwitchTagline,
      body: l10n.keySwitchBody(amount),
    ),
  };

  /// What the page says once the move is out.
  String submitted(
    AppLocalizations l10n,
    String amount, {
    required bool vault,
  }) => switch (this) {
    orchardToIronwood => l10n.migrationMobileFastSubmittedBody(amount),
    saplingToIronwood =>
      vault
          ? l10n.saplingMigrationVaultSubmitted(amount)
          : l10n.migrationMobileFastSubmittedBody(amount),
    oldKeysToNewKeys => l10n.keySwitchSubmittedBody(amount),
  };

  /// Whether an account in [sync] with this [signer], null for software, can
  /// sign the move. Every device signs an Orchard spend. Only a Vault signs a
  /// Sapling spend, until NU9 needs the seed for it, and only a Keystone
  /// approves a key switch.
  bool movableBy(HardwareSignerKind? signer, SyncState sync) => switch (this) {
    orchardToIronwood => signer != HardwareSignerKind.unavailable,
    saplingToIronwood =>
      signer == null ||
          (signer == HardwareSignerKind.vault && !endsInVault(sync)),
    oldKeysToNewKeys => signer == null || signer == HardwareSignerKind.keystone,
  };

  BigInt spendable(SyncState sync) => switch (this) {
    orchardToIronwood => sync.orchardBalance,
    saplingToIronwood => sync.saplingBalance,
    oldKeysToNewKeys => sync.oldKeys?.spendable ?? BigInt.zero,
  };

  BigInt pending(SyncState sync) => switch (this) {
    orchardToIronwood => sync.orchardPendingBalance,
    saplingToIronwood => sync.saplingPendingBalance,
    oldKeysToNewKeys => sync.oldKeys?.pending ?? BigInt.zero,
  };

  /// Whether [sync]'s account holds funds that no shown balance counts. It can
  /// show zero then, but it is not a wallet waiting for its first ZEC.
  static bool holdsFunds(SyncState sync) =>
      introduced.any((crossing) => crossing.holdsFundsIn(sync));

  /// Whether [sync]'s account holds funds that this crossing moves.
  bool holdsFundsIn(SyncState sync) =>
      spendable(sync) + pending(sync) > BigInt.zero;

  /// Whether [transaction] is one of this crossing's moves. From NU9 on, a move out of
  /// Sapling is a vault deposit.
  bool matches(rust_sync.TransactionInfo transaction) =>
      transaction.migrationSourcePool == sourcePool;
}
