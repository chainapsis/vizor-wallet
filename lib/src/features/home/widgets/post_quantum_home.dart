import 'dart:async';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_tappable.dart';
import '../../../providers/privacy_mode_provider.dart';
import '../../quantum_safe/quantum_safe_navigation.dart';
import 'home_balance_breakdown.dart';
import 'home_pool_action_label.dart';

/// A public-pool footer row, separate from the Shielded figure and its fiat.
class PostQuantumHomeRow extends ConsumerWidget {
  const PostQuantumHomeRow({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!homeShowsQuantumSafe(ref)) return const SizedBox.shrink();
    final total = displayedVaultBalance(ref);
    if (total == null || total <= BigInt.zero) return const SizedBox.shrink();
    final hidden = ref.watch(privacyModeProvider);
    return AppTappable(
      onTap: () => unawaited(context.push(kQuantumSafeStorageRoute)),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: kAppFormFactor == AppFormFactor.mobile ? 8 : 12,
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: kAppFormFactor == AppFormFactor.mobile ? 33 : 28,
          ),
          child: Row(
            children: [
              AppIcon(
                AppIcons.postQuantum,
                size: 20,
                color: context.colors.icon.regular,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${context.l10n.poolQuantumSafe}: ${homeBreakdownAmount(total, privacyModeEnabled: hidden)}',
                  style: AppTypography.labelLarge.copyWith(
                    fontWeight: FontWeight.w400,
                    color: context.colors.text.primary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              HomePoolActionLabel(
                label: kAppFormFactor == AppFormFactor.mobile
                    ? context.l10n.postQuantumOpenShort
                    : context.l10n.postQuantumOpen,
                color: context.colors.text.accent,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Only separate the two public-pool rows when the PQ row is present.
class PostQuantumHomeDivider extends ConsumerWidget {
  const PostQuantumHomeDivider({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if ((displayedVaultBalance(ref) ?? BigInt.zero) <= BigInt.zero) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 4),
      child: SizedBox(
        width: double.infinity,
        height: 1,
        child: ColoredBox(color: context.colors.border.subtle),
      ),
    );
  }
}

class PostQuantumHomeBanner extends ConsumerWidget {
  const PostQuantumHomeBanner({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!homeShowsQuantumSafe(ref) ||
        (displayedVaultBalance(ref) ?? BigInt.zero) > BigInt.zero) {
      return const SizedBox.shrink();
    }
    const mobile = kAppFormFactor == AppFormFactor.mobile;
    final dark = context.appTheme == AppThemeData.dark;
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: AppTappable(
        onTap: () => unawaited(context.push(kQuantumSafeStorageRoute)),
        child: Container(
          key: const ValueKey('post_quantum_home_banner'),
          decoration: BoxDecoration(
            color: context.colors.background.ground,
            borderRadius: BorderRadius.circular(16),
            boxShadow: appSurfaceShadow(context.colors),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: Stack(
              alignment: Alignment.centerLeft,
              children: [
                Positioned(
                  right: mobile ? -30 : 0,
                  top: 0,
                  bottom: 0,
                  width: 204,
                  child: Image.asset(
                    'assets/illustrations/home_pq_banner_${dark ? 'dark' : 'light'}.webp',
                    fit: BoxFit.fill,
                    excludeFromSemantics: true,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  child: Row(
                    children: [
                      if (!mobile) ...[
                        const AppIcon(AppIcons.postQuantum, size: 20),
                        const SizedBox(width: 8),
                      ],
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              context.l10n.postQuantumLive,
                              style: AppTypography.labelLarge.copyWith(
                                fontWeight: FontWeight.w400,
                                color: context.colors.text.accent,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              context.l10n.postQuantumLiveBody,
                              style: AppTypography.labelLarge.copyWith(
                                fontWeight: FontWeight.w400,
                                color: context.colors.text.secondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (mobile) ...[
                        const SizedBox(width: 8),
                        const AppIcon(AppIcons.postQuantum, size: 24),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
