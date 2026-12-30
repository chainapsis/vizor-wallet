import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_toast.dart';
import '../../../core/widgets/mobile/mobile_surface_card.dart';
import '../../../providers/network_upgrade_window_provider.dart';
import '../../../providers/rpc_endpoint_failover_provider.dart';
import '../../send/services/nu9_preparation_flow.dart';
import '../providers/nu9_preparation_provider.dart';

/// The carousel can lose its last item during a refresh. Keep the dialog
/// attached to Home and the re-entry guard alive across those updates.
final _homeActionsProvider = Provider((_) => _HomeActions());

class _HomeActions {
  bool _busy = false;

  Future<void> run(
    BuildContext context,
    WidgetRef ref,
    Nu9PreparationReminder reminder, {
    bool dismiss = false,
  }) async {
    if (_busy || !context.mounted) return;
    final latest = ref.read(nu9PreparationReminderProvider);
    if (latest.value != reminder) return;
    _busy = true;
    try {
      if (dismiss) {
        try {
          final saved = await reminder.dismissal.dismiss();
          if (!saved ||
              !context.mounted ||
              ref.read(nu9PreparationReminderProvider).value != reminder) {
            return;
          }
          final l10n = context.l10n;
          showAppToast(
            context,
            l10n.homeNu9Hidden,
            duration: const Duration(seconds: 5),
            action: AppToastAction(
              label: l10n.homeNu9Undo,
              onPressed: () async {
                try {
                  await reminder.dismissal.clear();
                  if (context.mounted) {
                    ref.invalidate(nu9PreparationReminderProvider);
                  }
                } catch (_) {
                  // Keep the saved deadline if preferences are unavailable.
                }
              },
            ),
          );
        } catch (_) {
          // A preference write failure must not interrupt the wallet.
        }
      } else {
        await showNu9Preparation(
          context: context,
          ref: ref,
          accountUuid: reminder.accountUuid,
        );
      }
    } finally {
      _busy = false;
      if (context.mounted) ref.invalidate(nu9PreparationReminderProvider);
    }
  }
}

Widget? watchNu9PreparationCard(BuildContext context, WidgetRef ref) {
  final state = ref.watch(nu9PreparationReminderProvider);
  final reminder = state.value;
  if (reminder == null) return null;
  // Riverpod retains the previous decision during a tip refresh. Keep its
  // place in the carousel only for the same eligible wallet. A tap always
  // checks the live branch and reloads the quote.
  if (state.isLoading) {
    final route = ref.watch(rpcEndpointFailoverProvider);
    if (ref.watch(nu9PreparationAccountProvider) != reminder.accountUuid ||
        route.current.networkName != reminder.dismissal.network ||
        !route.automaticReady ||
        route.automaticProvisional ||
        ref.watch(networkUpgradeWindowProvider).holdsTransactions) {
      return null;
    }
  }
  final actions = ref.read(_homeActionsProvider);
  return _Nu9PreparationCard(
    onOpen: () => actions.run(context, ref, reminder),
    onDismiss: () => actions.run(context, ref, reminder, dismiss: true),
  );
}

class _Nu9PreparationCard extends StatelessWidget {
  const _Nu9PreparationCard({required this.onOpen, required this.onDismiss});

  final VoidCallback onOpen;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    const mobile = kAppFormFactor == AppFormFactor.mobile;
    final colors = context.colors;
    final l10n = context.l10n;
    const bodyStyle = mobile
        ? AppTypography.bodyMedium
        : AppTypography.bodySmall;
    const cardKey = ValueKey('home_nu9_preparation');
    Widget action(
      String key,
      String label,
      VoidCallback onPressed,
      AppButtonVariant variant,
    ) {
      return IntrinsicWidth(
        child: AppButton(
          key: ValueKey(key),
          size: AppButtonSize.medium,
          variant: variant,
          height: mobile ? 44 : 36,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.s,
            vertical: AppSpacing.xxs,
          ),
          growWithContent: true,
          constrainContent: true,
          onPressed: onPressed,
          child: Text(label, textAlign: TextAlign.center),
        ),
      );
    }

    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.homeNu9Title,
                    style: AppTypography.headlineSmall.copyWith(
                      color: colors.text.primary,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xxs),
                  Text(
                    l10n.homeNu9HardwareBody,
                    style: bodyStyle.copyWith(color: colors.text.secondary),
                  ),
                ],
              ),
            ),
            const SizedBox(width: AppSpacing.xs),
            SvgPicture.asset(
              'assets/icons/consolidation-banner.svg',
              width: mobile ? 56 : 52,
              excludeFromSemantics: true,
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.s),
        Wrap(
          spacing: AppSpacing.xxs,
          runSpacing: AppSpacing.xxs,
          children: [
            action(
              'home_nu9_open',
              l10n.homeNu9Review,
              onOpen,
              AppButtonVariant.primary,
            ),
            action(
              'home_nu9_dismiss',
              l10n.homeNu9Hide,
              onDismiss,
              AppButtonVariant.ghost,
            ),
          ],
        ),
      ],
    );
    if (mobile) return MobileSurfaceCard(key: cardKey, child: content);
    return Container(
      key: cardKey,
      width: 396,
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: colors.background.ground,
        borderRadius: BorderRadius.circular(AppRadii.large),
      ),
      child: content,
    );
  }
}
