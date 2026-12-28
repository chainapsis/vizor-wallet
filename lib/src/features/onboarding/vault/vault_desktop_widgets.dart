import 'package:flutter/widgets.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/vault_app_icon.dart';

class VaultDesktopBrand extends StatelessWidget {
  const VaultDesktopBrand({super.key});

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      const VaultAppIcon(size: 28),
      const SizedBox(width: AppSpacing.xs),
      Flexible(
        child: Text(
          'Vizor Vault', // l10n-ignore: product name
          style: AppTypography.bodyMediumStrong.copyWith(
            color: context.colors.text.primary,
          ),
        ),
      ),
    ],
  );
}

/// Leave the onboarding toolbar to the back link on small panes.
class VaultDesktopBrandOverlay extends StatelessWidget {
  const VaultDesktopBrandOverlay({super.key});

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (_, space) =>
        space.maxWidth < 560 || MediaQuery.textScalerOf(context).scale(14) > 21
        ? const SizedBox.shrink()
        : const IgnorePointer(
            child: Align(
              alignment: Alignment.topRight,
              child: Padding(
                padding: EdgeInsets.only(top: 10, right: AppSpacing.md),
                child: VaultDesktopBrand(),
              ),
            ),
          ),
  );
}

class VaultDesktopHeading extends StatelessWidget {
  const VaultDesktopHeading({required this.title, this.description, super.key});

  final String title;
  final String? description;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(
        title,
        textAlign: TextAlign.center,
        style: AppTypography.displaySmall.copyWith(
          color: context.colors.text.primary,
        ),
      ),
      if (description case final text?) ...[
        const SizedBox(height: AppSpacing.s),
        Text(
          text,
          textAlign: TextAlign.center,
          style: AppTypography.bodyMedium.copyWith(
            color: context.colors.text.secondary,
          ),
        ),
      ],
    ],
  );
}
