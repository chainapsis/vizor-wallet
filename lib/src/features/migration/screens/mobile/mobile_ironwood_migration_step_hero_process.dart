part of 'mobile_ironwood_migration_flow_screen.dart';

class _MobilePoolMigrationHero extends StatelessWidget {
  const _MobilePoolMigrationHero({
    required this.source,
    required this.amount,
    required this.profilePictureId,
  });

  /// The name of the pool the funds leave.
  final String source;

  /// The amount with its ticker, already masked in privacy mode.
  final String amount;
  final String profilePictureId;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadii.xLarge),
      child: ColoredBox(
        color: colors.background.ground,
        // At least the drawn height, so larger text pushes the rows apart.
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 172),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Stack(
                  children: [
                    Row(
                      children: [
                        AppProfilePicture(
                          profilePictureId: profilePictureId,
                          size: AppProfilePictureSize.navLarge,
                        ),
                        Expanded(
                          child: Transform.translate(
                            offset: const Offset(0, 5),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Container(
                                    key: const ValueKey(
                                      'mobile_ironwood_legacy_connection_line',
                                    ),
                                    height: 3,
                                    decoration: BoxDecoration(
                                      color: colors.border.medium,
                                      borderRadius: BorderRadius.circular(2),
                                    ),
                                  ),
                                ),
                                DecoratedBox(
                                  decoration: ShapeDecoration(
                                    color: colors.icon.success,
                                    shape: const RoundedRectangleBorder(
                                      borderRadius: BorderRadius.all(
                                        Radius.circular(AppRadii.xSmall),
                                      ),
                                    ),
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: AppSpacing.xs,
                                      vertical: AppSpacing.xxs,
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        AppIcon(
                                          AppIcons.shieldKeyhole,
                                          size: 20,
                                          color: colors.icon.inverse,
                                        ),
                                        const SizedBox(width: AppSpacing.xxs),
                                        Text(
                                          context.l10n.migrationStageMigration,
                                          style: AppTypography.bodyMediumStrong
                                              .copyWith(
                                                color: colors.text.inverse,
                                              ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                Expanded(
                                  child: Container(
                                    key: const ValueKey(
                                      'mobile_ironwood_target_connection_line',
                                    ),
                                    height: 3,
                                    decoration: BoxDecoration(
                                      color: colors.icon.success,
                                      borderRadius: BorderRadius.circular(2),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        AppProfilePicture(
                          profilePictureId: profilePictureId,
                          size: AppProfilePictureSize.navLarge,
                        ),
                      ],
                    ),
                    Positioned(
                      left: 32,
                      top: 17,
                      child: _MigrationConnectionDot(
                        key: ValueKey('mobile_ironwood_legacy_connection_dot'),
                        color: colors.border.medium,
                      ),
                    ),
                    Positioned(
                      right: 32,
                      top: 17,
                      child: _MigrationConnectionDot(
                        key: ValueKey('mobile_ironwood_target_connection_dot'),
                        color: colors.icon.success,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.s),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            context.l10n.migrationPoolLegacy,
                            style: AppTypography.labelLarge.copyWith(
                              color: colors.text.muted,
                            ),
                          ),
                          Text(
                            source,
                            style: AppTypography.labelLarge.copyWith(
                              color: colors.text.accent,
                            ),
                          ),
                          Text(
                            amount,
                            style: AppTypography.labelLarge.copyWith(
                              color: colors.text.accent,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            context.l10n.migrationPoolIronwood,
                            style: AppTypography.labelLarge.copyWith(
                              color: colors.text.positiveStrong,
                            ),
                          ),
                          Text(
                            amount,
                            style: AppTypography.labelLarge.copyWith(
                              color: colors.text.accent,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _MigrationConnectionDot extends StatelessWidget {
  const _MigrationConnectionDot({required this.color, super.key});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 16,
      height: 16,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        border: Border.all(color: context.colors.background.ground, width: 3),
      ),
    );
  }
}

class _MobileMigrationProcessCard extends StatelessWidget {
  const _MobileMigrationProcessCard();

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Column(
      children: [
        _MobileReviewCard(
          surfaceKey: const ValueKey('mobile_ironwood_process_surface'),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm,
            vertical: AppSpacing.base,
          ),
          borderRadius: 24,
          showShadow: false,
          child: Column(
            children: [
              _ProcessRow(
                number: 1,
                title: context.l10n.migrationMobileProcessChooseTitle,
                body: context.l10n.migrationMobileProcessChooseBody,
              ),
              SizedBox(height: AppSpacing.sm),
              _ProcessRow(
                number: 2,
                title: context.l10n.migrationMobileProcessPrepareTitle,
                body: context.l10n.migrationMobileProcessPrepareBody,
              ),
              SizedBox(height: AppSpacing.sm),
              _ProcessRow(
                number: 3,
                title: context.l10n.migrationMobileProcessMoveTitle,
                body: context.l10n.migrationMobileProcessMoveBody,
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.s),
        DecoratedBox(
          key: const ValueKey('mobile_ironwood_spend_surface'),
          decoration: BoxDecoration(
            color: colors.background.homeCard,
            borderRadius: BorderRadius.circular(24),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.sm,
              vertical: AppSpacing.md,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const AppIcon(
                  AppIcons.wallet,
                  size: 20,
                  color: Color(0xFF00A460),
                ),
                const SizedBox(width: AppSpacing.s),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        context.l10n.migrationMobileProcessSpendTitle,
                        style: AppTypography.labelLarge.copyWith(
                          color: colors.text.homeCard,
                        ),
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        context.l10n.migrationMobileProcessSpendBody,
                        style: AppTypography.bodyMedium.copyWith(
                          color: colors.text.homeCard,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _ProcessRow extends StatelessWidget {
  const _ProcessRow({
    required this.number,
    required this.title,
    required this.body,
  });

  final int number;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        DecoratedBox(
          key: ValueKey('mobile_ironwood_process_step_$number'),
          decoration: BoxDecoration(
            color: colors.background.neutralSubtleOpacity,
            shape: BoxShape.circle,
          ),
          child: SizedBox.square(
            dimension: 24,
            child: Center(
              child: Text(
                '$number',
                style: AppTypography.labelLarge.copyWith(
                  color: colors.text.secondary,
                  fontWeight: FontWeight.w400,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: AppSpacing.s),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: AppTypography.labelLarge.copyWith(
                  color: colors.text.accent,
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                body,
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
