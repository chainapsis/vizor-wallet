part of 'mobile_ironwood_migration_flow_screen.dart';

void _noopMigrationAction() {}

enum _MigrationBackdropGlow { positive, neutral }

class _MigrationPage extends StatelessWidget {
  const _MigrationPage({
    required this.navTitle,
    required this.child,
    this.bottom,
    this.contentGap = AppSpacing.sm,
    this.backgroundColor,
    this.navForegroundColor,
    this.onBack,
    this.scrollableContent = false,
    this.showBackButton = true,
    this.backdropGlow,
  });

  final String navTitle;
  final Widget child;
  final Widget? bottom;
  final double contentGap;
  final Color? backgroundColor;
  final Color? navForegroundColor;
  final VoidCallback? onBack;
  final bool scrollableContent;
  final bool showBackButton;
  final _MigrationBackdropGlow? backdropGlow;

  @override
  Widget build(BuildContext context) {
    final glow = backdropGlow;
    return Scaffold(
      backgroundColor: backgroundColor ?? context.colors.background.window,
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (glow != null)
            IgnorePointer(
              child: DecoratedBox(
                key: const ValueKey('mobile_ironwood_migration_backdrop_glow'),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: const [0.54, 0.88, 1],
                    colors: [
                      const Color(0x00000000),
                      switch (glow) {
                        // Figma nodes 7008:16312 and 7020:18141 use this
                        // currently unexposed green/200 primitive.
                        _MigrationBackdropGlow.positive => const Color(
                          0xFF00A460,
                        ).withValues(alpha: 0.27),
                        // Figma node 7020:39486 uses gray/454545 at 50%.
                        _MigrationBackdropGlow.neutral => const Color(
                          0xFF454545,
                        ).withValues(alpha: 0.34),
                      },
                      switch (glow) {
                        _MigrationBackdropGlow.positive => const Color(
                          0xFF00A460,
                        ).withValues(alpha: 0.4),
                        _MigrationBackdropGlow.neutral => const Color(
                          0xFF454545,
                        ).withValues(alpha: 0.5),
                      },
                    ],
                  ),
                ),
              ),
            ),
          SafeArea(
            child: Column(
              children: [
                MobileTopNav.back(
                  title: navTitle,
                  titleStyle: AppTypography.headlineSmall.copyWith(
                    color: navForegroundColor ?? context.colors.text.accent,
                  ),
                  foregroundColor: navForegroundColor,
                  onBack: showBackButton
                      ? onBack ?? _noopMigrationAction
                      : null,
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(
                      kMobilePageMargin,
                      0,
                      kMobilePageMargin,
                      AppSpacing.s,
                    ),
                    child: Column(
                      children: [
                        SizedBox(height: contentGap),
                        Expanded(
                          child: scrollableContent
                              ? LayoutBuilder(
                                  builder: (context, constraints) {
                                    return SingleChildScrollView(
                                      child: ConstrainedBox(
                                        constraints: BoxConstraints(
                                          minHeight: constraints.maxHeight,
                                        ),
                                        child: IntrinsicHeight(child: child),
                                      ),
                                    );
                                  },
                                )
                              : child,
                        ),
                        if (bottom != null) ...[
                          const SizedBox(height: AppSpacing.sm),
                          bottom!,
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MigrationModal extends StatelessWidget {
  const _MigrationModal({
    required this.background,
    required this.child,
    this.animateEntry = false,
  });

  final Widget background;
  final Widget child;
  final bool animateEntry;

  @override
  Widget build(BuildContext context) {
    final modal = MobileModalScaffold(
      title: '',
      showTitle: false,
      showClose: false,
      onClose: _noopMigrationAction,
      child: child,
    );
    return MobileModalOverlay(
      background: background,
      child: !animateEntry || MediaQuery.disableAnimationsOf(context)
          ? modal
          : TweenAnimationBuilder<double>(
              tween: Tween(begin: 1, end: 0),
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeOutCubic,
              builder: (context, progress, child) => Transform.translate(
                offset: Offset(0, 96 * progress),
                child: child,
              ),
              child: modal,
            ),
    );
  }
}

class _MigrationCard extends StatelessWidget {
  const _MigrationCard({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.md,
      ),
      decoration: BoxDecoration(
        color: context.colors.background.ground,
        borderRadius: BorderRadius.circular(AppRadii.large),
        border: Border.all(color: context.colors.border.subtle),
        boxShadow: mobileSurfaceShadows(context.colors),
      ),
      child: child,
    );
  }
}

class _MigrationIconTextRow extends StatelessWidget {
  const _MigrationIconTextRow({required this.icon, required this.text});

  final String icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AppIcon(icon, size: 20, color: context.colors.text.accent),
        const SizedBox(width: AppSpacing.s),
        Expanded(
          child: Text(
            text,
            style: AppTypography.bodyMedium.copyWith(
              color: context.colors.text.primary,
            ),
          ),
        ),
      ],
    );
  }
}

class _MigrationValueRow extends StatelessWidget {
  const _MigrationValueRow({
    required this.label,
    required this.value,
    this.emphasized = false,
    this.accented = false,
    this.icon,
  });

  final String? icon;
  final String label;
  final String value;
  final bool emphasized;
  final bool accented;

  @override
  Widget build(BuildContext context) {
    final style =
        (emphasized
                ? AppTypography.labelLarge
                : AppTypography.labelLarge.copyWith(
                    fontWeight: FontWeight.w400,
                  ))
            .copyWith(
              color: emphasized || accented
                  ? context.colors.text.accent
                  : context.colors.text.primary,
            );
    final labelText = Text(label, style: style);
    // Label and value share a line while they fit; with large text the value
    // wraps below the label rather than either being cut off.
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 20),
      child: Center(
        // Full width, so spaceBetween puts the value at the trailing edge.
        child: SizedBox(
          width: double.infinity,
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (icon == null)
                labelText
              else
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AppIcon(
                      icon!,
                      size: 20,
                      color: emphasized || accented
                          ? context.colors.text.accent
                          : context.colors.text.primary,
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Flexible(child: labelText),
                  ],
                ),
              Text(value, textAlign: TextAlign.end, style: style),
            ],
          ),
        ),
      ),
    );
  }
}
