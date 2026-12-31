import 'package:flutter/widgets.dart';

import '../../theme/app_theme.dart';
import '../app_icon.dart';

/// Touch-sized list row used inside [MobileSurfaceCard]s — the Figma
/// `Content Line` pattern (361 wide on a 52 px pitch): leading icon or
/// avatar, label, optional trailing value, optional chevron or custom
/// trailing widget.
class MobileListRow extends StatelessWidget {
  const MobileListRow({
    required this.label,
    this.leading,
    this.labelBadge,
    this.value,
    this.valueBelowLabel = false,
    this.trailing,
    this.showChevron = false,
    this.onTap,
    this.enabled = true,
    this.labelColor,
    this.valueColor,
    this.chevronColor,
    this.chevronSize = AppIconSize.medium,
    this.minRowHeight = minHeight,
    this.textStyle,
    this.valueTextStyle,
    super.key,
  });

  static const minHeight = 52.0;

  final Widget? leading;
  final String label;

  /// Small badge rendered immediately after [label] (e.g. a "New" pill).
  final Widget? labelBadge;

  /// Overrides the default label color (e.g. destructive menu rows).
  final Color? labelColor;

  /// Overrides the default value color.
  final Color? valueColor;

  /// Overrides the default chevron color for screen-specific Figma variants.
  final Color? chevronColor;

  /// Chevron glyph size; the 16px medium icon unless a screen asks for more.
  final double chevronSize;

  /// Minimum row height. The default is the generic touch row; dense Figma
  /// lists can opt into their own pitch without changing every consumer.
  final double minRowHeight;

  /// Base text style for the label. Color is applied by [labelColor] /
  /// disabled state.
  final TextStyle? textStyle;

  /// Stack a full value below the label when truncating it would be misleading.
  final bool valueBelowLabel;

  /// Secondary value (e.g. current setting).
  final String? value;

  /// Base text style for [value]. Color is applied by enabled state.
  final TextStyle? valueTextStyle;

  /// Custom trailing widget; rendered after [value] and instead of the
  /// chevron when provided.
  final Widget? trailing;
  final bool showChevron;
  final VoidCallback? onTap;

  /// Disabled rows render muted and ignore taps — used for entries
  /// whose mobile flow hasn't shipped yet.
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final labelColor =
        this.labelColor ??
        (enabled ? colors.text.accent : colors.text.disabled);
    final valueColor =
        this.valueColor ??
        (enabled ? colors.text.secondary : colors.text.disabled);
    final labelTextStyle = textStyle ?? AppTypography.bodyMedium;
    final valueTextStyle = this.valueTextStyle ?? AppTypography.bodyMedium;

    final row = ConstrainedBox(
      constraints: BoxConstraints(minHeight: minRowHeight),
      child: Row(
        children: [
          if (leading != null) ...[
            leading!,
            const SizedBox(width: AppSpacing.s),
          ],
          // With a value, the value column owns the flexible space and
          // right-aligns against the chevron (an Expanded label next to
          // a loose Flexible value strands the value's unused allocation
          // at the row end, pulling short values off the right edge).
          // Rows with a value keep static labels; the label only gets
          // the truncating Expanded when it is the sole text.
          if (valueBelowLabel && value != null)
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    label,
                    style: labelTextStyle.copyWith(color: labelColor),
                  ),
                  Text(
                    value!,
                    style: valueTextStyle.copyWith(color: valueColor),
                  ),
                ],
              ),
            )
          else if (value != null) ...[
            Text(label, style: labelTextStyle.copyWith(color: labelColor)),
            if (labelBadge != null) ...[
              const SizedBox(width: AppSpacing.xxs),
              labelBadge!,
            ],
            const SizedBox(width: AppSpacing.xs),
            Expanded(
              child: Text(
                value!,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.right,
                style: valueTextStyle.copyWith(color: valueColor),
              ),
            ),
          ] else if (labelBadge != null)
            Expanded(
              child: Row(
                children: [
                  Flexible(
                    child: Text(
                      label,
                      overflow: TextOverflow.ellipsis,
                      style: labelTextStyle.copyWith(color: labelColor),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xxs),
                  labelBadge!,
                ],
              ),
            )
          else
            Expanded(
              child: Text(
                label,
                overflow: TextOverflow.ellipsis,
                style: labelTextStyle.copyWith(color: labelColor),
              ),
            ),
          if (trailing != null) ...[
            const SizedBox(width: AppSpacing.xs),
            trailing!,
          ] else if (showChevron) ...[
            const SizedBox(width: AppSpacing.xs),
            AppIcon(
              AppIcons.chevronForward,
              size: chevronSize,
              color: enabled
                  ? chevronColor ?? colors.icon.muted
                  : colors.icon.disabled,
            ),
          ],
        ],
      ),
    );

    if (onTap == null || !enabled) return row;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: row,
    );
  }
}
