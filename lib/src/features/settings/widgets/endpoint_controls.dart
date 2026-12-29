import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../../core/feedback/app_haptics.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_icon.dart';

class EndpointTabButton extends StatelessWidget {
  const EndpointTabButton({
    super.key,
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final String icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final labelStyle = selected
        ? AppTypography.bodyMediumStrong
        : AppTypography.bodyMedium;
    final content = Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.xxs,
        vertical: 2,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AppIcon(icon, size: 16, color: colors.icon.accent),
          const SizedBox(width: AppSpacing.xxs),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: labelStyle.copyWith(color: colors.text.accent),
            ),
          ),
        ],
      ),
    );

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: selected ? content : Opacity(opacity: 0.5, child: content),
      ),
    );
  }
}

/// One side of the list / custom toggle (same shape as the import
/// birthday mode tabs).
class MobileEndpointModeTab extends StatelessWidget {
  const MobileEndpointModeTab({
    required this.iconName,
    required this.label,
    required this.selected,
    required this.onTap,
    this.alignment = Alignment.center,
    super.key,
  });

  final String iconName;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Alignment alignment;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final color = selected
        ? colors.text.accent
        : colors.text.accent.withValues(alpha: 0.5);
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          if (!selected) unawaited(AppHaptics.selection());
          onTap();
        },
        child: Align(
          alignment: alignment,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.xxs,
              vertical: 2,
            ),
            child: SizedBox(
              height: 28,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AppIcon(iconName, size: AppIconSize.medium, color: color),
                  const SizedBox(width: AppSpacing.xxs),
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style:
                          (selected
                                  ? AppTypography.bodyMediumStrong
                                  : AppTypography.bodyMedium)
                              .copyWith(color: color),
                    ),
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

class EndpointPresetCard extends StatelessWidget {
  const EndpointPresetCard({
    required this.label,
    required this.detailLabel,
    required this.isCurrent,
    required this.isSelected,
    required this.onTap,
    super.key,
  });

  final String label;
  final String? detailLabel;

  /// Currently applied endpoint (`current.effectivePresetId`).
  final bool isCurrent;

  /// Pending user selection (`_selectedPresetId`).
  final bool isSelected;

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final bordered = isCurrent || isSelected;
    // Current card demotes to the regular border while a different row is
    // the pending selection.
    final borderColor = isCurrent && !isSelected
        ? colors.border.regular
        : colors.border.strong;

    return MouseRegion(
      cursor: onTap == null
          ? SystemMouseCursors.basic
          : SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 40),
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.xs,
            AppSpacing.xxs,
            AppSpacing.s,
            AppSpacing.xxs,
          ),
          decoration: BoxDecoration(
            color: colors.background.ground,
            borderRadius: BorderRadius.circular(AppRadii.medium),
            boxShadow: bordered
                ? _selectedPresetCardShadow(colors)
                : _presetCardShadow(colors),
          ),
          foregroundDecoration: bordered
              ? BoxDecoration(
                  borderRadius: BorderRadius.circular(AppRadii.medium),
                  border: Border.all(
                    color: borderColor,
                    width: 2,
                    strokeAlign: BorderSide.strokeAlignInside,
                  ),
                )
              : null,
          child: Row(
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.xs,
                    vertical: AppSpacing.xxs,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        label,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.labelMedium.copyWith(
                          color: colors.text.accent,
                          fontWeight: isCurrent
                              ? FontWeight.w600
                              : FontWeight.w500,
                        ),
                      ),
                      if (detailLabel != null) ...[
                        const SizedBox(height: 2),
                        Text(
                          detailLabel!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypography.labelMedium.copyWith(
                            color: isCurrent
                                ? colors.text.accent
                                : colors.text.secondary,
                            fontWeight: FontWeight.w400,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              _PresetIndicator(isCurrent: isCurrent),
            ],
          ),
        ),
      ),
    );
  }
}

List<BoxShadow> _presetCardShadow(AppColors colors) {
  return [
    BoxShadow(color: colors.shadows.subtle, blurRadius: 0.5),
    BoxShadow(
      color: colors.shadows.subtle,
      offset: const Offset(0, 2),
      blurRadius: 2,
    ),
    BoxShadow(
      color: colors.shadows.subtle,
      offset: const Offset(0, 1),
      blurRadius: 1,
    ),
    BoxShadow(color: colors.shadows.subtle, blurRadius: 0.5),
  ];
}

List<BoxShadow> _selectedPresetCardShadow(AppColors colors) {
  return [
    BoxShadow(color: colors.shadows.subtle, blurRadius: 1),
    BoxShadow(
      color: colors.shadows.subtle,
      offset: const Offset(0, 2),
      blurRadius: 4,
    ),
    BoxShadow(
      color: colors.shadows.subtle,
      offset: const Offset(0, 1),
      blurRadius: 2,
    ),
    BoxShadow(color: colors.shadows.subtle, blurRadius: 1),
  ];
}

class _PresetIndicator extends StatelessWidget {
  const _PresetIndicator({required this.isCurrent});

  final bool isCurrent;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;

    return Container(
      width: 16,
      height: 16,
      decoration: BoxDecoration(
        color: isCurrent
            ? colors.background.inverse
            : colors.background.neutralSubtleOpacity,
        shape: BoxShape.circle,
      ),
      child: isCurrent
          ? Center(
              child: AppIcon(
                AppIcons.check,
                size: 12,
                color: colors.background.ground,
              ),
            )
          : null,
    );
  }
}
