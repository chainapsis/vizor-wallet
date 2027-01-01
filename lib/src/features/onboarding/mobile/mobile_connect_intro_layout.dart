import 'package:zcash_wallet/src/core/l10n/l10n.dart';
import 'package:flutter/widgets.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/mobile/mobile_surface_card.dart';
import 'mobile_onboarding_scaffold.dart';

/// A titled group of numbered steps in the prepare card. Numbering continues
/// across groups.
class MobileConnectIntroStepGroup {
  const MobileConnectIntroStepGroup({required this.title, required this.steps});

  final String title;
  final List<String> steps;
}

/// Figma `Keystone 1` (4654:71439): the connect intro shared by the signer
/// flows — a first card the flow fills, then the numbered steps to prepare
/// both devices, and Continue to the scan.
class MobileConnectIntroLayout extends StatelessWidget {
  const MobileConnectIntroLayout({
    required this.progress,
    required this.title,
    required this.subtitle,
    required this.continueKey,
    required this.onContinue,
    required this.firstCardKey,
    required this.firstIconName,
    required this.firstTitle,
    required this.firstBody,
    required this.prepareCardKey,
    required this.stepGroups,
    this.onBack,
    this.preparationIcon,
    super.key,
  });

  final Widget? preparationIcon;
  final double progress;
  final VoidCallback? onBack;
  final String title;
  final String subtitle;
  final Key continueKey;
  final VoidCallback onContinue;
  final Key firstCardKey;
  final String firstIconName;
  final String firstTitle;
  final Widget firstBody;
  final Key prepareCardKey;
  final List<MobileConnectIntroStepGroup> stepGroups;

  @override
  Widget build(BuildContext context) {
    var nextIndex = 1;
    return MobileOnboardingStepScaffold(
      progress: progress,
      onBack: onBack,
      title: title,
      subtitle: subtitle,
      bottomArea: AppButton(
        key: continueKey,
        expand: true,
        onPressed: onContinue,
        trailing: const AppIcon(AppIcons.chevronForward),
        child: Text(context.l10n.commonContinue),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          MobileSurfaceCard(
            key: firstCardKey,
            cornerRadius: AppRadii.large,
            padding: const EdgeInsets.all(AppSpacing.sm + AppSpacing.xxs),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _SectionHeading(iconName: firstIconName, title: firstTitle),
                const SizedBox(height: AppSpacing.sm),
                firstBody,
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          MobileSurfaceCard(
            key: prepareCardKey,
            cornerRadius: AppRadii.large,
            padding: const EdgeInsets.all(AppSpacing.sm + AppSpacing.xxs),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _SectionHeading(
                  iconName: AppIcons.qr,
                  leading: preparationIcon,
                  title:
                      '2. ${context.l10n.keystonePrepareToConnectTitle}', // l10n-ignore: step number
                ),
                const SizedBox(height: AppSpacing.sm),
                for (final (groupIndex, group) in stepGroups.indexed) ...[
                  if (groupIndex > 0) const SizedBox(height: AppSpacing.sm),
                  _StepGroupHeading(group.title),
                  const SizedBox(height: AppSpacing.xxs),
                  for (final (i, step) in group.steps.indexed)
                    _NumberedStep(
                      index: nextIndex++,
                      text: step,
                      isFirstInGroup: i == 0,
                    ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Body text for the first intro card.
class MobileConnectIntroBody extends StatelessWidget {
  const MobileConnectIntroBody(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: AppTypography.bodyMedium.copyWith(
        color: context.colors.text.primary,
      ),
    );
  }
}

class _StepGroupHeading extends StatelessWidget {
  const _StepGroupHeading(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: AppTypography.bodyMediumStrong.copyWith(
        color: context.colors.text.accent,
      ),
    );
  }
}

class _NumberedStep extends StatelessWidget {
  const _NumberedStep({
    required this.index,
    required this.text,
    required this.isFirstInGroup,
  });

  final int index;
  final String text;
  final bool isFirstInGroup;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final style = AppTypography.bodyMedium.copyWith(color: colors.text.primary);
    return Padding(
      padding: EdgeInsets.only(top: isFirstInGroup ? 0 : AppSpacing.xxs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 20),
            child: Padding(
              padding: const EdgeInsets.only(right: AppSpacing.xxs),
              child: Text('$index.', style: style, softWrap: false),
            ),
          ),
          Expanded(child: Text(text, style: style)),
        ],
      ),
    );
  }
}

class _SectionHeading extends StatelessWidget {
  const _SectionHeading({
    required this.iconName,
    required this.title,
    this.leading,
  });

  final Widget? leading;
  final String iconName;
  final String title;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Row(
      children: [
        leading ?? AppIcon(iconName, size: 24, color: colors.icon.accent),
        const SizedBox(width: AppSpacing.xs),
        Expanded(
          child: Text(
            title,
            style: AppTypography.bodyLarge.copyWith(color: colors.text.accent),
          ),
        ),
      ],
    );
  }
}
