import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/l10n/l10n.dart';
import '../../keystone/widgets/keystone_new_keys.dart';
import '../../onboarding/vault/vault_account_scan_screen.dart'
    show kVaultHomeScanLocation;
import '../../onboarding/vault/vault_new_keys_provider.dart';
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
    this.action,
  });

  final PoolCrossing crossing;
  final String label;

  /// Whether something keeps the funds from moving, as far as is known.
  final bool warns;

  /// Only a hardware account's permanent Sapling signing limitation can
  /// coexist with preparation. A refused or paused migration keeps priority.
  final bool blocksNu9Preparation;

  /// Where the move starts.
  final String? route;

  /// What has to come before a move, in place of [route].
  final void Function(BuildContext context)? action;

  /// Null when this account cannot move the funds, or not yet.
  VoidCallback? onTap(BuildContext context, void Function(String route) open) =>
      switch ((action, route)) {
        (final action?, _) => () => action(context),
        (_, final route?) => () => open(route),
        _ => null,
      };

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

  // One rescan restores both pools. Suppress both offers until the lookup settles.
  final missing = ref.watch(vaultNewKeysMissingProvider);
  final moves = [
    for (final crossing in PoolCrossing.introduced)
      if (!crossing.switchesKeys || missing == false) ?watch(crossing),
    if (missing == true)
      PoolMigrationHomeCta(
        crossing: PoolCrossing.ironwoodToNewKeys,
        label: l10n.vaultUpdateKeysTitle,
        route: kVaultHomeScanLocation,
      ),
  ];
  // Either key switch gets the new keys from the Keystone along the way.
  final switches = moves.any((move) => move.crossing.switchesKeys);
  return [
    ...moves,
    if (!switches && ref.watch(keystoneNewKeysMissingProvider))
      PoolMigrationHomeCta(
        crossing: PoolCrossing.ironwoodToNewKeys,
        label: l10n.keySwitchScanKeys,
        action: scanKeystoneNewKeys,
      ),
  ];
}
