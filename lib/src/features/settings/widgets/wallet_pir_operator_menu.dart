import 'package:flutter/material.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/mobile/mobile_surface_card.dart';

/// Keep the operator link separate from the list of selectable endpoints.
class WalletPirOperatorMenu extends StatefulWidget {
  const WalletPirOperatorMenu({
    required this.onOpen,
    required this.openFailed,
    super.key,
  });

  final VoidCallback? onOpen;
  final bool openFailed;

  @override
  State<WalletPirOperatorMenu> createState() => _WalletPirOperatorMenuState();
}

class _WalletPirOperatorMenuState extends State<WalletPirOperatorMenu> {
  bool _expanded = false;

  void _toggle() {
    setState(() => _expanded = !_expanded);
    if (!_expanded) return;
    // The last row can be just above the floating Update button.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_expanded) return;
      Scrollable.ensureVisible(
        context,
        alignment: 0.6,
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 180),
        curve: Curves.easeOut,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: Semantics(
            button: true,
            expanded: _expanded,
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                key: const ValueKey('wallet_pir_operators'),
                onTap: _toggle,
                borderRadius: BorderRadius.circular(AppRadii.full),
                child: Container(
                  constraints: const BoxConstraints(minHeight: 44),
                  padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          l.settingsPirOperators,
                          style: AppTypography.labelMedium.copyWith(
                            color: colors.text.secondary,
                          ),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.xxs),
                      RotatedBox(
                        quarterTurns: _expanded ? 3 : 1,
                        child: AppIcon(
                          AppIcons.chevronForward,
                          size: 16,
                          color: colors.icon.muted,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        if (_expanded) ...[
          _RepositoryCard(onOpen: widget.onOpen),
          if (widget.openFailed)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.xs),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  l.settingsPirConfigOpenFailed,
                  style: AppTypography.bodySmall.copyWith(
                    color: colors.text.destructive,
                  ),
                ),
              ),
            ),
        ],
      ],
    );
  }
}

class _RepositoryCard extends StatelessWidget {
  const _RepositoryCard({required this.onOpen});

  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    const mobile = kAppFormFactor == AppFormFactor.mobile;
    final colors = context.colors;
    final l = context.l10n;
    final radius = BorderRadius.circular(AppRadii.medium);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.background.ground,
        borderRadius: radius,
        boxShadow: mobile
            ? mobileSurfaceShadows(colors)
            : appSurfaceShadow(colors),
      ),
      child: Material(
        color: Colors.transparent,
        child: Semantics(
          link: true,
          enabled: onOpen != null,
          child: InkWell(
            key: const ValueKey('wallet_pir_share_server'),
            onTap: onOpen,
            borderRadius: radius,
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.s),
              child: Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: colors.background.brandCrimsonSubtle,
                      borderRadius: BorderRadius.circular(AppRadii.small),
                    ),
                    child: AppIcon(
                      AppIcons.endpoint,
                      size: 20,
                      color: colors.icon.brandCrimson,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.s),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          l.settingsPirSuggestServer,
                          style:
                              (mobile
                                      ? AppTypography.labelLarge
                                      : AppTypography.labelMedium)
                                  .copyWith(color: colors.text.accent),
                        ),
                        const SizedBox(height: AppSpacing.xxs),
                        Text(
                          l.settingsPirOpenOnGithub,
                          style: AppTypography.bodySmall.copyWith(
                            color: colors.text.secondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  AppIcon(
                    AppIcons.arrowTopRight,
                    size: 18,
                    color: colors.icon.muted,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
