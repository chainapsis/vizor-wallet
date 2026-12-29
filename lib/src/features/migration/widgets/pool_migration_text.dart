import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/formatting/zec_amount.dart';
import '../../../core/privacy/privacy_mask.dart';
import '../../../core/theme/app_theme.dart';
import '../../../providers/privacy_mode_provider.dart';
import '../../../providers/sync_provider.dart';
import '../models/pool_crossing.dart';

/// [zatoshi] with its ticker, masked in privacy mode. Call from build.
String poolMigrationAmountText(WidgetRef ref, BigInt zatoshi) =>
    hideAmountIfPrivacyMode(
      ZecAmount.fromZatoshi(zatoshi).activityDetail.toString(),
      privacyModeEnabled: ref.watch(privacyModeProvider),
    );

/// [PoolCrossing.endsInVault] as of the last sync. Call from build.
bool watchEndsInVault(WidgetRef ref, PoolCrossing crossing) => ref.watch(
  syncProvider.select(
    (sync) => crossing.endsInVault(sync.value ?? SyncState()),
  ),
);

/// Marks what a move gives away, on a card that is dark on a light page and
/// light on a dark one.
Color migrationTradeoffHighlight(BuildContext context) =>
    context.colors.background.window == AppColors.dark.background.window
    ? const Color(0xFFCA4ADC)
    : const Color(0xFFC06ECE);
