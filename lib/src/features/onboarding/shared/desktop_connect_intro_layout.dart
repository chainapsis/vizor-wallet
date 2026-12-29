import 'package:zcash_wallet/src/core/l10n/l10n.dart';
import 'package:flutter/widgets.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';

/// A titled group of numbered steps; numbering continues across groups.
typedef DesktopConnectIntroStepGroup = ({String title, List<String> steps});

/// Desktop How to Connect pane shared by the signer flows: the title block,
/// an instructions panel whose first section the flow fills, the numbered
/// steps to prepare both devices, and the continue action.
class DesktopConnectIntroLayout extends StatelessWidget {
  const DesktopConnectIntroLayout({
    required this.title,
    required this.subtitle,
    required this.firstIconName,
    required this.firstTitle,
    required this.firstBody,
    required this.stepGroups,
    required this.continueLabel,
    required this.onContinue,
    this.preparationIcon,
    super.key,
  });

  final Widget? preparationIcon;
  final String title;
  final String subtitle;
  final String firstIconName;
  final String firstTitle;
  final Widget firstBody;
  final List<DesktopConnectIntroStepGroup> stepGroups;
  final String continueLabel;
  final VoidCallback onContinue;

  static const double _contentAreaWidth = 420;
  static const double _contentPaddingX = 12;
  static const double _contentPaddingY = 16;
  static const double _sectionGap = 32;
  static const double _buttonMinWidth = 196;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Expanded(
          child: Center(
            child: SizedBox(
              width: _contentAreaWidth,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: _contentPaddingX,
                  vertical: _contentPaddingY,
                ),
                child: Column(
                  children: [
                    Expanded(
                      child: Center(
                        child: SingleChildScrollView(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _TitleBlock(title: title, subtitle: subtitle),
                              const SizedBox(height: _sectionGap),
                              _InstructionsPanel(
                                firstIconName: firstIconName,
                                firstTitle: firstTitle,
                                firstBody: firstBody,
                                stepGroups: stepGroups,
                                preparationIcon: preparationIcon,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    AppButton(
                      onPressed: onContinue,
                      variant: AppButtonVariant.primary,
                      minWidth: _buttonMinWidth,
                      trailing: const AppIcon(AppIcons.chevronForward),
                      child: Text(continueLabel),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Body text for the first instructions section.
class DesktopConnectIntroBody extends StatelessWidget {
  const DesktopConnectIntroBody(this.text, {super.key});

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

class _TitleBlock extends StatelessWidget {
  const _TitleBlock({required this.title, required this.subtitle});

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Column(
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.center,
          child: Text(
            title,
            style: AppTypography.displayLarge.copyWith(
              fontFamily: 'Young Serif',
              fontWeight: FontWeight.w400,
              color: colors.text.accent,
            ),
            maxLines: 1,
            overflow: TextOverflow.visible,
            softWrap: false,
            textAlign: TextAlign.center,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          subtitle,
          style: AppTypography.bodyMedium.copyWith(color: colors.text.primary),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }
}

class _InstructionsPanel extends StatelessWidget {
  const _InstructionsPanel({
    required this.firstIconName,
    required this.firstTitle,
    required this.firstBody,
    required this.stepGroups,
    this.preparationIcon,
  });

  final Widget? preparationIcon;
  final String firstIconName;
  final String firstTitle;
  final Widget firstBody;
  final List<DesktopConnectIntroStepGroup> stepGroups;

  static const double _minHeight = 392;
  static const _radius = BorderRadius.all(Radius.circular(24));

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.appTheme == AppThemeData.dark;
    final fill = isDark ? colors.background.base : colors.background.ground;

    return Container(
      width: double.infinity,
      constraints: const BoxConstraints(minHeight: _minHeight),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.md,
      ),
      decoration: BoxDecoration(
        color: fill,
        borderRadius: _radius,
        boxShadow: [
          BoxShadow(color: colors.shadows.subtle, blurRadius: 1),
          BoxShadow(
            color: colors.shadows.subtle,
            offset: const Offset(0, 1),
            blurRadius: 2,
          ),
          BoxShadow(
            color: colors.shadows.subtle,
            offset: const Offset(0, 2),
            blurRadius: 4,
          ),
          BoxShadow(color: colors.shadows.subtle, blurRadius: 1),
        ],
      ),
      child: Column(
        children: [
          _InstructionSection(
            iconName: firstIconName,
            stepNumber: 1,
            title: firstTitle,
            action: firstBody,
          ),
          const SizedBox(height: AppSpacing.md),
          const _Divider(),
          const SizedBox(height: AppSpacing.md),
          _InstructionSection(
            iconName: AppIcons.qr,
            leading: preparationIcon,
            stepNumber: 2,
            title: context.l10n.keystonePrepareToConnectTitle,
            action: _ConnectionSteps(stepGroups),
          ),
        ],
      ),
    );
  }
}

class _Divider extends StatelessWidget {
  const _Divider();

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: context.colors.border.regular,
        borderRadius: BorderRadius.circular(AppRadii.small),
      ),
      child: const SizedBox(height: 1, width: double.infinity),
    );
  }
}

class _InstructionSection extends StatelessWidget {
  const _InstructionSection({
    required this.iconName,
    required this.stepNumber,
    required this.title,
    this.leading,
    required this.action,
  });

  final Widget? leading;
  final String iconName;
  final int stepNumber;
  final String title;
  final Widget action;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.xxs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _InstructionHeader(
            iconName: iconName,
            stepNumber: stepNumber,
            title: title,
            leading: leading,
          ),
          const SizedBox(height: AppSpacing.sm),
          action,
        ],
      ),
    );
  }
}

class _InstructionHeader extends StatelessWidget {
  const _InstructionHeader({
    required this.iconName,
    required this.stepNumber,
    required this.title,
    this.leading,
  });

  final Widget? leading;
  final String iconName;
  final int stepNumber;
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
            '$stepNumber. $title',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTypography.bodyLarge.copyWith(
              color: colors.text.accent,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}

class _ConnectionSteps extends StatelessWidget {
  const _ConnectionSteps(this.groups);

  final List<DesktopConnectIntroStepGroup> groups;

  @override
  Widget build(BuildContext context) {
    final startIndices = <int>[];
    var next = 1;
    for (final group in groups) {
      startIndices.add(next);
      next += group.steps.length;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (i, group) in groups.indexed) ...[
          if (i > 0) const SizedBox(height: AppSpacing.sm),
          _ConnectionStepGroup(
            title: group.title,
            startIndex: startIndices[i],
            steps: group.steps,
          ),
        ],
      ],
    );
  }
}

const _markerWidth = 15.0;
const _markerGap = 6.0;

class _ConnectionStepGroup extends StatelessWidget {
  const _ConnectionStepGroup({
    required this.title,
    required this.startIndex,
    required this.steps,
  });

  final String title;
  final int startIndex;
  final List<String> steps;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: AppTypography.bodyMediumStrong.copyWith(
            color: context.colors.text.accent,
          ),
        ),
        const SizedBox(height: AppSpacing.xxs),
        for (var i = 0; i < steps.length; i++)
          _ConnectionStepRow(
            index: startIndex + i,
            text: steps[i],
            isFirstInGroup: i == 0,
          ),
      ],
    );
  }
}

class _ConnectionStepRow extends StatelessWidget {
  const _ConnectionStepRow({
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
          SizedBox(
            width: _markerWidth,
            child: Text('$index.', style: style, textAlign: TextAlign.right),
          ),
          const SizedBox(width: _markerGap),
          Expanded(child: Text(text, style: style)),
        ],
      ),
    );
  }
}
