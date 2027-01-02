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

/// From a sapling into the Ironwood tree.
const _intoIronwood = PoolCrossingScene(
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
);

/// Funds an upgrade leaves behind, and where they move to: out of a closing
/// pool, or from the account's old keys to its new ones.
///
/// Screens and providers read what differs between moves from here instead of
/// branching on a pool's name. A new crossing is a value here and in Rust's
/// `api::pool_migration`.
enum PoolCrossing {
  /// From NU9 on Rust plans nothing for it. [orchardToNewKeys] moves these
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
    scene: _intoIronwood,
    routeBase: '/migration/sapling',
  ),

  /// From NU9 on, to the account's new keys.
  orchardToNewKeys(
    id: 'orchard_to_new_keys',
    sourcePool: 'orchard',
    scene: _intoIronwood,
    routeBase: '/migration/orchard',
  ),

  /// From NU9 on, within the pool. A payment can do it along the way.
  ironwoodToNewKeys(
    id: 'ironwood_to_new_keys',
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
  /// their [scene]. Orchard's move before NU9 has its own of both.
  static const introduced = [
    saplingToIronwood,
    orchardToNewKeys,
    ironwoodToNewKeys,
  ];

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
    saplingToIronwood ||
    orchardToNewKeys ||
    ironwoodToNewKeys => '$routeBase/review',
  };

  /// Whether the move is a key switch. A Keystone approves one in a single
  /// scan that also hands over its new keys.
  bool get switchesKeys =>
      this == orchardToNewKeys || this == ironwoodToNewKeys;

  /// What this crossing takes from [sync]'s account now.
  PoolCrossingFunds funds(SyncState sync) => switch (this) {
    saplingToIronwood =>
      sync.oldKeys == null
          ? PoolCrossingFunds.sapling
          : PoolCrossingFunds.saplingToVault,
    orchardToIronwood || orchardToNewKeys => PoolCrossingFunds.orchard,
    ironwoodToNewKeys => PoolCrossingFunds.ironwood,
  };

  /// Whether the move ends in the account's post-quantum vault. From NU9 on
  /// Sapling funds can leave only that way.
  bool endsInVault(SyncState sync) =>
      funds(sync) == PoolCrossingFunds.saplingToVault;

  /// Whether an account in [sync] with this [signer], null for software, can
  /// sign the move. Before NU9 every device signs an Orchard spend. Only a
  /// Vault signs a Sapling spend, until NU9 needs the seed for it, and both
  /// Keystone and Vault approve key switches.
  bool movableBy(HardwareSignerKind? signer, SyncState sync) => switch (this) {
    orchardToIronwood => signer != HardwareSignerKind.unavailable,
    saplingToIronwood =>
      signer == null ||
          (signer == HardwareSignerKind.vault && !endsInVault(sync)),
    orchardToNewKeys || ironwoodToNewKeys =>
      signer == null ||
          signer == HardwareSignerKind.keystone ||
          signer == HardwareSignerKind.vault,
  };

  BigInt spendable(SyncState sync) => switch (this) {
    orchardToIronwood => sync.orchardBalance,
    saplingToIronwood => sync.saplingBalance,
    orchardToNewKeys =>
      sync.oldKeys == null ? BigInt.zero : sync.orchardBalance,
    ironwoodToNewKeys => sync.oldKeys?.spendable ?? BigInt.zero,
  };

  BigInt pending(SyncState sync) => switch (this) {
    orchardToIronwood => sync.orchardPendingBalance,
    saplingToIronwood => sync.saplingPendingBalance,
    orchardToNewKeys =>
      sync.oldKeys == null ? BigInt.zero : sync.orchardPendingBalance,
    ironwoodToNewKeys => sync.oldKeys?.pending ?? BigInt.zero,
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

  /// What [sync]'s account can send once key switches have moved its old funds, or zero without
  /// any. A payment can't combine those with funds at the new keys, and never takes Orchard
  /// funds.
  static BigInt spendableAfterKeySwitch(SyncState sync) =>
      orchardToNewKeys.holdsFundsIn(sync) ||
          ironwoodToNewKeys.holdsFundsIn(sync)
      ? sync.orchardBalance + sync.ironwoodBalance
      : BigInt.zero;

  /// Whether a payment of [amount] needs a key switch even once all pending
  /// funds have arrived, because neither the old keys nor the new ones hold
  /// enough of it then.
  static bool needsKeySwitchAfterWait(BigInt amount, SyncState sync) {
    final orchard =
        orchardToNewKeys.spendable(sync) + orchardToNewKeys.pending(sync);
    final old =
        ironwoodToNewKeys.spendable(sync) + ironwoodToNewKeys.pending(sync);
    final ironwood = sync.ironwoodBalance + sync.ironwoodPendingBalance;
    return orchard + old > BigInt.zero &&
        amount > old &&
        amount > ironwood - old &&
        amount < orchard + ironwood;
  }

  /// Whether old keys are why one transaction can't hold enough notes for a
  /// payment of [amount]. A key switch leaves fewer notes. It doesn't help if
  /// the new keys hold the amount in too many notes of their own.
  static bool tooManyOldNotes(BigInt amount, SyncState sync) {
    final old = ironwoodToNewKeys.spendable(sync);
    return old > BigInt.zero &&
        amount > sync.ironwoodBalance - old &&
        amount < spendableAfterKeySwitch(sync);
  }

  /// The key switch to make first for a payment of [amount] that only fits
  /// into [spendableAfterKeySwitch]. Orchard funds move only if the payment
  /// needs them.
  static PoolCrossing keySwitchBefore(BigInt amount, SyncState sync) =>
      ironwoodToNewKeys.holdsFundsIn(sync) &&
          (amount < sync.ironwoodBalance ||
              !orchardToNewKeys.holdsFundsIn(sync))
      ? ironwoodToNewKeys
      : orchardToNewKeys;
}

/// How many of the key switches that empty a pool are [done], and the funds
/// that the others have [left] to move.
typedef KeySwitchProgress = ({int done, int total, BigInt left});

/// The funds a crossing moves, with the words for them.
enum PoolCrossingFunds {
  sapling,

  /// Sapling from NU9 on, see [PoolCrossing.endsInVault].
  saplingToVault,

  orchard,

  /// Those still held by old keys.
  ironwood;

  /// What the funds leave, inside a sentence.
  String from(AppLocalizations l10n) =>
      this == ironwood ? l10n.keySwitchFrom : _pool;

  /// What Home calls the move of [amount], or how far it is if it takes more
  /// than one of [keySwitches].
  String offer(
    AppLocalizations l10n,
    String amount, [
    KeySwitchProgress? keySwitches,
  ]) => switch (keySwitches) {
    (:final done, :final total, left: _) when total > 1 =>
      done == 0
          ? l10n.keySwitchHomeFirst(_pool, '$total')
          : l10n.keySwitchHomeProgress('$done', _pool, '$total'),
    _ when this == ironwood => l10n.keySwitchUpgradeIronwood(amount),
    _ => l10n.poolMigrationBannerTitle(amount, from(l10n)),
  };

  /// The pool that holds them.
  String get _pool => switch (this) {
    sapling || saplingToVault => 'Sapling', // l10n-ignore: product name
    orchard => 'Orchard', // l10n-ignore: product name
    ironwood => 'Ironwood', // l10n-ignore: product name
  };

  /// The two sides of the diagram.
  ({String source, String destination}) sides(AppLocalizations l10n) => (
    source: switch (this) {
      sapling || saplingToVault => l10n.migrationPoolSapling,
      orchard => l10n.migrationPoolOrchard,
      ironwood => l10n.keySwitchOldKeys,
    },
    destination: switch (this) {
      sapling || orchard => l10n.migrationPoolIronwood,
      saplingToVault => l10n.quantumSafeStorageTitle,
      ironwood => l10n.keySwitchNewKeys,
    },
  );

  /// What the introduction says under the picture. [switched] is whether the
  /// account already has funds at its new keys.
  ({String title, String tagline, String body}) introduction(
    AppLocalizations l10n,
    String amount, {
    required bool switched,
  }) => switch (this) {
    sapling => (
      title: l10n.saplingMigrationTitle,
      tagline: l10n.saplingMigrationTagline,
      body: l10n.saplingMigrationBody(amount),
    ),
    saplingToVault => (
      title: l10n.saplingMigrationTitle,
      tagline: l10n.saplingMigrationVaultTagline,
      body: l10n.saplingMigrationVaultBody(amount),
    ),
    orchard => (
      title: l10n.orchardMigrationTitle,
      tagline: l10n.saplingMigrationTagline,
      body: l10n.keySwitchBody(amount, from(l10n)),
    ),
    ironwood => (
      title: l10n.keySwitchTitle,
      // A payment from the new keys leaves the old funds where they are.
      tagline: switched
          ? l10n.keySwitchIronwoodSwitchedTagline
          : l10n.keySwitchIronwoodTagline,
      body: l10n.keySwitchBody(amount, _pool),
    ),
  };

  /// What the page says once the move is out.
  String submitted(AppLocalizations l10n, String amount) => switch (this) {
    sapling || orchard => l10n.migrationMobileFastSubmittedBody(amount),
    saplingToVault => l10n.saplingMigrationVaultSubmitted(amount),
    ironwood => l10n.keySwitchSubmittedBody(amount),
  };
}
