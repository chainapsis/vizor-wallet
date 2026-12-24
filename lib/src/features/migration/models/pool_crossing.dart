import 'package:flutter/painting.dart' show Alignment, Offset;

import '../../../core/l10n/l10n.dart';
import '../../../providers/sync_provider.dart';
import '../../../rust/api/sync.dart' as rust_sync;

/// The picture a crossing is told with: the pool the funds leave stands on the
/// left, the one they reach on the right, and light runs from one to the other.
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

/// A shielded pool that is closing and the pool its funds move to.
///
/// Screens and providers read what differs between pools from here instead of
/// branching on a pool's name. A new crossing is a value here and in Rust's
/// `PoolCrossing`.
enum PoolCrossing {
  orchardToIronwood(
    id: 'orchard_to_ironwood',
    sourcePool: 'orchard',
    from: 'Orchard', // l10n-ignore: product name
    routeBase: '/migration',
    hasPrivateWay: true,
  ),
  saplingToIronwood(
    id: 'sapling_to_ironwood',
    sourcePool: 'sapling',
    from: 'Sapling', // l10n-ignore: product name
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
  );

  const PoolCrossing({
    required this.id,
    required this.sourcePool,
    required this.from,
    required this.routeBase,
    this.scene,
    this.hasPrivateWay = false,
  });

  /// The crossings Home offers with a banner and an introduction built from
  /// their [scene]. Orchard's has its own of both.
  static const introduced = [saplingToIronwood];

  /// Rust's name for the crossing.
  final String id;

  /// Rust's name for the source pool, in history rows and node refusals.
  final String sourcePool;

  /// The source pool's name, the same in every language.
  final String from;

  final PoolCrossingScene? scene;

  /// Whether the funds can also move in parts over time, which tells an
  /// observer less than moving them at once.
  final bool hasPrivateWay;

  final String routeBase;
  String get introRoute => '$routeBase/intro';
  String get optionsRoute => '$routeBase/options';
  String get reviewRoute => switch (this) {
    orchardToIronwood => '$routeBase/immediate/review',
    saplingToIronwood => '$routeBase/review',
  };

  /// The source pool's name in the diagram.
  String sourceLabel(AppLocalizations l10n) => switch (this) {
    orchardToIronwood => l10n.migrationPoolOrchard,
    saplingToIronwood => l10n.migrationPoolSapling,
  };

  /// What the introduction says under the picture. Only for [introduced].
  ({String title, String tagline, String body}) introduction(
    AppLocalizations l10n,
    String amount,
  ) => switch (this) {
    orchardToIronwood => throw UnsupportedError(
      'Orchard has an introduction of its own', // l10n-ignore: exception text
    ),
    saplingToIronwood => (
      title: l10n.saplingMigrationTitle,
      tagline: l10n.saplingMigrationTagline,
      body: l10n.saplingMigrationBody(amount),
    ),
  };

  BigInt spendable(SyncState sync) => switch (this) {
    orchardToIronwood => sync.orchardBalance,
    saplingToIronwood => sync.saplingBalance,
  };

  BigInt pending(SyncState sync) => switch (this) {
    orchardToIronwood => sync.orchardPendingBalance,
    saplingToIronwood => sync.saplingPendingBalance,
  };

  /// Whether [sync]'s account holds funds that no shown balance counts. It can
  /// show zero then, but it is not a wallet waiting for its first ZEC.
  static bool holdsFunds(SyncState sync) => introduced.any(
    (crossing) =>
        crossing.spendable(sync) + crossing.pending(sync) > BigInt.zero,
  );

  /// Whether [transaction] is one of this crossing's moves.
  bool matches(rust_sync.TransactionInfo transaction) =>
      transaction.txKind == 'migration' &&
      transaction.migrationSourcePool == sourcePool;
}
