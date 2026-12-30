import 'dart:ui' as ui;
import 'package:flutter/material.dart' show Scaffold, TooltipState;
import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';
import '../../../core/config/network_config.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/layout/app_desktop_shell.dart';
import '../../../core/layout/app_main_sidebar.dart';
import '../../../core/layout/mobile/mobile_top_nav.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_tappable.dart';
import '../../../core/widgets/app_tooltip.dart';
import '../../../core/widgets/mobile/mobile_surface_card.dart';
import '../../home/widgets/home_nu8_background.dart';
import 'post_quantum_vault_background.dart';

const _mobile = kAppFormFactor == AppFormFactor.mobile;
const _paneToolbarHeight = 48.0;

/// Shared app-content shell. The mobile route remains a full-screen stack push,
/// so its native edge-swipe back gesture and the originating tab survive.
class PostQuantumPageShell extends StatelessWidget {
  const PostQuantumPageShell({
    required this.child,
    this.title = '',
    this.background,
    this.windowBackground,
    this.mobileTopInset = 0,
    super.key,
  }) : assert(background == null || windowBackground == null);
  final Widget child;

  /// Confined to the content pane on desktop (the animated vault).
  final Widget? background;

  /// Extends behind the toolbar and desktop sidebar.
  final Widget? windowBackground;
  final double mobileTopInset;
  final String title;
  @override
  Widget build(BuildContext context) {
    void back() {
      if (context.canPop()) context.pop();
    }

    Widget backed(Widget contents, Widget? layer) => layer == null
        ? contents
        : Stack(fit: StackFit.expand, children: [layer, contents]);
    if (_mobile) {
      return Scaffold(
        backgroundColor: context.colors.background.window,
        body: backed(
          SafeArea(
            child: Column(
              children: [
                if (mobileTopInset > 0) SizedBox(height: mobileTopInset),
                MobileTopNav.back(title: title, onBack: back),
                Expanded(child: child),
              ],
            ),
          ),
          windowBackground ?? background,
        ),
      );
    }
    return AppDesktopShell(
      background: windowBackground,
      sidebar: const AppMainSidebar(),
      pane: AppDesktopPane(
        padding: EdgeInsets.zero,
        child: backed(
          Column(
            children: [
              const AppPaneToolbar(
                height: _paneToolbarHeight,
                backLinkMinWidth: 60,
              ),
              Expanded(child: child),
            ],
          ),
          background,
        ),
      ),
    );
  }
}

class PostQuantumIntroView extends StatelessWidget {
  const PostQuantumIntroView({
    this.onContinue,
    this.onAbout,
    this.about = false,
    super.key,
  });

  final VoidCallback? onContinue, onAbout;
  final bool about;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n, c = context.colors;
    final title = about ? l.quantumSafeStorageTitle : l.postQuantumUpgrade;
    final points = _VaultPoints(about: about);
    final headingStyle = _mobile
        ? AppTypography.displayLarge.copyWith(fontSize: 36, height: 1)
        : AppTypography.headlineLarge;

    final content = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!_mobile) ...[
          Text(
            title,
            style: AppTypography.bodyMedium.copyWith(color: c.text.secondary),
          ),
          const SizedBox(height: AppSpacing.s),
        ],
        SizedBox(
          width: _mobile
              ? 227
              : about
              ? 304
              : 270,
          child: Text(
            about ? l.quantumSafeStorageHowItWorks : l.quantumVaultEmptyTitle,
            textAlign: TextAlign.center,
            style: headingStyle.copyWith(color: c.text.accent),
          ),
        ),
        SizedBox(
          height: _mobile
              ? (about ? AppSpacing.lg : AppSpacing.base)
              : (about ? AppSpacing.base : 36),
        ),
        if (about)
          points
        else ...[
          MobileSurfaceCard(
            cornerRadius: AppRadii.large,
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.s,
              AppSpacing.md,
              _mobile ? AppSpacing.xxs : AppSpacing.s,
              AppSpacing.md,
            ),
            shadows: appSurfaceShadow(c),
            child: points,
          ),
          SizedBox(height: _mobile ? AppSpacing.base : AppSpacing.md),
          Text(
            l.quantumVaultEmptyPublic,
            textAlign: TextAlign.center,
            style: AppTypography.bodyMedium.copyWith(color: c.text.secondary),
          ),
        ],
      ],
    );

    return PostQuantumPageShell(
      title: title,
      windowBackground: const HomeNu8Background(),
      mobileTopInset: 2,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: _mobile ? AppSpacing.sm : AppSpacing.s,
        ),
        child: Column(
          children: [
            Expanded(
              child: LayoutBuilder(
                builder: (context, box) => SingleChildScrollView(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: box.maxHeight),
                    child: Align(
                      alignment: _mobile
                          ? Alignment.topCenter
                          : about
                          ? const Alignment(0, -.5)
                          : Alignment.center,
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          vertical: !_mobile && about
                              ? AppSpacing.xs
                              : AppSpacing.md,
                        ),
                        child: SizedBox(
                          width: about ? (_mobile ? 361 : 396) : 346,
                          child: content,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (!about) _actions(context),
          ],
        ),
      ),
    );
  }

  Widget _actions(BuildContext context) {
    final l = context.l10n;
    const buttonSize = _mobile
        ? AppButtonSize.large
        : AppButtonSize.mediumLarge;
    return Padding(
      // The mobile design reserves 48 including the system bottom inset.
      padding: EdgeInsets.only(
        bottom: _mobile
            ? (AppSpacing.lg - MediaQuery.paddingOf(context).bottom)
                  .clamp(AppSpacing.s, AppSpacing.md)
                  .toDouble()
            : 28,
      ),
      child: SizedBox(
        width: _mobile ? 361 : 160,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AppButton(
              size: buttonSize,
              growWithContent: true,
              constrainContent: true,
              expand: true,
              onPressed: onContinue,
              trailing: _mobile ? const AppIcon(AppIcons.chevronForward) : null,
              child: Text(l.postQuantumGetStarted),
            ),
            const SizedBox(height: _mobile ? AppSpacing.s : AppSpacing.xs),
            AppButton(
              variant: AppButtonVariant.ghost,
              size: buttonSize,
              growWithContent: true,
              constrainContent: true,
              expand: true,
              onPressed: onAbout,
              child: Text(l.quantumSafeStorageHowItWorks),
            ),
          ],
        ),
      ),
    );
  }
}

class _VaultPoints extends StatelessWidget {
  const _VaultPoints({required this.about});
  final bool about;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _Point(
          icon: AppIcons.postQuantum,
          title: l.quantumSafeStorageTitle,
          body: l.quantumVaultEmptyBody,
        ),
        if (about)
          const SizedBox(height: AppSpacing.sm)
        else
          Padding(
            padding: const EdgeInsets.only(
              left: AppSpacing.md,
              top: AppSpacing.sm,
              bottom: AppSpacing.sm,
            ),
            child: Container(
              height: 1,
              color: context.colors.text.accent.withValues(alpha: .07),
            ),
          ),
        _Point(
          icon: AppIcons.lock,
          title: l.postQuantumProtectedTitle,
          body: l.quantumVaultEmptyProtected,
        ),
      ],
    );
  }
}

class _Point extends StatelessWidget {
  const _Point({required this.icon, required this.title, required this.body});
  final String icon, title, body;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(AppSpacing.xxs),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AppIcon(icon, size: 20, color: context.colors.icon.accent),
        const SizedBox(width: AppSpacing.s),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: AppTypography.labelLarge.copyWith(
                  color: context.colors.text.accent,
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                body,
                style: AppTypography.bodyMedium.copyWith(
                  color: context.colors.text.secondary,
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class PostQuantumVaultView extends StatelessWidget {
  const PostQuantumVaultView({
    required this.amountText,
    required this.hasFunds,
    this.balanceTooltip,
    this.onSend,
    this.onDeposit,
    this.onWithdraw,
    this.onReceive,
    this.onAbout,
    this.phase,
    super.key,
  });
  final String amountText;
  final String? balanceTooltip;
  final bool hasFunds;
  final VoidCallback? onSend, onDeposit, onWithdraw, onReceive, onAbout;
  final double? phase;
  @override
  Widget build(BuildContext context) {
    return PostQuantumPageShell(
      title: _mobile ? context.l10n.quantumSafeStorageTitle : '',
      background: PostQuantumVaultBackground(
        dark: context.appTheme == AppThemeData.dark,
        phase: phase,
      ),
      child: PostQuantumVaultContent(
        showBackground: false,
        viewportTopInset: _mobile
            ? MediaQuery.paddingOf(context).top + kMobileTopNavHeight
            : _paneToolbarHeight,
        viewportBottomInset: _mobile ? MediaQuery.paddingOf(context).bottom : 0,
        amountText: amountText,
        hasFunds: hasFunds,
        balanceTooltip: balanceTooltip,
        onSend: onSend,
        onDeposit: onDeposit,
        onWithdraw: onWithdraw,
        onReceive: onReceive,
        onAbout: onAbout,
        phase: phase,
      ),
    );
  }
}

/// Foreground zones stay independent of the animated viewport. IntrinsicHeight
/// lets short windows and scaled text scroll instead of overlapping the footer.
class PostQuantumVaultContent extends StatelessWidget {
  const PostQuantumVaultContent({
    required this.amountText,
    required this.hasFunds,
    this.balanceTooltip,
    this.onSend,
    this.onDeposit,
    this.onWithdraw,
    this.onReceive,
    this.onAbout,
    this.phase,
    this.showBackground = true,
    this.viewportTopInset = 0,
    this.viewportBottomInset = 0,
    super.key,
  });
  final String amountText;
  final String? balanceTooltip;
  final bool hasFunds, showBackground;
  final VoidCallback? onSend, onDeposit, onWithdraw, onReceive, onAbout;
  final double? phase;
  final double viewportTopInset, viewportBottomInset;

  Widget _balance(BuildContext context) {
    final c = context.colors;
    final amount = FittedBox(
      fit: BoxFit.scaleDown,
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: amountText,
              style: _mobile
                  ? AppTypography.displayLarge.copyWith(fontSize: 36, height: 1)
                  : AppTypography.displayLarge,
            ),
            TextSpan(
              text: ' $kZcashDefaultCurrencyTicker',
              style: AppTypography.headlineLarge,
            ),
            if (balanceTooltip != null)
              WidgetSpan(
                alignment: PlaceholderAlignment.middle,
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(start: 7),
                  child: AppIcon(
                    AppIcons.time,
                    size: 18,
                    color: c.text.secondary,
                  ),
                ),
              ),
          ],
        ),
        style: TextStyle(color: c.text.accent),
      ),
    );
    final message = balanceTooltip;
    if (message == null) return amount;
    final target = MouseRegion(
      cursor: SystemMouseCursors.click,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: Center(widthFactor: 1, heightFactor: 1, child: amount),
      ),
    );
    return AppTooltip(
      message: message,
      preferBelow: true,
      tapToShow: _mobile,
      child: _mobile
          ? Builder(
              builder: (context) => Semantics(
                button: true,
                label: context.l10n.commonShowDetails,
                value: '$amountText $kZcashDefaultCurrencyTicker',
                excludeSemantics: true,
                onTap: () => context
                    .findAncestorStateOfType<TooltipState>()
                    ?.ensureTooltipVisible(),
                child: target,
              ),
            )
          : target,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (showBackground)
          PostQuantumVaultBackground(
            dark: context.appTheme == AppThemeData.dark,
            phase: phase,
          ),
        LayoutBuilder(
          builder: (context, box) {
            // Figma's normal core is 228 desktop / 227 mobile pixels tall.
            // Distribute spare room around it; extra text/run height consumes that
            // space first, then the page grows naturally into its scroll view.
            const coreHeight = _mobile ? 227.0 : 228.0;
            const infoHeight = _mobile ? 99.0 : 58.0;
            const footerGap = _mobile ? 37.0 : 16.0;
            final canvasHeight =
                box.maxHeight + viewportTopInset + viewportBottomInset;
            final center =
                canvasHeight / 2 - viewportTopInset + (_mobile ? -7.5 : 16);
            final spare =
                box.maxHeight - 24 - coreHeight - 32 - infoHeight - footerGap;
            final ratio = spare > 0
                ? ((center - coreHeight / 2 - 24) / spare).clamp(0.0, 1.0)
                : .5;
            final topFlex = (ratio * 10000).round().clamp(1, 9999);
            return SingleChildScrollView(
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: box.maxHeight),
                child: IntrinsicHeight(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 24, 20, footerGap),
                    child: Column(
                      children: [
                        Spacer(flex: topFlex),
                        Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const _VaultTitleBadge(),
                            const SizedBox(height: 24),
                            _balance(context),
                            const SizedBox(height: 48),
                            Wrap(
                              alignment: WrapAlignment.center,
                              spacing: _mobile ? 8 : 0,
                              runSpacing: 16,
                              children: [
                                if (hasFunds)
                                  _VaultAction(
                                    icon: AppIcons.plane,
                                    label: l.homeSend,
                                    onTap: onSend,
                                  ),
                                _VaultActionPair(
                                  left: _VaultAction(
                                    icon: AppIcons.plus,
                                    label: l.quantumSafeStorageMoveIn,
                                    onTap: onDeposit,
                                    side: 1,
                                  ),
                                  right: _VaultAction(
                                    icon: hasFunds
                                        ? AppIcons.minus
                                        : AppIcons.qr,
                                    label: hasFunds
                                        ? l.quantumSafeStorageMoveOut
                                        : l.homeReceive,
                                    onTap: hasFunds ? onWithdraw : onReceive,
                                    side: 2,
                                  ),
                                ),
                                if (hasFunds)
                                  _VaultAction(
                                    icon: AppIcons.qr,
                                    label: l.homeReceive,
                                    onTap: onReceive,
                                  ),
                              ],
                            ),
                          ],
                        ),
                        const SizedBox(height: 32),
                        Spacer(flex: 10000 - topFlex),
                        // Reserve horizontal space for the floating help control too.
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 44),
                          child: const _VaultInfo(),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
        Positioned(
          right: _mobile ? 20 : 13,
          bottom: _mobile ? 11 : 16,
          child: AppButton(
            variant: AppButtonVariant.secondary,
            height: _mobile ? 44 : 36,
            minWidth: _mobile ? 44 : 36,
            contentPadding: EdgeInsets.zero,
            onPressed: onAbout,
            child: AppIcon(
              AppIcons.help,
              size: 20,
              semanticLabel: l.quantumSafeStorageHowItWorks,
            ),
          ),
        ),
      ],
    );
  }
}

class _VaultTitleBadge extends StatelessWidget {
  const _VaultTitleBadge();
  @override
  Widget build(BuildContext context) {
    if (_mobile) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: AppIcon(
          AppIcons.postQuantum,
          size: 24,
          color: context.colors.icon.regular,
        ),
      );
    }
    final dark = context.appTheme == AppThemeData.dark;
    return SizedBox(
      width: 178,
      height: 36,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          // The exported asset includes its native shadow margins. Keep those
          // outside the 178x36 layout slot rather than shrinking the artwork.
          Positioned(
            left: dark ? 1.35 : -53.65,
            top: dark ? 0 : -50,
            child: Image.asset(
              'assets/illustrations/post_quantum_vault_badge_${dark ? 'dark' : 'light'}.webp',
              width: dark ? 175.057 : 285.057,
              height: dark ? 36 : 146,
              excludeFromSemantics: true,
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Center(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AppIcon(
                    AppIcons.postQuantum,
                    size: 24,
                    color: context.colors.icon.regular,
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      context.l10n.quantumSafeStorageTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.labelLarge.copyWith(
                        fontWeight: FontWeight.w400,
                        color: context.colors.text.accent.withValues(alpha: .8),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _VaultInfo extends StatelessWidget {
  const _VaultInfo();
  @override
  Widget build(BuildContext context) => Opacity(
    opacity: .3,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        AppIcon(
          AppIcons.lock,
          size: _mobile ? 20 : 16,
          color: context.colors.icon.regular,
        ),
        const SizedBox(height: 4),
        ConstrainedBox(
          constraints: BoxConstraints(minHeight: _mobile ? 50 : 38),
          child: Text(
            '${context.l10n.postQuantumProtected}\n${context.l10n.postQuantumVisible}',
            textAlign: TextAlign.center,
            style:
                (_mobile ? AppTypography.bodyMedium : AppTypography.bodySmall)
                    .copyWith(
                      height: _mobile ? 25 / 16 : 1.55,
                      color: context.colors.text.accent,
                    ),
          ),
        ),
      ],
    ),
  );
}

const _vaultActionWidth = _mobile ? 70.0 : 68.0;
const _vaultPillWidth = _mobile ? 70.0 : 60.0;
const _vaultPillHeight = _mobile ? 50.0 : 40.0;
const _vaultActionPairGap = _mobile ? AppSpacing.xs : 0.0;
const _vaultPillShadows = [
  BoxShadow(color: Color(0xFFBFBBE0), blurRadius: 8, offset: Offset(0, 5)),
  BoxShadow(color: Color(0x8CBFBBE0), blurRadius: 55, offset: Offset(0, 5)),
];

BorderRadius _vaultPillRadius(int side) => BorderRadius.only(
  topLeft: Radius.circular(side == 1 ? 32 : 8),
  bottomLeft: Radius.circular(side == 1 ? 32 : 8),
  topRight: Radius.circular(side == 2 ? 32 : 8),
  bottomRight: Radius.circular(side == 2 ? 32 : 8),
);

/// Paint both shadows before either surface. Per-button shadows would let the
/// right button's wide glow tint the already-painted left button.
class _VaultActionPair extends StatelessWidget {
  const _VaultActionPair({required this.left, required this.right});

  final _VaultAction left, right;

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: context.appTheme == AppThemeData.dark
        ? null
        : _VaultPairShadowPainter(
            leftOpacity: left.onTap == null ? .4 : 1,
            rightOpacity: right.onTap == null ? .4 : 1,
          ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        left,
        const SizedBox(width: _vaultActionPairGap),
        right,
      ],
    ),
  );
}

class _VaultPairShadowPainter extends CustomPainter {
  const _VaultPairShadowPainter({
    required this.leftOpacity,
    required this.rightOpacity,
  });

  final double leftOpacity, rightOpacity;

  @override
  void paint(Canvas canvas, Size size) {
    for (final (index, opacity) in [leftOpacity, rightOpacity].indexed) {
      final origin = Offset(
        index * (_vaultActionWidth + _vaultActionPairGap) +
            (_vaultActionWidth - _vaultPillWidth) / 2,
        0,
      );
      final shape = _vaultPillRadius(
        index + 1,
      ).toRRect(origin & const Size(_vaultPillWidth, _vaultPillHeight));
      for (final shadow in _vaultPillShadows) {
        canvas.drawRRect(
          shape.shift(shadow.offset),
          shadow
              .copyWith(
                color: shadow.color.withValues(alpha: shadow.color.a * opacity),
              )
              .toPaint(),
        );
      }
    }
  }

  @override
  bool shouldRepaint(_VaultPairShadowPainter old) =>
      old.leftOpacity != leftOpacity || old.rightOpacity != rightOpacity;
}

class _VaultAction extends StatelessWidget {
  const _VaultAction({
    required this.icon,
    required this.label,
    this.onTap,
    this.side = 0,
  });
  final String icon, label;
  final VoidCallback? onTap;
  final int side;
  @override
  Widget build(BuildContext context) {
    final dark = context.appTheme == AppThemeData.dark;
    final radius = _vaultPillRadius(side);
    Widget glyph = AppIcon(icon, size: 20, color: context.colors.icon.accent);
    if (side != 0) {
      glyph = Transform.translate(
        offset: Offset(side == 1 ? 2 : -2, 0),
        child: Stack(
          children: [
            ExcludeSemantics(
              child: ImageFiltered(
                imageFilter: ui.ImageFilter.blur(sigmaX: 3.75, sigmaY: 3.75),
                child: AppIcon(icon, size: 20, color: const Color(0xFFFFFFFF)),
              ),
            ),
            glyph,
          ],
        ),
      );
    }
    return SizedBox(
      // The canonical "Withdraw" label is wider than Figma's misspelled
      // label. Keep the pill centers and 8px visible gaps, with a wider label.
      width: _vaultActionWidth,
      child: Opacity(
        opacity: onTap == null ? .4 : 1,
        child: AppTappable(
          onTap: onTap,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                key: ValueKey('vault_action_pill_$icon'),
                width: _vaultPillWidth,
                height: _vaultPillHeight,
                child: CustomPaint(
                  painter: side == 0
                      ? null
                      : _VaultPillPainter(
                          radius,
                          context.colors.button.secondary.bg,
                          dark,
                        ),
                  child: Center(child: glyph),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                label,
                textAlign: TextAlign.center,
                style: AppTypography.labelLarge.copyWith(
                  fontWeight: FontWeight.w400,
                  letterSpacing: _mobile ? -.04 : -.06,
                  color: context.colors.text.primary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Blur the exterior into the clipped pill, as the shared welcome accent does.
class _VaultPillPainter extends CustomPainter {
  const _VaultPillPainter(this.radius, this.color, this.dark);
  final BorderRadius radius;
  final Color color;
  final bool dark;
  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size, shape = radius.toRRect(Offset.zero & size);
    canvas.drawRRect(shape, Paint()..color = color);
    canvas.save();
    canvas.clipRRect(shape);
    final outside = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(rect.inflate(60))
      ..addRRect(shape);
    canvas.drawPath(
      outside,
      Paint()
        ..color = (dark ? const Color(0x8CCAD2E4) : const Color(0x26FFFFFF))
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, dark ? 7.5 : 1),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_VaultPillPainter old) =>
      old.radius != radius || old.color != color || old.dark != dark;
}
