import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart' show Scaffold;
import 'package:flutter/widgets.dart';

import '../../layout/mobile/mobile_scroll_edge_fades.dart';
import '../../layout/mobile/mobile_top_nav.dart'
    show kMobilePageMargin, kMobileTopNavHeight;
import '../../theme/app_theme.dart';
import '../app_button.dart';
import '../app_icon.dart';

enum MobileTransactionProgressPhase { inProgress, pending, succeeded, failed }

const _sendingCircleColor = Color(0xFF2E3232);
const _successCircleColor = Color(0xFF00A460);
const _failureCircleColor = Color(0xFF9338A7);
const _statusIconColor = Color(0xFFFFFFFF);
const _statusCircleSize = 64.0;
const _statusIconSize = 32.0;
const _statusButtonWidth = 230.0;

const mobileTransactionProgressBackgroundImage = AssetImage(
  'assets/illustrations/mobile_send_status_background.webp',
);

/// Shared full-page presentation for a transaction being submitted.
///
/// The caller owns execution, copy, navigation, and haptics. This widget owns
/// only the common mobile TX-progress shell and its status animations.
class MobileTransactionProgressScreen extends StatelessWidget {
  const MobileTransactionProgressScreen({
    required this.phase,
    required this.title,
    required this.body,
    required this.canPop,
    this.onPopBlocked,
    this.primaryActionLabel,
    this.onPrimaryAction,
    this.secondaryActionLabel,
    this.onSecondaryAction,
    this.bodyMaxWidth = 223,
    this.bodyFooter,
    this.titleStyle,
    this.badgeCenterFraction,
    this.titleKey,
    this.bodyKey,
    this.statusBadgeKey,
    this.progressIconKey,
    this.successIconKey,
    this.failureIconKey,
    this.successRippleKey,
    this.primaryActionKey,
    this.secondaryActionKey,
    this.successBadge,
    super.key,
  });

  final MobileTransactionProgressPhase phase;
  final String title;
  final String body;
  final Widget? bodyFooter;
  final bool canPop;
  final VoidCallback? onPopBlocked;
  final String? primaryActionLabel;
  final VoidCallback? onPrimaryAction;
  final String? secondaryActionLabel;
  final VoidCallback? onSecondaryAction;
  final double? bodyMaxWidth;
  final TextStyle? titleStyle;

  /// A stable badge center within the area below the nav slot. When absent,
  /// center the complete message and buttons as a group.
  final double? badgeCenterFraction;
  final Key? titleKey;
  final Key? bodyKey;
  final Key? statusBadgeKey;
  final Key? progressIconKey;
  final Key? successIconKey;
  final Key? failureIconKey;
  final Key? successRippleKey;
  final Key? primaryActionKey;
  final Key? secondaryActionKey;
  final Widget? successBadge;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final titleColor = phase == MobileTransactionProgressPhase.failed
        ? colors.text.destructive
        : colors.text.accent;
    final showPrimary = primaryActionLabel != null && onPrimaryAction != null;
    final showSecondary =
        secondaryActionLabel != null && onSecondaryAction != null;

    return PopScope<void>(
      canPop: canPop,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) onPopBlocked?.call();
      },
      child: Scaffold(
        backgroundColor: colors.background.window,
        // The page fades paint the window color, which would band across the
        // engraving behind the content; the content scrolls without them.
        body: MobileScrollEdgeFades.off(
          child: Stack(
            fit: StackFit.expand,
            children: [
              const Positioned.fill(
                child: Image(
                  image: mobileTransactionProgressBackgroundImage,
                  fit: BoxFit.cover,
                  alignment: Alignment.topCenter,
                  excludeFromSemantics: true,
                ),
              ),
              SafeArea(
                child: Column(
                  children: [
                    // The Figma shell reserves the nav slot but hides its
                    // content while the transaction is in flight.
                    const SizedBox(height: kMobileTopNavHeight),
                    Expanded(
                      child: _ProgressContentViewport(
                        badgeCenterFraction: badgeCenterFraction,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: kMobilePageMargin,
                            vertical: AppSpacing.s,
                          ),
                          child: Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (phase ==
                                        MobileTransactionProgressPhase
                                            .succeeded &&
                                    successBadge != null)
                                  successBadge!
                                else
                                  MobileTransactionProgressBadge(
                                    phase: phase,
                                    badgeKey: statusBadgeKey,
                                    progressIconKey: progressIconKey,
                                    successIconKey: successIconKey,
                                    failureIconKey: failureIconKey,
                                    successRippleKey: successRippleKey,
                                  ),
                                const SizedBox(height: AppSpacing.xl),
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: AppSpacing.md,
                                  ),
                                  child: Column(
                                    children: [
                                      Text(
                                        title,
                                        key: titleKey,
                                        textAlign: TextAlign.center,
                                        style:
                                            (titleStyle ??
                                                    AppTypography.displayLarge)
                                                .copyWith(color: titleColor),
                                      ),
                                      const SizedBox(height: AppSpacing.s),
                                      LayoutBuilder(
                                        builder: (context, constraints) {
                                          final requestedWidth = bodyMaxWidth;
                                          final maxWidth =
                                              requestedWidth == null
                                              ? constraints.maxWidth
                                              : math.min(
                                                  requestedWidth,
                                                  constraints.maxWidth,
                                                );
                                          return ConstrainedBox(
                                            constraints: BoxConstraints(
                                              maxWidth: maxWidth,
                                            ),
                                            child: Text(
                                              body,
                                              key: bodyKey,
                                              textAlign: TextAlign.center,
                                              style: AppTypography
                                                  .bodyMediumStrong
                                                  .copyWith(
                                                    color: colors.text.primary,
                                                  ),
                                            ),
                                          );
                                        },
                                      ),
                                      if (bodyFooter != null) ...[
                                        const SizedBox(height: AppSpacing.s),
                                        bodyFooter!,
                                      ],
                                    ],
                                  ),
                                ),
                                const SizedBox(height: AppSpacing.xl),
                                SizedBox(
                                  width: _statusButtonWidth,
                                  child: showPrimary || showSecondary
                                      ? Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.stretch,
                                          children: [
                                            if (showPrimary)
                                              AppButton(
                                                key: primaryActionKey,
                                                onPressed: onPrimaryAction,
                                                expand: true,
                                                constrainContent: true,
                                                child: Text(
                                                  primaryActionLabel!,
                                                ),
                                              ),
                                            if (showPrimary && showSecondary)
                                              const SizedBox(
                                                height: AppSpacing.s,
                                              ),
                                            if (showSecondary)
                                              AppButton(
                                                key: secondaryActionKey,
                                                onPressed: onSecondaryAction,
                                                expand: true,
                                                constrainContent: true,
                                                variant: AppButtonVariant.ghost,
                                                child: Text(
                                                  secondaryActionLabel!,
                                                ),
                                              ),
                                          ],
                                        )
                                      : const SizedBox(
                                          height: AppButtonSizing.largeHeight,
                                        ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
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

/// Keeps the normal centered composition while allowing long status copy and
/// accessibility text to scroll on short viewports.
class _ProgressContentViewport extends StatelessWidget {
  const _ProgressContentViewport({
    required this.child,
    this.badgeCenterFraction,
  });
  final double? badgeCenterFraction;
  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => SingleChildScrollView(
      child: switch (badgeCenterFraction) {
        final fraction? => Padding(
          padding: EdgeInsets.only(
            top: math.max(
              0,
              constraints.maxHeight * fraction -
                  _statusCircleSize / 2 -
                  AppSpacing.s,
            ),
          ),
          child: child,
        ),
        null => ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          child: child,
        ),
      },
    ),
  );
}

class MobileTransactionProgressBadge extends StatefulWidget {
  const MobileTransactionProgressBadge({
    required this.phase,
    this.badgeKey,
    this.progressIconKey,
    this.successIconKey,
    this.failureIconKey,
    this.successRippleKey,
    this.successCircleColor,
    this.successRippleOpacity = 0.6,
    this.inProgressCircleColor,
    this.inProgressIconColor,
    this.terminalAnimationEnabled = true,
    super.key,
  });

  final MobileTransactionProgressPhase phase;
  final Key? badgeKey;
  final Key? progressIconKey;
  final Key? successIconKey;
  final Key? failureIconKey;
  final Key? successRippleKey;
  final Color? successCircleColor;
  final double successRippleOpacity;
  final Color? inProgressCircleColor;
  final Color? inProgressIconColor;

  /// Whether success/failure motion may start for the current terminal phase.
  /// The visual state still renders while terminal motion is deferred.
  final bool terminalAnimationEnabled;

  @override
  State<MobileTransactionProgressBadge> createState() =>
      _MobileTransactionProgressBadgeState();
}

class _MobileTransactionProgressBadgeState
    extends State<MobileTransactionProgressBadge>
    with TickerProviderStateMixin {
  late final AnimationController _ripple = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1950),
  );
  late final AnimationController _shake = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 500),
  );

  static const _pulseMaxSize = 1440.0;
  static const _shakeAmplitude = 20.0;

  @override
  void initState() {
    super.initState();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncTerminalAnimation();
  }

  @override
  void didUpdateWidget(covariant MobileTransactionProgressBadge oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.terminalAnimationEnabled) {
      _resetTerminalAnimations();
      return;
    }
    if (oldWidget.phase != widget.phase ||
        !oldWidget.terminalAnimationEnabled) {
      _startTerminalAnimation(widget.phase);
    }
  }

  void _startTerminalAnimation(MobileTransactionProgressPhase phase) {
    if (!widget.terminalAnimationEnabled ||
        (MediaQuery.maybeOf(context)?.disableAnimations ?? false)) {
      _resetTerminalAnimations();
      return;
    }
    switch (phase) {
      case MobileTransactionProgressPhase.succeeded:
        _ripple.forward(from: 0);
      case MobileTransactionProgressPhase.failed:
        _shake.forward(from: 0);
      case MobileTransactionProgressPhase.inProgress:
      case MobileTransactionProgressPhase.pending:
        break;
    }
  }

  void _syncTerminalAnimation() {
    if (!widget.terminalAnimationEnabled) {
      _resetTerminalAnimations();
      return;
    }
    final disabled = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    if (disabled) {
      _startTerminalAnimation(widget.phase);
      return;
    }
    switch (widget.phase) {
      case MobileTransactionProgressPhase.succeeded:
        if (_ripple.status == AnimationStatus.dismissed) {
          _ripple.forward();
        }
      case MobileTransactionProgressPhase.failed:
        if (_shake.status == AnimationStatus.dismissed) {
          _shake.forward();
        }
      case MobileTransactionProgressPhase.inProgress:
      case MobileTransactionProgressPhase.pending:
        break;
    }
  }

  void _resetTerminalAnimations() {
    _ripple
      ..stop()
      ..value = 0;
    _shake
      ..stop()
      ..value = 0;
  }

  @override
  void dispose() {
    _ripple.dispose();
    _shake.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final animationsDisabled =
        MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    final circleColor = switch (widget.phase) {
      MobileTransactionProgressPhase.inProgress ||
      MobileTransactionProgressPhase.pending =>
        widget.inProgressCircleColor ?? _sendingCircleColor,
      MobileTransactionProgressPhase.succeeded =>
        widget.successCircleColor ?? _successCircleColor,
      MobileTransactionProgressPhase.failed => _failureCircleColor,
    };
    final icon = switch (widget.phase) {
      MobileTransactionProgressPhase.inProgress ||
      MobileTransactionProgressPhase.pending => AppIcon(
        AppIcons.loader,
        key:
            widget.progressIconKey ??
            const ValueKey('mobile_transaction_progress_icon_loader'),
        size: _statusIconSize,
        color: widget.inProgressIconColor ?? _statusIconColor,
      ),
      MobileTransactionProgressPhase.succeeded => AppIcon(
        AppIcons.checkCircle,
        key:
            widget.successIconKey ??
            const ValueKey('mobile_transaction_progress_icon_success'),
        size: _statusIconSize,
        color: _statusIconColor,
      ),
      MobileTransactionProgressPhase.failed => AppIcon(
        AppIcons.warning,
        key:
            widget.failureIconKey ??
            const ValueKey('mobile_transaction_progress_icon_failed'),
        size: _statusIconSize,
        color: _statusIconColor,
      ),
    };

    return SizedBox(
      key: widget.badgeKey,
      width: _statusCircleSize,
      height: _statusCircleSize,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          AnimatedBuilder(
            animation: _ripple,
            builder: (context, _) {
              final showPulse =
                  widget.phase == MobileTransactionProgressPhase.succeeded;
              final t = _ripple.value;
              final pulseVisible = showPulse && t > 0 && t < 1;
              if (!pulseVisible) return const SizedBox.shrink();
              final pulseSize = lerpDouble(
                _statusCircleSize,
                _pulseMaxSize,
                Curves.easeOutBack.transform(t),
              )!;
              return IgnorePointer(
                child: _RippleCircle(
                  key:
                      widget.successRippleKey ??
                      const ValueKey(
                        'mobile_transaction_progress_success_ripple',
                      ),
                  size: pulseSize,
                  opacity: (1 - t) * widget.successRippleOpacity,
                ),
              );
            },
          ),
          AnimatedBuilder(
            animation: _shake,
            builder: (context, child) {
              final t = _shake.value;
              final dx = t <= 0 || t >= 1
                  ? 0.0
                  : math.sin(t * math.pi * 5) * _shakeAmplitude * (1 - t);
              return Transform.translate(
                key: const ValueKey(
                  'mobile_transaction_progress_failure_shake',
                ),
                offset: Offset(dx, 0),
                child: child,
              );
            },
            child: AnimatedContainer(
              duration: animationsDisabled
                  ? Duration.zero
                  : const Duration(milliseconds: 250),
              width: _statusCircleSize,
              height: _statusCircleSize,
              decoration: BoxDecoration(
                color: circleColor,
                shape: BoxShape.circle,
              ),
              child: Center(
                child: animationsDisabled
                    ? icon
                    : AnimatedSwitcher(
                        duration: const Duration(milliseconds: 250),
                        child: icon,
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _RippleCircle extends StatelessWidget {
  const _RippleCircle({required this.size, required this.opacity, super.key});

  final double size;
  final double opacity;

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: opacity.clamp(0.0, 1.0),
      child: OverflowBox(
        minWidth: size,
        maxWidth: size,
        minHeight: size,
        maxHeight: size,
        child: const DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: RadialGradient(
              colors: [Color(0x00FFFFFF), _successCircleColor],
            ),
          ),
        ),
      ),
    );
  }
}
