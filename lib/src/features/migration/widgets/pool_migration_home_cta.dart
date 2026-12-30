import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../main.dart' show log;
import '../../../core/l10n/l10n.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_toast.dart';
import '../../../providers/account_provider.dart';
import '../../keystone/widgets/keystone_bonsai_keys_dialog.dart';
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

/// Asks the active account's Keystone for its new keys.
Future<void> _shareNewKeys(BuildContext context) async {
  final accounts = ProviderScope.containerOf(context).read(accountProvider);
  try {
    await shareKeystoneNewKeys(context, accounts.value!.activeAccountUuid!);
  } catch (error) {
    log('KeySwitch: the Keystone could not share its new keys: $error');
    if (!context.mounted) return;
    showAppToast(
      context,
      context.l10n.keystoneBonsaiKeysFailed,
      iconName: AppIcons.warningCircle,
      tone: AppToastTone.destructive,
    );
  }
}

/// One for each closing pool that still holds funds. Call from build.
List<PoolMigrationHomeCta> watchPoolMigrationHomeCtas(
  WidgetRef ref,
  AppLocalizations l10n,
) {
  PoolMigrationHomeCta? watch(PoolCrossing crossing) {
    final offer = ref.watch(poolMigrationOfferProvider(crossing));
    final held =
        offer?.amount ?? ref.watch(unmovablePoolBalanceProvider(crossing));
    if (held == null) {
      return crossing == PoolCrossing.oldKeysToNewKeys &&
              ref.watch(keystoneNewKeysMissingProvider)
          ? PoolMigrationHomeCta(
              crossing: crossing,
              label: l10n.keySwitchShareKeys,
              action: _shareNewKeys,
            )
          : null;
    }
    final amount = poolMigrationAmountText(ref, held);
    final paused = offer?.paused ?? false;
    return offer?.plan == null
        ? PoolMigrationHomeCta(
            crossing: crossing,
            label: l10n.poolMigrationBlockedTitle(amount, crossing.from(l10n)),
            warns: true,
            blocksNu9Preparation:
                offer != null || crossing != PoolCrossing.saplingToIronwood,
          )
        : PoolMigrationHomeCta(
            crossing: crossing,
            label: paused
                ? l10n.poolMigrationRetryTitle(amount, crossing.from(l10n))
                : l10n.poolMigrationBannerTitle(amount, crossing.from(l10n)),
            warns: paused,
            route: crossing.introRoute,
          );
  }

  return [for (final crossing in PoolCrossing.introduced) ?watch(crossing)];
}
