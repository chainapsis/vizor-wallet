import 'package:flutter/widgets.dart';

import '../../../core/layout/app_form_factor.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_icon.dart';

/// Figma's trailing Home pool chip. Interaction belongs to the caller so the
/// Vault row and the independently enabled Shield action keep their behavior.
class HomePoolActionLabel extends StatelessWidget {
  const HomePoolActionLabel({
    required this.label,
    required this.color,
    this.isLoading = false,
    super.key,
  });

  final String label;
  final Color color;
  final bool isLoading;

  @override
  Widget build(BuildContext context) {
    const mobile = kAppFormFactor == AppFormFactor.mobile;
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 80),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: 4,
          vertical: mobile ? 12 : 4,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            Text(
              label,
              style: AppTypography.labelLarge.copyWith(
                color: color,
                fontWeight: FontWeight.w400,
                letterSpacing: mobile ? -0.04 : -0.06,
              ),
            ),
            const SizedBox(width: 4),
            AppIcon(
              isLoading ? AppIcons.loader : AppIcons.chevronForward,
              size: 16,
              color: color,
            ),
          ],
        ),
      ),
    );
  }
}
