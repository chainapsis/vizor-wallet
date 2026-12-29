import 'package:flutter/widgets.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_icon.dart';

/// Shared import and hardware picker visuals. The button owns semantics.
class MethodSelectionCardContent extends StatelessWidget {
  const MethodSelectionCardContent({
    required this.iconName,
    required this.title,
    required this.description,
    required this.iconRadius,
    required this.singleLine,
    this.iconKey,
    super.key,
  });

  final String iconName;
  final String title;
  final String description;
  final double iconRadius;
  final bool singleLine;
  final Key? iconKey;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Row(
      children: [
        Container(
          key: iconKey,
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: colors.background.inverse,
            borderRadius: BorderRadius.circular(iconRadius),
          ),
          alignment: Alignment.center,
          child: AppIcon(
            iconName,
            size: AppIconSize.large,
            color: colors.icon.inverse,
          ),
        ),
        const SizedBox(width: AppSpacing.s),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                maxLines: singleLine ? 1 : null,
                overflow: singleLine ? TextOverflow.ellipsis : null,
                style: AppTypography.labelLarge.copyWith(
                  color: colors.text.accent,
                ),
              ),
              const SizedBox(height: AppSpacing.xxs),
              Text(
                description,
                maxLines: singleLine ? 1 : null,
                overflow: singleLine ? TextOverflow.ellipsis : null,
                style: AppTypography.bodyMedium.copyWith(
                  color: colors.text.secondary,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
