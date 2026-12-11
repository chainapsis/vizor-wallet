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

/// Shared app-content shell. The mobile route remains a full-screen stack push,
/// so its native edge-swipe back gesture and the originating tab survive.
class PostQuantumPageShell extends StatelessWidget {
  const PostQuantumPageShell({required this.child, this.title = '', super.key});
  final Widget child;
  final String title;
  @override
  Widget build(BuildContext context) {
    void back() {
      if (context.canPop()) context.pop();
    }

    if (_mobile) {
      return Scaffold(
        backgroundColor: context.colors.background.window,
        body: SafeArea(
          child: Column(
            children: [
              MobileTopNav.back(title: title, onBack: back),
              Expanded(child: child),
            ],
          ),
        ),
      );
    }
    return AppDesktopShell(
      sidebar: const AppMainSidebar(),
      pane: AppDesktopPane(
        padding: EdgeInsets.zero,
        child: Column(
          children: [
            const AppPaneToolbar(backLinkMinWidth: 60),
            Expanded(child: child),
          ],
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
      child: PostQuantumVaultContent(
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

/// Pane content shares a geometry with Umbra independently of native chrome.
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
    super.key,
  });
  final String amountText;
  final bool hasFunds;
  final VoidCallback? onSend, onDeposit, onWithdraw, onReceive, onAbout;
  final double? phase;
  @override
  Widget build(BuildContext context) {
    final l = context.l10n, c = context.colors;
    return Stack(
      fit: StackFit.expand,
      children: [
        PostQuantumVaultBackground(
          dark: context.appTheme == AppThemeData.dark,
          phase: phase,
        ),
        LayoutBuilder(
          builder: (context, box) => SingleChildScrollView(
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: box.maxHeight),
              child: Center(
                child: Padding(
                  // Keep the title/balance/actions near the orb center, but
                  // release the upper spacing in short windows for scrolling.
                  padding: EdgeInsets.fromLTRB(
                    20,
                    (box.maxHeight - 440).clamp(24, 104),
                    20,
                    24,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        decoration: _mobile
                            ? null
                            : BoxDecoration(
                                borderRadius: BorderRadius.circular(20),
                                color: c.surface.card.withValues(alpha: .45),
                              ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            AppIcon(
                              AppIcons.postQuantum,
                              size: 24,
                              color: c.icon.regular,
                            ),
                            if (!_mobile) ...[
                              const SizedBox(width: 4),
                              Text(
                                l.quantumSafeStorageTitle,
                                style: AppTypography.labelMedium.copyWith(
                                  color: c.text.primary,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      SizedBox(height: _mobile ? 24 : 24),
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
                      SizedBox(height: _mobile ? 48 : 56),
                      Wrap(
                        alignment: WrapAlignment.center,
                        runSpacing: 16,
                        children: [
                          if (hasFunds)
                            _VaultAction(
                              icon: AppIcons.plane,
                              label: l.homeSend,
                              onTap: onSend,
                            ),
                          _VaultAction(
                            icon: AppIcons.plus,
                            label: l.quantumSafeStorageMoveIn,
                            onTap: onDeposit,
                            side: 1,
                          ),
                          if (hasFunds)
                            _VaultAction(
                              icon: AppIcons.minus,
                              label: l.quantumSafeStorageMoveOut,
                              onTap: onWithdraw,
                              side: 2,
                            ),
                          _VaultAction(
                            icon: AppIcons.qr,
                            label: l.homeReceive,
                            onTap: onReceive,
                          ),
                        ],
                      ),
                      SizedBox(height: _mobile ? 44 : 56),
                      Opacity(
                        opacity: .3,
                        child: Column(
                          children: [
                            AppIcon(
                              AppIcons.lock,
                              size: 16,
                              color: c.icon.regular,
                            ),
                            const SizedBox(height: 4),
                            Text(
                              l.postQuantumProtected,
                              style: AppTypography.bodySmall.copyWith(
                                color: c.text.accent,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              l.postQuantumVisible,
                              style: AppTypography.bodySmall.copyWith(
                                color: c.text.accent,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        Positioned(
          right: 20,
          bottom: 20,
          child: AppButton(
            variant: AppButtonVariant.secondary,
            height: 44,
            minWidth: 44,
            contentPadding: EdgeInsets.zero,
            onPressed: onAbout,
            child: AppIcon(
              AppIcons.help,
              semanticLabel: l.quantumSafeStorageHowItWorks,
            ),
          ),
        ),
      ],
    );
  }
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
    return SizedBox(
      width: _mobile ? 78 : 68,
      child: Opacity(
        opacity: onTap == null ? .4 : 1,
        child: AppTappable(
          onTap: onTap,
          child: Column(
            children: [
              Container(
                width: _mobile ? 70 : 60,
                height: _mobile ? 44 : 40,
                alignment: Alignment.center,
                decoration: side == 0
                    ? null
                    : BoxDecoration(
                        color: dark
                            ? const Color(0x18FFFFFF)
                            : const Color(0xFFFFFFFF),
                        borderRadius: BorderRadius.only(
                          topLeft: Radius.circular(side == 1 ? 32 : 8),
                          bottomLeft: Radius.circular(side == 1 ? 32 : 8),
                          topRight: Radius.circular(side == 2 ? 32 : 8),
                          bottomRight: Radius.circular(side == 2 ? 32 : 8),
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: const Color(
                              0xFF9F95CD,
                            ).withValues(alpha: dark ? 0.3 : 0.55),
                            blurRadius: dark ? 12 : 8,
                            offset: const Offset(0, 3),
                          ),
                        ],
                      ),
                child: AppIcon(
                  icon,
                  size: 20,
                  color: context.colors.icon.accent,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                label,
                style: AppTypography.labelMedium.copyWith(
                  fontWeight: FontWeight.w400,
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
