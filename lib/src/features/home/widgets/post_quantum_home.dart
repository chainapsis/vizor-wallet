import 'dart:async';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_tappable.dart';
import '../../../providers/privacy_mode_provider.dart';
import '../../quantum_safe/quantum_safe_navigation.dart';
import 'home_balance_breakdown.dart';

/// A public-pool footer row, separate from the Shielded figure and its fiat.
class PostQuantumHomeRow extends ConsumerWidget {
  const PostQuantumHomeRow({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!homeShowsQuantumSafe(ref)) return const SizedBox.shrink();
    final total = homeQuantumSafeTotal(ref);
    if (total == null || total <= BigInt.zero) return const SizedBox.shrink();
    final hidden = ref.watch(privacyModeProvider);
    return AppTappable(
      onTap: () => unawaited(context.push(kQuantumSafeStorageRoute)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            AppIcon(
              AppIcons.postQuantum,
              size: 16,
              color: context.colors.icon.regular,
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Text(
                '${context.l10n.poolQuantumSafe}: ${homeBreakdownAmount(total, privacyModeEnabled: hidden)}',
                style: AppTypography.bodySmall.copyWith(
                  color: context.colors.text.primary,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              context.l10n.postQuantumOpen,
              style: AppTypography.bodySmall.copyWith(
                color: context.colors.text.accent,
              ),
            ),
            const AppIcon(AppIcons.chevronForward, size: 16),
          ],
        ),
      ),
    );
  }
}

class PostQuantumHomeBanner extends ConsumerWidget {
  const PostQuantumHomeBanner({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!homeShowsQuantumSafe(ref) ||
        (homeQuantumSafeTotal(ref) ?? BigInt.zero) > BigInt.zero) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: AppTappable(
        onTap: () => unawaited(context.push(kQuantumSafeStorageRoute)),
        child: Container(
          key: const ValueKey('post_quantum_home_banner'),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: BoxDecoration(
            color: context.colors.surface.card,
            borderRadius: BorderRadius.circular(12),
            boxShadow: appSurfaceShadow(context.colors),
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
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.l10n.postQuantumLive,
                      style: AppTypography.labelMedium.copyWith(
                        color: context.colors.text.accent,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      context.l10n.postQuantumLiveBody,
                      style: AppTypography.bodySmall.copyWith(
                        color: context.colors.text.secondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
