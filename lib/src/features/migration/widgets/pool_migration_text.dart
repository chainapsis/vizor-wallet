import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/formatting/zec_amount.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/privacy/privacy_mask.dart';
import '../../../core/theme/app_theme.dart';
import '../../../providers/privacy_mode_provider.dart';
import '../../../providers/sync_provider.dart';
import '../models/pool_crossing.dart';
import '../services/pool_migration_service.dart';

/// [zatoshi] with its ticker, masked in privacy mode. Call from build.
String poolMigrationAmountText(WidgetRef ref, BigInt zatoshi) =>
    hideAmountIfPrivacyMode(
      ZecAmount.fromZatoshi(zatoshi).activityDetail.toString(),
      privacyModeEnabled: ref.watch(privacyModeProvider),
    );

/// [PoolCrossing.funds] as of the last sync. Call from build.
PoolCrossingFunds watchPoolCrossingFunds(
  WidgetRef ref,
  PoolCrossing crossing,
) => ref.watch(
  syncProvider.select((sync) => crossing.funds(sync.value ?? SyncState())),
);

/// What the introduction to [plan] says, as of the last sync. Call from build.
({String title, String tagline, String body}) watchPoolCrossingIntroduction(
  WidgetRef ref,
  AppLocalizations l10n,
  PoolMigrationPlan plan,
) {
  final keySwitches = plan.keySwitches;
  final text = watchPoolCrossingFunds(ref, plan.crossing).introduction(
    l10n,
    poolMigrationAmountText(ref, plan.heldZatoshi),
    switched: ref.watch(
      syncProvider.select((sync) => sync.value?.oldKeys?.switched ?? false),
    ),
  );
  if (keySwitches == null || keySwitches.total == 1) return text;
  return (
    title: text.title,
    tagline: l10n.keySwitchStepTagline(
      poolMigrationAmountText(ref, plan.inputZatoshi),
      '${keySwitches.done + 1}',
      '${keySwitches.total}',
    ),
    body: text.body,
  );
}

/// Marks what a move gives away, on a card that is dark on a light page and
/// light on a dark one.
Color migrationTradeoffHighlight(BuildContext context) =>
    context.colors.background.window == AppColors.dark.background.window
    ? const Color(0xFFCA4ADC)
    : const Color(0xFFC06ECE);
