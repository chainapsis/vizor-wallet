import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import '../layout/app_form_factor.dart';
import '../theme/app_theme.dart';
import 'app_icon.dart';

/// Shielded / Transparent pool badge — the icon-plus-label pair every surface
/// in the product uses to state which pool an address belongs to.
///
/// Shielded takes the crimson glyph; transparent takes the muted one. The
/// label uses secondary text by default. Emphasis brightens only the label.
///
/// It was promoted out of the payment request card when the Receive request
/// flow needed the same badge under its QR: two copies of a privacy label is
/// exactly the kind of drift that ends with the two surfaces disagreeing.
///
/// On mobile it matches the activity rows' pool line exactly: the icon
/// colours (`icon.brandCrimson`, `icon.muted`) and the 16px label at regular
/// weight.
class PoolBadge extends StatelessWidget {
  const PoolBadge({
    required this.isShielded,
    this.isQuantumSafe = false,
    this.label,
    this.emphasized = false,
    this.maxLines = 1,
    super.key,
  });

  final bool isShielded;
  final bool isQuantumSafe;
  final String? label;
  final bool emphasized;
  final int? maxLines;

  static const _mobile = kAppFormFactor == AppFormFactor.mobile;

  static final _labelStyle = _mobile
      ? AppTypography.labelLarge.copyWith(fontWeight: FontWeight.w400)
      : AppTypography.labelSmall;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final iconColor = _mobile
        ? (isShielded && !isQuantumSafe
              ? colors.icon.brandCrimson
              : colors.icon.muted)
        : (isShielded && !isQuantumSafe
              ? colors.text.brandCrimson
              : colors.text.secondary);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        AppIcon(
          isQuantumSafe
              ? AppIcons.postQuantum
              : isShielded
              ? AppIcons.shieldKeyhole
              : AppIcons.transparentBalance,
          size: AppIconSize.medium,
          color: iconColor,
        ),
        const SizedBox(width: AppSpacing.xxs),
        Flexible(
          child: Text(
            label ??
                (isQuantumSafe
                    ? context.l10n.poolQuantumSafe
                    : isShielded
                    ? context.l10n.poolShielded
                    : context.l10n.poolTransparent),
            maxLines: maxLines,
            overflow: maxLines == null
                ? TextOverflow.visible
                : TextOverflow.ellipsis,
            style: _labelStyle.copyWith(
              color: emphasized ? colors.text.accent : colors.text.secondary,
            ),
          ),
        ),
      ],
    );
  }
}
