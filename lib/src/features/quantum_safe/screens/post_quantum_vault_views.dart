import 'dart:ui' as ui;
import 'package:flutter/material.dart' show Scaffold;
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
    this.mobileTopInset = 0,
    super.key,
  });
  final Widget child;
  final Widget? background;
  final double mobileTopInset;
  final String title;
  @override
  Widget build(BuildContext context) {
    void back() {
      if (context.canPop()) context.pop();
    }

    Widget backed(Widget contents) => background == null
        ? contents
        : Stack(fit: StackFit.expand, children: [background!, contents]);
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
        ),
      );
    }
    return AppDesktopShell(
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
    final heading = about
        ? l.quantumSafeStorageHowItWorks
        : l.quantumVaultEmptyTitle;
    return PostQuantumPageShell(
      title: _mobile && about ? heading : '',
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (!about)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: IgnorePointer(
                child: Opacity(
                  opacity: context.appTheme == AppThemeData.dark ? 0.12 : 0.08,
                  child: ShaderMask(
                    // Fade across the artwork's own bounds, not the whole
                    // screen, so its lower edge never becomes a rectangle.
                    shaderCallback: (r) => const LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0xFFFFFFFF), Color(0x00FFFFFF)],
                      stops: [.1, 1],
                    ).createShader(r),
                    blendMode: BlendMode.dstIn,
                    child: Image.asset(
                      'assets/illustrations/post_quantum_intro.webp',
                      fit: BoxFit.fitWidth,
                      alignment: Alignment.topCenter,
                    ),
                  ),
                ),
              ),
            ),
          LayoutBuilder(
            builder: (context, box) => SingleChildScrollView(
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: box.maxHeight),
                child: Center(
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: _mobile ? 20 : 12,
                      vertical: _mobile ? 20 : 40,
                    ),
                    child: SizedBox(
                      width: _mobile ? 353 : 348,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (!about) ...[
                            Text(
                              l.postQuantumUpgrade,
                              style: AppTypography.bodyMedium.copyWith(
                                color: c.text.secondary,
                              ),
                            ),
                            const SizedBox(height: 20),
                          ],
                          if (!_mobile || !about)
                            SizedBox(
                              width: 256,
                              child: Text(
                                heading,
                                textAlign: TextAlign.center,
                                style: AppTypography.headlineLarge.copyWith(
                                  color: c.text.accent,
                                ),
                              ),
                            ),
                          const SizedBox(height: 32),
                          Container(
                            padding: const EdgeInsets.all(20),
                            decoration: BoxDecoration(
                              color: context.appTheme == AppThemeData.dark
                                  ? c.surface.card
                                  : c.background.ground,
                              borderRadius: BorderRadius.circular(24),
                            ),
                            child: Column(
                              children: [
                                _Point(
                                  icon: AppIcons.postQuantum,
                                  title: l.quantumSafeStorageTitle,
                                  body: l.quantumVaultEmptyBody,
                                ),
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 20,
                                  ),
                                  child: Container(
                                    height: 1,
                                    color: c.text.accent.withValues(alpha: .07),
                                  ),
                                ),
                                _Point(
                                  icon: AppIcons.lock,
                                  title: l.postQuantumProtectedTitle,
                                  body: l.quantumVaultEmptyProtected,
                                ),
                              ],
                            ),
                          ),
                          if (!about) ...[
                            const SizedBox(height: 24),
                            Text(
                              l.quantumVaultEmptyPublic,
                              textAlign: TextAlign.center,
                              style: AppTypography.bodyMedium.copyWith(
                                color: c.text.secondary,
                              ),
                            ),
                            const SizedBox(height: 24),
                            AppButton(
                              minWidth: 160,
                              onPressed: onContinue,
                              child: Text(l.postQuantumGetStarted),
                            ),
                            const SizedBox(height: 8),
                            AppButton(
                              variant: AppButtonVariant.ghost,
                              onPressed: onAbout,
                              child: Text(l.quantumSafeStorageHowItWorks),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Point extends StatelessWidget {
  const _Point({required this.icon, required this.title, required this.body});
  final String icon, title, body;
  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      AppIcon(icon, size: 20, color: context.colors.icon.accent),
      const SizedBox(width: 12),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: AppTypography.bodyMedium.copyWith(
                color: context.colors.text.accent,
              ),
            ),
            const SizedBox(height: 8),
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
  );
}

class PostQuantumVaultView extends StatelessWidget {
  const PostQuantumVaultView({
    required this.amountText,
    required this.hasFunds,
    this.onSend,
    this.onDeposit,
    this.onWithdraw,
    this.onReceive,
    this.onAbout,
    this.phase,
    super.key,
  });
  final String amountText;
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
  final bool hasFunds, showBackground;
  final VoidCallback? onSend, onDeposit, onWithdraw, onReceive, onAbout;
  final double? phase;
  final double viewportTopInset, viewportBottomInset;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n, c = context.colors;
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
            const infoHeight = _mobile ? 74.0 : 58.0;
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
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text.rich(
                                TextSpan(
                                  children: [
                                    TextSpan(
                                      text: amountText,
                                      style: _mobile
                                          ? AppTypography.displayLarge.copyWith(
                                              fontSize: 36,
                                              height: 1,
                                            )
                                          : AppTypography.displayLarge,
                                    ),
                                    TextSpan(
                                      text: ' $kZcashDefaultCurrencyTicker',
                                      style: AppTypography.headlineLarge,
                                    ),
                                  ],
                                ),
                                style: TextStyle(color: c.text.accent),
                              ),
                            ),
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
            child: Row(
              children: [
                AppIcon(
                  AppIcons.postQuantum,
                  size: 24,
                  color: context.colors.icon.regular,
                ),
                const SizedBox(width: 4),
                Expanded(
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
