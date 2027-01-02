import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/config/network_config.dart';
import '../../../core/formatting/zec_amount.dart';
import '../../../core/privacy/privacy_mask.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/privacy_mode_provider.dart';
import '../models/pool_crossing.dart';
import '../providers/ironwood_migration_announcement_provider.dart';
import '../providers/optional_orchard_migration_provider.dart';
import '../services/pool_migration_service.dart';

/// Pin the account in navigation state, never in the URL. Do not pass a plan
/// from Settings: the review must read and approve a fresh batch.
class OrchardSettingsEntry {
  const OrchardSettingsEntry(this.account, this.amount);

  final IronwoodMigrationStatusRequest account;
  final String amount;

  static OrchardSettingsEntry? watch(WidgetRef ref) {
    final active = ref.watch(accountProvider).value?.activeAccountUuid;
    if (active == null) return null;
    final offer = ref.watch(optionalOrchardMigrationProvider).asData?.value;
    if (offer == null || offer.account.accountUuid != active) return null;
    return OrchardSettingsEntry(
      offer.account,
      hideAmountIfPrivacyMode(
        '${formatZecAmount(offer.orchardBalance)} $kZcashDefaultCurrencyTicker',
        privacyModeEnabled: ref.watch(privacyModeProvider),
      ),
    );
  }

  void open(BuildContext context) {
    context.push(PoolCrossing.orchardToIronwood.reviewRoute, extra: account);
  }

  static IronwoodMigrationStatusRequest? reviewAccount(BuildContext context) {
    if (GoRouter.maybeOf(context) == null) return null;
    final extra = GoRouterState.of(context).extra;
    return extra is IronwoodMigrationStatusRequest ? extra : null;
  }

  // Keep loading and error states distinct from a confirmed missing plan.
  static AsyncValue<PoolMigrationPlan?> reviewPlan(
    WidgetRef ref,
    IronwoodMigrationStatusRequest? origin,
    AsyncValue<PoolMigrationPlan> plan,
  ) {
    if (origin == null) return plan;
    final offer = ref.watch(optionalOrchardMigrationProvider);
    if (offer.isLoading) return const AsyncLoading();
    if (offer.hasError) return AsyncError(offer.error!, offer.stackTrace!);
    if (offer.value?.account != origin ||
        (plan.hasValue && plan.value?.accountUuid != origin.accountUuid)) {
      return const AsyncData(null);
    }
    return plan;
  }

  static bool canStart(
    WidgetRef ref,
    IronwoodMigrationStatusRequest? origin,
    String accountUuid,
  ) =>
      origin == null ||
      (origin.accountUuid == accountUuid &&
          ref.read(optionalOrchardMigrationProvider).asData?.value?.account ==
              origin);

  static void back(BuildContext context) {
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/settings');
    }
  }
}
