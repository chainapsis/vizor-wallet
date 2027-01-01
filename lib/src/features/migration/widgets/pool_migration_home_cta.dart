import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/l10n/l10n.dart';
import '../models/pool_crossing.dart';
import '../providers/pool_migration_provider.dart';
import 'pool_migration_text.dart';

/// What Home says about the funds left in a closing pool.
class PoolMigrationHomeCta {
  const PoolMigrationHomeCta({
    required this.crossing,
    required this.label,
    this.warns = false,
    this.blocksNu9Preparation = true,
    this.route,
  });

  final PoolCrossing crossing;
  final String label;

  /// Whether something keeps the funds from moving, as far as is known.
  final bool warns;

  /// Only a hardware account's permanent Sapling signing limitation can
  /// coexist with preparation. A refused or paused migration keeps priority.
  final bool blocksNu9Preparation;

  /// Where the move starts. Null when this account cannot move the funds, or not
  /// yet.
  final String? route;

  Key get key => ValueKey('pool_migration_banner_${crossing.id}');

  /// The strip of the crossing's picture behind the label.
  Widget? get background => warns
      ? null
      : Image.asset(
          crossing.scene!.picture,
          fit: BoxFit.cover,
          alignment: crossing.scene!.banner,
          excludeFromSemantics: true,
        );
}

/// One for each closing pool that still holds funds. Call from build.
List<PoolMigrationHomeCta> watchPoolMigrationHomeCtas(
  WidgetRef ref,
  AppLocalizations l10n,
) {
  var confirming = false;
  PoolMigrationHomeCta? watch(PoolCrossing crossing) {
    final offer = ref.watch(poolMigrationOfferProvider(crossing));
    final held =
        offer?.amount ?? ref.watch(unmovablePoolBalanceProvider(crossing));
    if (held == null) return null;
    final amount = poolMigrationAmountText(ref, held);
    final paused = offer?.paused ?? false;
    final funds = watchPoolCrossingFunds(ref, crossing);
    if (offer != null && offer.confirming) {
      // Every pool waits for the same key switch.
      if (confirming) return null;
      confirming = true;
      return PoolMigrationHomeCta(
        crossing: crossing,
        label: l10n.keySwitchConfirming,
      );
    }
    return offer?.plan == null
        ? PoolMigrationHomeCta(
            crossing: crossing,
            label: l10n.poolMigrationBlockedTitle(amount, funds.from(l10n)),
            warns: true,
            blocksNu9Preparation:
                offer != null || crossing != PoolCrossing.saplingToIronwood,
          )
        : PoolMigrationHomeCta(
            crossing: crossing,
            label: paused
                ? l10n.poolMigrationRetryTitle(amount, funds.from(l10n))
                : funds.offer(l10n, amount, offer?.plan?.keySwitches),
            warns: paused,
            route: crossing.introRoute,
          );
  }

  return [for (final crossing in PoolCrossing.introduced) ?watch(crossing)];
}
