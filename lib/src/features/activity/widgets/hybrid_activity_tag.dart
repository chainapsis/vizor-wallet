import 'package:flutter/widgets.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_tooltip.dart';

/// Compact label alongside the payment's pool in Home and Activity.
class HybridActivityTag extends StatelessWidget {
  const HybridActivityTag({super.key});

  @override
  Widget build(BuildContext context) {
    final accent = context.colors.text.brandCrimson;
    return Padding(
      padding: const EdgeInsets.only(left: AppSpacing.xs),
      child: AppTooltip(
        message: context.l10n.hybridEncryptionTooltip,
        tapToShow: false,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(AppRadii.full),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
            child: Text(
              context.l10n.activityHybrid,
              semanticsLabel: context.l10n.hybridEncryption,
              maxLines: 1,
              style: AppTypography.labelSmall.copyWith(
                color: accent,
                fontSize: 11,
                height: 1.25,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
