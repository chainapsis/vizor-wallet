import '../../../providers/post_quantum_activation_provider.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/widgets/app_carousel.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/app_security_provider.dart';
import '../../../providers/sync_provider.dart';
import '../providers/backup_reminder_provider.dart';
import '../providers/home_initialization_provider.dart';

/// Bonsai Regtest: outside the importing page, Home's setup carousel announces the Quantum
/// vault to software accounts until this account holds Quantum-Safe funds.
final quantumVaultNoticeProvider = Provider<bool>((ref) {
  final account = ref.watch(accountProvider).value?.activeAccount;
  if (account == null ||
      account.isHardware ||
      !ref.watch(postQuantumActiveProvider)) {
    return false;
  }
  // Home only: the importing page shares this carousel.
  if (ref.watch(homeInitializationPresentationProvider).showImporting) {
    return false;
  }
  final sync = ref.watch(syncProvider).value;
  return !(sync != null &&
      sync.accountUuid == account.uuid &&
      sync.hasQuantumSafeBalanceData &&
      sync.quantumSafeTotalBalance > BigInt.zero);
});

final showDesktopHomeSetupCarouselProvider = Provider.autoDispose<bool>(
  (ref) {
    final account = ref.watch(accountProvider).value?.activeAccount;
    if (account == null || ref.watch(appSecurityProvider).requiresUnlock) {
      return false;
    }
    return account.giftEducationPending ||
        (!account.isHardware && ref.watch(showBackupReminderProvider));
  },
  dependencies: [
    accountProvider,
    appSecurityProvider,
    showBackupReminderProvider,
    quantumVaultNoticeProvider,
  ],
);

/// Actionable setup reminders using the shared desktop carousel geometry.
class DesktopHomeSetupCarousel extends ConsumerWidget {
  const DesktopHomeSetupCarousel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final account = ref.watch(accountProvider).value?.activeAccount;
    if (account == null || !ref.watch(showDesktopHomeSetupCarouselProvider)) {
      return const SizedBox.shrink();
    }
    final backup = !account.isHardware && ref.watch(showBackupReminderProvider);
    final education = account.giftEducationPending;
    if (!backup && !education) return const SizedBox.shrink();
    return AppCarousel(
      key: ValueKey('desktop_setup_carousel_${account.uuid}'),
      showAdjacentCards: false,
      autoplay: false,
      semanticLabel: context.l10n.homeSetupCarouselLabel,
      items: [
        if (backup)
          AppCarouselItem.icon(
            title: context.l10n.homeSetupBackupTitle,
            message: context.l10n.homeSetupBackupCaption,
            tileColor: const Color(0xFF00A460),
            icon: AppIcons.key,
            onTap: () => context.push('/setup/backup', extra: account.uuid),
          ),
        if (education)
          AppCarouselItem.icon(
            title: context.l10n.homeSetupEducationTitle,
            message: context.l10n.homeSetupEducationCaption,
            tileColor: const Color(0xFF9667E2),
            icon: AppIcons.zcash,
            onTap: () =>
                context.push('/setup/education/intro', extra: account.uuid),
          ),
      ],
    );
  }
}
