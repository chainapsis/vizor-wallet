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
    required this.scene,
    required this.routeBase,
  });

  /// Rust's name for the crossing.
  final String id;

  /// Rust's name for the source pool, in history rows and node refusals.
  final String sourcePool;

  /// The source pool's name, the same in every language.
  final String from;

  final PoolCrossingScene scene;

  final String routeBase;
  String get introRoute => '$routeBase/intro';
  String get reviewRoute => '$routeBase/review';

  /// The source pool's name in the diagram.
  String sourceLabel(AppLocalizations l10n) => switch (this) {
    saplingToIronwood => l10n.migrationPoolSapling,
  };

  /// What the introduction says under the picture.
  ({String title, String tagline, String body}) introduction(
    AppLocalizations l10n,
    String amount,
  ) => switch (this) {
    saplingToIronwood => (
      title: l10n.saplingMigrationTitle,
      tagline: l10n.saplingMigrationTagline,
      body: l10n.saplingMigrationBody(amount),
    ),
  };

  BigInt spendable(SyncState sync) => switch (this) {
    saplingToIronwood => sync.saplingBalance,
  };

  BigInt pending(SyncState sync) => switch (this) {
    saplingToIronwood => sync.saplingPendingBalance,
  };

  /// Whether [sync]'s account holds funds in a closing pool. Its shown balance
  /// can be zero then, but it is not a wallet waiting for its first ZEC.
  static bool holdsFunds(SyncState sync) => values.any(
    (crossing) =>
        crossing.spendable(sync) + crossing.pending(sync) > BigInt.zero,
  );

  /// Whether [transaction] is one of this crossing's moves.
  bool matches(rust_sync.TransactionInfo transaction) =>
      transaction.txKind == 'migration' &&
      transaction.migrationSourcePool == sourcePool;
}
