import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../providers/wallet_pir_server_provider.dart';
import '../screens/wallet_pir_endpoint_screen.dart';
import 'settings_sub_option.dart';

/// Show the user's choice here. The destination also shows any temporary
/// replacement, which must never appear to be a new preference.
class WalletPirEndpointRow extends ConsumerWidget {
  const WalletPirEndpointRow({
    required this.enabled,
    required this.divider,
    super.key,
  });

  final bool enabled;
  final bool divider;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    const mobile = kAppFormFactor == AppFormFactor.mobile;
    final colors = context.colors;
    final l = context.l10n;
    final async = ref.watch(walletPirServerProvider);
    final state = async.value;
    final customOnly = ref.watch(walletPirCustomOnlyProvider);
    final summary = state == null
        ? (async.hasError ? l.settingsPirSettingsReadFailed : l.commonChecking)
        : customOnly
        ? (state.customServer == null
              ? l.settingsPirChooseServer
              : l.settingsPirCustomServer)
        : state.source == null
        ? state.activeBaseUrl ?? l.settingsPirUnavailable
        : state.automatic
        ? l.endpointAutomatic
        : state.customServer != null
        ? l.settingsPirCustomServer
        : state.selectedServer?.label ?? l.settingsPirChooseServer;
    const height = mobile ? 52.0 : 44.0;
    const gap = mobile ? AppSpacing.s : AppSpacing.xs;
    final title = Text(
      l.settingsPirEndpoint,
      style: AppTypography.labelLarge.copyWith(color: colors.text.accent),
    );
    final value = Text(
      summary,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: AppTypography.labelLarge.copyWith(
        color: mobile ? colors.text.secondary : colors.text.accent,
        fontWeight: mobile ? FontWeight.w400 : FontWeight.w500,
      ),
    );
    // On Testnet there is no Private queries toggle to nest this row under.
    Widget option({required Widget child}) => customOnly
        ? child
        : SettingsSubOption(
            indent: 20 + gap,
            lineX: mobile ? 10 : AppSpacing.xxs + 10,
            rowCenter: height / 2,
            child: child,
          );
    return option(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Material(
            color: Colors.transparent,
            child: InkWell(
              key: const ValueKey('settings_pir_endpoint_row'),
              borderRadius: BorderRadius.circular(AppRadii.small),
              onTap: enabled
                  ? () => context.push(WalletPirEndpointScreen.path)
                  : null,
              child: Container(
                constraints: const BoxConstraints(minHeight: height),
                padding: const EdgeInsets.symmetric(
                  horizontal: mobile ? 0 : AppSpacing.xxs,
                ),
                child: Row(
                  children: [
                    AppIcon(
                      AppIcons.endpoint,
                      size: 20,
                      color: colors.icon.muted,
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final labelSize = MediaQuery.textScalerOf(
                            context,
                          ).scale(AppTypography.labelLarge.fontSize!);
                          final stacked =
                              mobile || constraints.maxWidth < 16 * labelSize;
                          return stacked
                              ? Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [title, value],
                                )
                              : Row(
                                  children: [
                                    title,
                                    const SizedBox(width: AppSpacing.xs),
                                    Expanded(
                                      child: Align(
                                        alignment: Alignment.centerRight,
                                        child: value,
                                      ),
                                    ),
                                  ],
                                );
                        },
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xxs),
                    AppIcon(
                      AppIcons.chevronForward,
                      size: mobile ? 20 : 16,
                      color: colors.icon.accent,
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (divider)
            Padding(
              padding: const EdgeInsets.only(
                left: 20 + AppSpacing.xs,
                top: AppSpacing.xs,
              ),
              child: SizedBox(
                height: 1,
                child: ColoredBox(color: colors.border.subtle),
              ),
            ),
        ],
      ),
    );
  }
}
