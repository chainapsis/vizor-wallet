import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_tappable.dart';
import '../../../core/widgets/app_icon_hover_button.dart';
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
          await reminder.dismissal.dismiss();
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
    hardware: reminder.hardware,
    onOpen: () => actions.run(context, ref, reminder),
    onDismiss: () => actions.run(context, ref, reminder, dismiss: true),
  );
}

class _Nu9PreparationCard extends StatelessWidget {
  const _Nu9PreparationCard({
    required this.hardware,
    required this.onOpen,
    required this.onDismiss,
  });

  final bool hardware;
  final VoidCallback onOpen;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    const mobile = kAppFormFactor == AppFormFactor.mobile;
    final colors = context.colors;
    final l10n = context.l10n;
    final body = hardware ? l10n.homeNu9HardwareBody : l10n.homeNu9Body;
    final card = Container(
      key: const ValueKey('home_nu9_preparation'),
      width: mobile ? null : 396,
      decoration: BoxDecoration(
        color: mobile ? colors.surface.card : colors.background.ground,
        borderRadius: BorderRadius.circular(AppRadii.large),
        border: mobile ? Border.all(color: colors.border.regular) : null,
        boxShadow: mobile ? appSurfaceShadow(colors) : null,
      ),
      child: Row(
        children: [
          Expanded(
            child: AppTappable(
              key: const ValueKey('home_nu9_open'),
              onTap: onOpen,
              child: Padding(
                padding: const EdgeInsetsDirectional.only(
                  start: AppSpacing.sm,
                  top: AppSpacing.s,
                  bottom: AppSpacing.s,
                ),
                child: Row(
                  children: [
                    Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        color: colors.background.brandCrimsonSubtle,
                        borderRadius: BorderRadius.circular(AppRadii.xSmall),
                      ),
                      alignment: Alignment.center,
                      child: AppIcon(
                        AppIcons.coins,
                        size: 20,
                        color: colors.icon.brandCrimson,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.s),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            l10n.homeNu9Title,
                            maxLines: mobile ? null : 1,
                            overflow: mobile ? null : TextOverflow.ellipsis,
                            style: AppTypography.labelLarge.copyWith(
                              color: colors.text.accent,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: AppSpacing.xxs),
                          Text(
                            body,
                            maxLines: mobile ? null : 2,
                            overflow: mobile ? null : TextOverflow.ellipsis,
                            style: AppTypography.bodySmall.copyWith(
                              color: colors.text.secondary,
                            ),
                          ),
                          const SizedBox(height: AppSpacing.xxs),
                          Text(
                            l10n.sendConsolidateAction,
                            maxLines: mobile ? null : 1,
                            overflow: mobile ? null : TextOverflow.ellipsis,
                            style: AppTypography.labelMedium.copyWith(
                              color: colors.text.brandCrimson,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          AppIconHoverButton(
            key: const ValueKey('home_nu9_dismiss'),
            icon: AppIcons.cross,
            semanticLabel: l10n.commonClose,
            tooltip: l10n.commonClose,
            size: 44,
            iconSize: 16,
            iconColor: colors.icon.muted,
            onTap: onDismiss,
          ),
        ],
      ),
    );
    // Mobile cards grow with text. Desktop has a fixed-height page viewport.
    return mobile ? card : FittedBox(fit: BoxFit.scaleDown, child: card);
  }
}
