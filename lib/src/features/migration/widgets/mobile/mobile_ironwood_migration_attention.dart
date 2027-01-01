import 'dart:ui' show lerpDouble;

import 'package:flutter/widgets.dart';

import '../../../../core/l10n/l10n.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/theme/primitives.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/app_icon.dart';
import '../../models/mobile_ironwood_migration_attention_state.dart';

class MobileIronwoodMigrationAttentionSheetBody extends StatelessWidget {
  const MobileIronwoodMigrationAttentionSheetBody({
    required this.kind,
    required this.count,
    required this.onOpenMigration,
    required this.onLater,
    super.key,
  });

  final MobileIronwoodMigrationAttentionKind kind;
  final int count;
  final VoidCallback onOpenMigration;
  final VoidCallback onLater;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final title = switch (kind) {
      MobileIronwoodMigrationAttentionKind.signature =>
        context.l10n.migrationMobileAttentionSignatureSheet(count),
      MobileIronwoodMigrationAttentionKind.continueMigration =>
        context.l10n.migrationMobileAttentionContinueTitle,
      MobileIronwoodMigrationAttentionKind.proof =>
        context.l10n.migrationMobileAttentionProofTitle,
      MobileIronwoodMigrationAttentionKind.lateBroadcast =>
        context.l10n.migrationMobileAttentionLateTitle,
      MobileIronwoodMigrationAttentionKind.upgradeStopped =>
        context.l10n.commonMigrationStoppedByNetworkUpgrade,
    };
    final caution = switch (kind) {
      MobileIronwoodMigrationAttentionKind.lateBroadcast ||
      MobileIronwoodMigrationAttentionKind.upgradeStopped => true,
      _ => false,
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.base,
        AppSpacing.base,
        AppSpacing.base,
        AppSpacing.s,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppIcon(
            caution ? AppIcons.warningCircle : AppIcons.checkCircle,
            size: 48,
            color: caution ? colors.icon.warning : colors.icon.success,
          ),
          const SizedBox(height: AppSpacing.s),
          Text(
            title,
            textAlign: TextAlign.center,
            style: appSerifDisplayStyle(color: colors.text.accent),
          ),
          const SizedBox(height: AppSpacing.base),
          AppButton(
            expand: true,
            height: 50,
            onPressed: onOpenMigration,
            child: Text(
              kind == MobileIronwoodMigrationAttentionKind.upgradeStopped
                  ? context.l10n.migrationUpgradeStopMoveRemainingLabel
                  : context.l10n.migrationMobileAttentionOpen,
            ),
          ),
          const SizedBox(height: AppSpacing.s),
          AppButton(
            expand: true,
            height: 50,
            variant: AppButtonVariant.ghost,
            onPressed: onLater,
            child: Text(context.l10n.migrationMobileAttentionLater),
          ),
        ],
      ),
    );
  }
}

class MobileIronwoodMigrationBanner extends StatelessWidget {
  const MobileIronwoodMigrationBanner({
    required this.inProgress,
    required this.attentionKind,
    required this.actionNeededCount,
    required this.remainingText,
    required this.onTap,
    this.startLabel,
    this.preparing = false,
    this.waitingForConfirmation = false,
    super.key,
  });

  final bool inProgress;
  final bool preparing;
  final bool waitingForConfirmation;
  final MobileIronwoodMigrationAttentionKind? attentionKind;
  final int actionNeededCount;
  final String? remainingText;

  /// What the banner says before the first step, unless it is the usual.
  final String? startLabel;
  final VoidCallback onTap;

  bool get actionNeeded => attentionKind != null;

  @override
  Widget build(BuildContext context) {
    final label = actionNeeded
        ? switch (attentionKind!) {
            MobileIronwoodMigrationAttentionKind.signature =>
              context.l10n.migrationMobileBannerSignature(actionNeededCount),
            MobileIronwoodMigrationAttentionKind.continueMigration =>
              context.l10n.migrationMobileAttentionContinueTitle,
            MobileIronwoodMigrationAttentionKind.proof =>
              context.l10n.migrationMobileBannerProof,
            MobileIronwoodMigrationAttentionKind.lateBroadcast =>
              context.l10n.migrationMobileBannerLate,
            MobileIronwoodMigrationAttentionKind.upgradeStopped =>
              context.l10n.commonMigrationStopped,
          }
        : inProgress
        ? preparing
              ? context.l10n.migrationNextActionDetailPreparing
              : waitingForConfirmation
              ? context.l10n.commonWaitingForConfirmation
              : remainingText == null
              ? context.l10n.migrationStatusDefaultButton
              : context.l10n.migrationMobileBannerRemaining(remainingText!)
        : startLabel ?? context.l10n.commonMigrateToIronwood;
    final stopped =
        attentionKind == MobileIronwoodMigrationAttentionKind.upgradeStopped;
    return MobileMigrationBanner(
      tapKey: const ValueKey('mobile_home_ironwood_migration_banner'),
      label: label,
      mark: stopped
          ? MobileMigrationBannerMark.warning
          : actionNeeded
          ? null
          : inProgress
          ? MobileMigrationBannerMark.loader
          : MobileMigrationBannerMark.pulse,
      background: actionNeeded
          ? null
          : Image.asset(
              'assets/illustrations/'
              'ironwood_migration_home_card_background.webp',
              key: const ValueKey(
                'mobile_home_ironwood_migration_banner_background',
              ),
              fit: BoxFit.fill,
            ),
      highlighted: actionNeeded && !stopped,
      onTap: onTap,
    );
  }
}

/// What stands before a migration banner's label.
enum MobileMigrationBannerMark { pulse, loader, warning }

/// Home's way into a migration, whichever pool it leaves.
class MobileMigrationBanner extends StatefulWidget {
  const MobileMigrationBanner({
    required this.tapKey,
    required this.label,
    required this.mark,
    required this.onTap,
    this.background,
    this.highlighted = false,
    super.key,
  });

  final Key tapKey;
  final String label;
  final MobileMigrationBannerMark? mark;

  /// The picture that fades in behind the label.
  final Widget? background;

  /// Green, for a step that waits for the user.
  final bool highlighted;

  /// Null when there is nothing to open.
  final VoidCallback? onTap;

  @override
  State<MobileMigrationBanner> createState() => _MobileMigrationBannerState();
}

class _MobileMigrationBannerState extends State<MobileMigrationBanner>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1000),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant MobileMigrationBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.mark != widget.mark) _syncAnimation();
  }

  void _syncAnimation() {
    final animate =
        widget.mark == MobileMigrationBannerMark.pulse &&
        !(MediaQuery.maybeOf(context)?.disableAnimations ?? false);
    if (animate) {
      if (!_controller.isAnimating) _controller.repeat();
    } else {
      _controller
        ..stop()
        ..value = 0;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final label = widget.label;
    final mark = widget.mark;
    final background = widget.background;
    final contentColor = colors.text.homeCard;
    return Semantics(
      button: widget.onTap != null,
      label: label,
      child: GestureDetector(
        key: widget.tapKey,
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 52),
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: widget.highlighted
                ? const Color(0xFF00A460)
                : colors.background.homeCard,
            borderRadius: BorderRadius.circular(AppRadii.medium),
            border: Border.all(
              color: const Color(0xFFFFFFFF).withValues(alpha: 0.07),
            ),
          ),
          child: Stack(
            children: [
              if (background != null)
                Positioned.fill(
                  child: ShaderMask(
                    key: const ValueKey(
                      'mobile_home_ironwood_migration_banner_image_mask',
                    ),
                    blendMode: BlendMode.dstIn,
                    shaderCallback: (bounds) => const LinearGradient(
                      colors: [Color(0x0DFFFFFF), Color(0x8CFFFFFF)],
                    ).createShader(bounds),
                    child: background,
                  ),
                ),
              Container(
                constraints: const BoxConstraints(minHeight: 50),
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: AppSpacing.xs,
                ),
                child: Row(
                  children: [
                    if (mark == MobileMigrationBannerMark.warning) ...[
                      AppIcon(
                        AppIcons.warning,
                        key: const ValueKey(
                          'mobile_home_ironwood_migration_stopped_icon',
                        ),
                        size: 20,
                        color: colors.icon.warning,
                      ),
                      const SizedBox(width: AppSpacing.xs),
                    ],
                    if (mark == MobileMigrationBannerMark.loader ||
                        mark == MobileMigrationBannerMark.pulse) ...[
                      if (mark == MobileMigrationBannerMark.loader)
                        AppIcon(
                          AppIcons.loader,
                          key: const ValueKey(
                            'mobile_home_ironwood_migration_loader',
                          ),
                          size: 20,
                          color: contentColor,
                        )
                      else
                        AnimatedBuilder(
                          animation: _controller,
                          builder: (context, _) {
                            final timeline = _controller.value;
                            final rippleProgress = timeline <= 0.1
                                ? 0.0
                                : timeline >= 0.7
                                ? 1.0
                                : Curves.easeInOut.transform(
                                    (timeline - 0.1) / 0.6,
                                  );
                            final rippleSize = lerpDouble(
                              8,
                              56,
                              rippleProgress,
                            )!;
                            return SizedBox(
                              key: const ValueKey(
                                'mobile_home_ironwood_migration_blink',
                              ),
                              width: 16,
                              height: 16,
                              child: Stack(
                                clipBehavior: Clip.none,
                                children: [
                                  Positioned(
                                    left: (16 - rippleSize) / 2,
                                    top: (16 - rippleSize) / 2,
                                    child: Opacity(
                                      key: const ValueKey(
                                        'mobile_home_ironwood_migration_blink_ripple',
                                      ),
                                      opacity: 1 - rippleProgress,
                                      child: SizedBox(
                                        width: rippleSize,
                                        height: rippleSize,
                                        child: DecoratedBox(
                                          decoration: BoxDecoration(
                                            shape: BoxShape.circle,
                                            border: Border.all(
                                              color: GreenPrimitives.p200Dark,
                                              width: 2,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  const Positioned(
                                    left: 3,
                                    top: 3,
                                    width: 10,
                                    height: 10,
                                    child: DecoratedBox(
                                      decoration: BoxDecoration(
                                        gradient: RadialGradient(
                                          colors: [
                                            GreenPrimitives.p200Light,
                                            GreenPrimitives.p300Dark,
                                          ],
                                        ),
                                        shape: BoxShape.circle,
                                        boxShadow: [
                                          BoxShadow(
                                            color: GreenPrimitives.p300Dark,
                                            blurRadius: 4,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      SizedBox(
                        width: mark == MobileMigrationBannerMark.loader
                            ? AppSpacing.xxs
                            : AppSpacing.sm,
                      ),
                    ],
                    Expanded(
                      child: Text(
                        label,
                        style: AppTypography.labelLarge.copyWith(
                          color: contentColor,
                        ),
                      ),
                    ),
                    if (widget.onTap != null) ...[
                      const SizedBox(width: AppSpacing.xs),
                      AppIcon(
                        AppIcons.chevronForward,
                        size: 20,
                        color: contentColor,
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
