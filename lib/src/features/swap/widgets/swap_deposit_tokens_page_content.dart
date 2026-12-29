import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart' show Colors, Dialog, showDialog;
import 'package:flutter/widgets.dart';
import 'package:pretty_qr_code/pretty_qr_code.dart';

import '../../../core/formatting/sync_status_label.dart'
    show withTabularFigures;
import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/layout/mobile/app_mobile_sheet.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_copy_feedback.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_modal_card.dart';
import '../../../core/widgets/app_tooltip.dart';
import '../../../core/widgets/dot_qr_shape.dart';
import '../domain/swap_contract.dart';
import '../../../core/formatting/address_display.dart';
import '../models/swap_deposit_qr_payload.dart';
import '../models/swap_token_amount_formatting.dart';
import 'swap_asset_icon.dart';
import 'swap_support_notice.dart';

class SwapDepositTokensPageContent extends StatelessWidget {
  const SwapDepositTokensPageContent({
    required this.asset,
    required this.amountText,
    required this.depositAddress,
    required this.expiresInLabel,
    required this.onDeposited,
    this.checking = false,
    this.checkWarning,
    this.expiresAt,
    this.now,
    this.memo,
    this.mobile = false,
    super.key,
  });

  final SwapAsset asset;
  final String amountText;
  final String depositAddress;
  final String expiresInLabel;
  final DateTime? expiresAt;
  final DateTime Function()? now;
  final String? memo;
  final VoidCallback onDeposited;
  final bool checking;
  final String? checkWarning;

  /// Renders the Figma mobile deposit frame (4731:96923): a single
  /// full-width card with a large QR stacked over the amount, then the
  /// detail rows and a full-width primary action.
  final bool mobile;

  @override
  Widget build(BuildContext context) {
    return _SwapDepositPageShell(
      asset: asset,
      amountText: amountText,
      depositAddress: depositAddress,
      expiresInLabel: expiresInLabel,
      expiresAt: expiresAt,
      now: now,
      memo: memo,
      mobile: mobile,
      showNetworkGuidance: true,
      actionArea: _DepositConfirmActionArea(
        checking: checking,
        warning: checkWarning,
        buttonLabel: kAppFormFactor == AppFormFactor.mobile
            ? context.l10n.swapDepositDoneMobile
            : context.l10n.swapDepositDoneDesktop,
        onDeposited: onDeposited,
        mobile: mobile,
      ),
    );
  }
}

class SwapHardwareZecDepositPageContent extends StatelessWidget {
  const SwapHardwareZecDepositPageContent({
    required this.asset,
    required this.amountText,
    required this.depositAddress,
    required this.expiresInLabel,
    required this.onDepositZec,
    this.expiresAt,
    this.now,
    this.memo,
    this.mobile = false,
    super.key,
  });

  final SwapAsset asset;
  final String amountText;
  final String? depositAddress;
  final String expiresInLabel;
  final DateTime? expiresAt;
  final DateTime Function()? now;
  final String? memo;
  final VoidCallback onDepositZec;
  final bool mobile;

  @override
  Widget build(BuildContext context) {
    return _SwapDepositPageShell(
      asset: asset,
      amountText: amountText,
      depositAddress: depositAddress,
      expiresInLabel: expiresInLabel,
      expiresAt: expiresAt,
      now: now,
      memo: memo,
      mobile: mobile,
      actionArea: _DepositConfirmActionArea(
        checking: false,
        warning: null,
        buttonLabel: context.l10n.swapDepositZecButton,
        onDeposited: onDepositZec,
        mobile: mobile,
      ),
    );
  }
}

class _SwapDepositPageShell extends StatelessWidget {
  const _SwapDepositPageShell({
    required this.asset,
    required this.amountText,
    required this.depositAddress,
    required this.expiresInLabel,
    required this.actionArea,
    this.expiresAt,
    this.now,
    this.memo,
    this.mobile = false,
    this.showNetworkGuidance = false,
  });

  final SwapAsset asset;
  final String amountText;
  final String? depositAddress;
  final String expiresInLabel;
  final DateTime? expiresAt;
  final DateTime Function()? now;
  final String? memo;
  final Widget actionArea;
  final bool mobile;
  final bool showNetworkGuidance;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final address = depositAddress;
    const panelKey = ValueKey('swap_deposit_tokens_panel');
    final content = Column(
      key: mobile ? panelKey : null,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!mobile) ...[
          Text(
            context.l10n.swapDepositTitle,
            key: const ValueKey('swap_deposit_tokens_title'),
            textAlign: TextAlign.center,
            style: appSerifDisplayStyle(color: colors.text.accent),
          ),
          const SizedBox(height: AppSpacing.lg),
        ],
        if (address == null)
          _privateDepositCard(context)
        else ...[
          KeyedSubtree(
            key: const ValueKey('swap_activity_deposit_qr_panel'),
            child: mobile
                ? _MobileDepositQrCard(
                    asset: asset,
                    qrData: swapDepositQrPayload(address, memo),
                    amountText: amountText,
                    expiresInLabel: expiresInLabel,
                    expiresAt: expiresAt,
                    now: now,
                  )
                : _DepositQrCard(
                    asset: asset,
                    qrData: swapDepositQrPayload(address, memo),
                    amountText: amountText,
                    expiresInLabel: expiresInLabel,
                    expiresAt: expiresAt,
                    now: now,
                  ),
          ),
          if (showNetworkGuidance)
            _DepositNetworkGuidance(asset: asset)
          else
            const SizedBox(height: AppSpacing.lg),
          _DepositDetailsList(
            asset: asset,
            amountText: amountText,
            depositAddress: address,
            memo: memo,
            mobile: mobile,
          ),
        ],
        actionArea,
      ],
    );
    return mobile
        ? content
        : SizedBox(key: panelKey, width: 396, child: content);
  }

  Widget _privateDepositCard(BuildContext context) {
    final card = _depositCardStyle(context, mobile: mobile);
    return Center(
      child: Container(
        key: const ValueKey('swap_private_deposit_card'),
        width: card.width,
        decoration: card.decoration,
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm,
          vertical: AppSpacing.base,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SwapAssetIcon(asset: asset, size: 48, showChainBadge: false),
            const SizedBox(height: AppSpacing.sm),
            if (mobile)
              _mobileDepositAmount(card.foreground)
            else
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  groupSwapAmountText(amountText),
                  style: AppTypography.headlineLarge.copyWith(
                    color: card.foreground,
                  ),
                ),
              ),
            const SizedBox(height: AppSpacing.s),
            _DepositExpiryLine(
              expiresInLabel: expiresInLabel,
              expiresAt: expiresAt,
              now: now,
              onCardColor: card.foreground,
            ),
            const SizedBox(height: AppSpacing.md),
            Text(
              context.l10n.swapDepositPrivateGuidance,
              textAlign: TextAlign.center,
              style: AppTypography.bodyMedium.copyWith(
                color: card.foreground.withValues(alpha: 0.8),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _mobileDepositAmount(Color color) {
    final style = withTabularFigures(AppTypography.displayLarge).copyWith(
      color: color,
      fontSize: 48,
      height: 40 / 48,
      fontWeight: FontWeight.w500,
    );
    final amount = _depositAmountCopyText(amountText, asset);
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Text.rich(
        TextSpan(
          text: groupSwapAmountText(amount),
          children: [
            TextSpan(
              text: ' ${asset.symbol}',
              style: style.copyWith(
                color: color.withValues(alpha: 0.5),
                fontSize: 38,
                height: 40 / 38,
              ),
            ),
          ],
        ),
        style: style,
        maxLines: 1,
      ),
    );
  }
}

/// Opens recovery help from the network warning without adding a second row.
class _DepositNetworkGuidance extends StatelessWidget {
  const _DepositNetworkGuidance({required this.asset});

  final SwapAsset asset;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    return Padding(
      key: const ValueKey('swap_deposit_network_guidance'),
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xxs),
      child: Center(
        child: IntrinsicWidth(
          child: Semantics(
            button: true,
            hint: l10n.swapDepositRecoveryHelp,
            child: AppButton(
              key: const ValueKey('swap_deposit_recovery_help'),
              variant: AppButtonVariant.ghost,
              size: AppButtonSize.large,
              height: AppSpacing.lg - AppSpacing.xxs * 2,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.xs,
                vertical: AppSpacing.xs,
              ),
              constrainContent: true,
              growWithContent: true,
              trailing: ExcludeSemantics(
                child: AppIcon(
                  AppIcons.help,
                  size: AppIconSize.medium,
                  color: colors.icon.warningStrong,
                ),
              ),
              onPressed: () => unawaited(_showDepositRecoveryHelp(context)),
              child: Text(
                l10n.swapDepositSendOnly(asset.symbol, asset.chainLabel),
                textAlign: TextAlign.center,
                style: AppTypography.labelLarge.copyWith(
                  color: colors.text.warning,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

Future<void> _showDepositRecoveryHelp(BuildContext context) {
  if (kAppFormFactor == AppFormFactor.mobile) {
    return showAppMobileSheet<void>(
      context: context,
      builder: (_) => const _DepositRecoveryHelp(mobile: true),
    );
  }
  final theme = context.appTheme;
  return showDialog<void>(
    context: context,
    builder: (_) => AppTheme(
      data: theme,
      child: const Dialog(
        backgroundColor: Colors.transparent,
        child: _DepositRecoveryHelp(mobile: false),
      ),
    ),
  );
}

class _DepositRecoveryHelp extends StatelessWidget {
  const _DepositRecoveryHelp({required this.mobile});

  final bool mobile;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.colors;
    final bodyStyle = AppTypography.bodyMedium.copyWith(
      color: colors.text.secondary,
    );
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!mobile) ...[
          Text(
            l10n.swapDepositRecoveryTitle,
            style: AppTypography.bodyLarge.copyWith(
              color: colors.text.accent,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
        ],
        Text(
          l10n.swapDepositRecoveryIntro,
          style: bodyStyle.copyWith(color: colors.text.accent),
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(l10n.swapDepositRecoveryPolicy, style: bodyStyle),
        if (!mobile) ...[
          const SizedBox(height: AppSpacing.md),
          AppButton(
            onPressed: () => Navigator.of(context).pop(),
            size: AppButtonSize.mediumLarge,
            expand: true,
            constrainContent: true,
            growWithContent: true,
            child: Text(l10n.commonClose),
          ),
        ],
      ],
    );

    return KeyedSubtree(
      key: const ValueKey('swap_deposit_recovery_details'),
      child: mobile
          ? MobileModalScaffold(
              title: l10n.swapDepositRecoveryTitle,
              titleMaxLines: 2,
              onClose: () => Navigator.of(context).pop(),
              child: content,
            )
          : AppModalCard(child: SingleChildScrollView(child: content)),
    );
  }
}

// Private deposits share the QR card's surface without offering an
// external funding path. Both themes use a dark card on desktop.
({double width, BoxDecoration decoration, Color foreground}) _depositCardStyle(
  BuildContext context, {
  required bool mobile,
}) {
  final colors = context.colors;
  final isDark = AppTheme.of(context) == AppThemeData.dark;
  return (
    width: mobile ? 337.0 : 396.0,
    decoration: BoxDecoration(
      color: mobile
          ? colors.background.homeCard
          : isDark
          ? colors.background.ground
          : colors.background.inverse,
      borderRadius: BorderRadius.circular(mobile ? 48 : AppRadii.large),
    ),
    foreground: mobile
        ? colors.text.homeCard
        : isDark
        ? colors.text.accent
        : colors.text.inverse,
  );
}

/// Figma 4731:96923 deposit card: a full-width rounded surface with the
/// large QR stacked over the amount and the deposit countdown, all
/// centred. Desktop keeps the side-by-side [_DepositQrCard].
class _MobileDepositQrCard extends StatelessWidget {
  const _MobileDepositQrCard({
    required this.asset,
    required this.qrData,
    required this.amountText,
    required this.expiresInLabel,
    required this.expiresAt,
    required this.now,
  });

  static const _height = 452.0;
  static const _padding = AppSpacing.s;
  static const _qrSize = 313.0;
  static const _qrPadding = AppSpacing.sm;
  static const _qrLogoSize = 57.0;

  final SwapAsset asset;
  final String qrData;
  final String amountText;
  final String expiresInLabel;
  final DateTime? expiresAt;
  final DateTime Function()? now;

  @override
  Widget build(BuildContext context) {
    final card = _depositCardStyle(context, mobile: true);
    return LayoutBuilder(
      builder: (context, constraints) {
        final cardWidth = math.min(constraints.maxWidth, card.width);
        final qrSize = (cardWidth - _padding * 2)
            .clamp(0.0, _qrSize)
            .toDouble();
        final qrScale = _qrSize == 0 ? 1.0 : qrSize / _qrSize;
        return Center(
          child: Container(
            key: const ValueKey('swap_deposit_qr_card'),
            width: cardWidth,
            constraints: const BoxConstraints(minHeight: _height),
            padding: const EdgeInsets.all(_padding),
            decoration: card.decoration,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                _DepositQrCode(
                  data: qrData,
                  asset: asset,
                  size: qrSize,
                  padding: _qrPadding,
                  radius: AppRadii.xLarge,
                  logoSize: _qrLogoSize * qrScale,
                ),
                const SizedBox(height: AppSpacing.sm),
                ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 99),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: AppSpacing.sm,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            groupSwapAmountText(amountText),
                            textAlign: TextAlign.center,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTypography.headlineLarge.copyWith(
                              color: card.foreground,
                            ),
                          ),
                        ),
                        const SizedBox(height: AppSpacing.s),
                        _DepositExpiryLine(
                          expiresInLabel: expiresInLabel,
                          expiresAt: expiresAt,
                          now: now,
                          centered: true,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _DepositConfirmActionArea extends StatelessWidget {
  const _DepositConfirmActionArea({
    required this.checking,
    required this.warning,
    required this.buttonLabel,
    required this.onDeposited,
    this.mobile = false,
  });

  static const _buttonHeight = 44.0;
  static const _buttonWidth = 196.0;
  // Figma: 48px between the details list and the confirm button.
  static const _buttonTopGap = AppSpacing.lg;
  static const _height = _buttonTopGap + _buttonHeight;

  final bool checking;
  final String? warning;
  final String buttonLabel;
  final VoidCallback onDeposited;
  final bool mobile;

  @override
  Widget build(BuildContext context) {
    if (mobile) {
      // Figma pins a full-width primary action below the detail rows.
      return Column(
        key: const ValueKey('swap_deposit_confirm_action_area'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (warning != null) ...[
            const SizedBox(height: AppSpacing.sm),
            _DepositCheckWarning(message: warning!),
          ],
          const SizedBox(height: AppSpacing.lg),
          AppButton(
            key: const ValueKey('swap_deposit_confirm_button'),
            onPressed: checking ? null : onDeposited,
            variant: AppButtonVariant.primary,
            size: AppButtonSize.large,
            expand: true,
            constrainContent: true,
            child: _DepositConfirmButtonLabel(
              checking: checking,
              buttonLabel: buttonLabel,
            ),
          ),
        ],
      );
    }
    return SizedBox(
      key: const ValueKey('swap_deposit_confirm_action_area'),
      height: _height,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.bottomCenter,
        children: [
          if (warning != null)
            Positioned(
              left: 0,
              right: 0,
              bottom: _buttonHeight + AppSpacing.sm,
              child: Align(
                alignment: Alignment.center,
                child: SizedBox(
                  width: _buttonWidth,
                  child: _DepositCheckWarning(message: warning!),
                ),
              ),
            ),
          AppButton(
            key: const ValueKey('swap_deposit_confirm_button'),
            onPressed: checking ? null : onDeposited,
            variant: AppButtonVariant.primary,
            size: AppButtonSize.large,
            minWidth: _buttonWidth,
            trailing: checking
                ? null
                : const AppIcon(AppIcons.chevronForward, size: 20),
            child: _DepositConfirmButtonLabel(
              checking: checking,
              buttonLabel: buttonLabel,
            ),
          ),
        ],
      ),
    );
  }
}

class _DepositConfirmButtonLabel extends StatelessWidget {
  const _DepositConfirmButtonLabel({
    required this.checking,
    required this.buttonLabel,
  });

  final bool checking;
  final String buttonLabel;

  @override
  Widget build(BuildContext context) {
    if (!checking) {
      return Text(buttonLabel, maxLines: 1, overflow: TextOverflow.ellipsis);
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          context.l10n.swapDepositChecking,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(width: AppSpacing.xxs),
        const AppIcon(
          AppIcons.loader,
          key: ValueKey('swap_deposit_confirm_loader'),
        ),
      ],
    );
  }
}

class _DepositCheckWarning extends StatelessWidget {
  const _DepositCheckWarning({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Row(
      key: const ValueKey('swap_deposit_check_warning'),
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AppIcon(
          AppIcons.warning,
          size: AppIconSize.medium,
          color: colors.icon.destructive,
        ),
        const SizedBox(width: AppSpacing.xxs),
        Flexible(
          child: Text(
            message,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: AppTypography.labelMedium.copyWith(
              color: colors.text.destructive,
            ),
          ),
        ),
      ],
    );
  }
}

class SwapDepositTimeoutPageContent extends StatelessWidget {
  const SwapDepositTimeoutPageContent({
    required this.onRestart,
    this.onLateDeposit,
    this.depositClaimed = false,
    super.key,
  });

  static const _illustration =
      'assets/illustrations/desktop/swap_deposit_timeout_illustration.webp';

  final VoidCallback onRestart;
  final VoidCallback? onLateDeposit;

  /// Whether the user said they sent the deposit. Such a timeout explains
  /// that it went undetected and offers help instead of asking whether they
  /// sent one.
  final bool depositClaimed;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final lateDeposit = onLateDeposit;
    final claimed = depositClaimed && lateDeposit != null;
    return SizedBox(
      key: const ValueKey('swap_deposit_timeout_panel'),
      width: 340,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Image.asset(
            _illustration,
            key: const ValueKey('swap_deposit_timeout_illustration'),
            width: 340,
            height: 220,
            fit: BoxFit.contain,
          ),
          const SizedBox(height: AppSpacing.base),
          SizedBox(
            width: 300,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AppIcon(
                      AppIcons.time,
                      size: AppIconSize.medium,
                      color: colors.text.secondary,
                    ),
                    const SizedBox(width: AppSpacing.xxs),
                    Text(
                      context.l10n.commonTimeSUp,
                      key: const ValueKey('swap_deposit_timeout_label'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.labelLarge.copyWith(
                        color: colors.text.secondary,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  context.l10n.commonSwapFailed,
                  key: const ValueKey('swap_deposit_timeout_title'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: appSerifDisplayStyle(color: colors.text.accent),
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  claimed
                      ? context.l10n.swapDepositTimeoutClaimedBody
                      : context.l10n.swapDepositTimeoutBody,
                  maxLines: claimed ? null : 2,
                  overflow: claimed ? null : TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: AppTypography.bodyMedium.copyWith(
                    color: colors.text.accent,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.base),
          AppButton(
            key: const ValueKey('swap_deposit_restart_button'),
            onPressed: onRestart,
            variant: AppButtonVariant.secondary,
            size: AppButtonSize.large,
            height: 36,
            leading: const AppIcon(AppIcons.renew, size: 16),
            child: Text(context.l10n.swapTimeoutRestart),
          ),
          if (lateDeposit != null) ...[
            const SizedBox(height: AppSpacing.xs),
            claimed
                ? SwapSupportPrompt.depositClaimed(onTap: lateDeposit)
                : SwapSupportPrompt(onTap: lateDeposit, failedSwap: false),
          ],
        ],
      ),
    );
  }
}

class _DepositQrCard extends StatelessWidget {
  const _DepositQrCard({
    required this.asset,
    required this.qrData,
    required this.amountText,
    required this.expiresInLabel,
    required this.expiresAt,
    required this.now,
  });

  final SwapAsset asset;
  final String qrData;
  final String amountText;
  final String expiresInLabel;
  final DateTime? expiresAt;
  final DateTime Function()? now;

  @override
  Widget build(BuildContext context) {
    final card = _depositCardStyle(context, mobile: false);
    return Container(
      key: const ValueKey('swap_deposit_qr_card'),
      width: card.width,
      height: 210,
      padding: const EdgeInsets.all(AppSpacing.xs),
      decoration: card.decoration,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _DepositQrCode(data: qrData, asset: asset),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: SizedBox(
              height: 194,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.end,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      groupSwapAmountText(amountText),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.headlineSmall.copyWith(
                        color: card.foreground,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.xxs),
                    _DepositExpiryLine(
                      expiresInLabel: expiresInLabel,
                      expiresAt: expiresAt,
                      now: now,
                      onCardColor: card.foreground,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DepositExpiryLine extends StatefulWidget {
  const _DepositExpiryLine({
    required this.expiresInLabel,
    required this.expiresAt,
    required this.now,
    this.onCardColor,
    this.centered = false,
  });

  final String expiresInLabel;
  final DateTime? expiresAt;
  final DateTime Function()? now;
  final Color? onCardColor;
  final bool centered;

  @override
  State<_DepositExpiryLine> createState() => _DepositExpiryLineState();
}

class _DepositExpiryLineState extends State<_DepositExpiryLine> {
  static const _countdownThreshold = Duration(minutes: 15);

  Timer? _timer;
  Duration _remaining = Duration.zero;

  @override
  void initState() {
    super.initState();
    _remaining = _remainingToDeadline();
    _scheduleTimer();
  }

  @override
  void didUpdateWidget(covariant _DepositExpiryLine oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.expiresAt != widget.expiresAt ||
        oldWidget.expiresInLabel != widget.expiresInLabel ||
        oldWidget.now != widget.now) {
      _remaining = _remainingToDeadline();
      _scheduleTimer();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _scheduleTimer() {
    _timer?.cancel();
    _timer = null;
    final expiresAt = widget.expiresAt;
    if (expiresAt == null) return;

    final remaining = _remainingToDeadline();
    if (remaining <= Duration.zero) return;
    if (remaining < _countdownThreshold) {
      _timer = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
      return;
    }

    final secondsToNextMinuteLabel = remaining.inSeconds.remainder(60) + 1;
    final secondsUntilCountdown =
        remaining.inSeconds - _countdownThreshold.inSeconds + 1;
    final delaySeconds = secondsToNextMinuteLabel < secondsUntilCountdown
        ? secondsToNextMinuteLabel
        : secondsUntilCountdown;
    _timer = Timer(Duration(seconds: delaySeconds), _tick);
  }

  void _tick([Timer? _]) {
    if (!mounted) return;
    setState(() {
      _remaining = _remainingToDeadline();
    });
    _scheduleTimer();
  }

  Duration _remainingToDeadline() {
    final expiresAt = widget.expiresAt;
    if (expiresAt == null) return Duration.zero;
    final now = widget.now?.call() ?? DateTime.now();
    return expiresAt.difference(now);
  }

  String get _expiresInLabel {
    final expiresAt = widget.expiresAt;
    if (expiresAt == null) return widget.expiresInLabel;
    if (_remaining <= Duration.zero) return '00:00';
    if (_remaining < _countdownThreshold) {
      return _formatCountdown(_remaining);
    }
    if (_remaining.inHours >= 1) {
      return _formatDepositDurationLabel(context.l10n, _remaining);
    }
    return _formatMinuteLabel(context.l10n, _remaining.inMinutes);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final textStyle = AppTypography.labelLarge.copyWith(
      color: widget.onCardColor ?? colors.text.homeCard,
    );
    if (widget.centered) {
      return Row(
        key: const ValueKey('swap_deposit_expiry_label'),
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            context.l10n.swapDepositWithin,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: textStyle,
          ),
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.xxs,
              vertical: 2,
            ),
            child: Text(
              _expiresInLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: textStyle,
            ),
          ),
        ],
      );
    }
    return Row(
      key: const ValueKey('swap_deposit_expiry_label'),
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(
            context.l10n.swapDepositWithin,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: textStyle,
          ),
        ),
        // Figma 'Time Wrap' carries only its 4px/2px inset — no fill or
        // border; the time reads as plain text after the label.
        Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.xxs,
            vertical: 2,
          ),
          child: Text(
            _expiresInLabel,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: textStyle,
          ),
        ),
      ],
    );
  }
}

/// Deposit addresses are often short, which yields a low-version QR with big
/// modules. The Figma deposit QR (node 4755:87754) is a dense version-9 code
/// (~53 modules), so pin a minimum version: short data renders just as fine and
/// dotted as the design, longer data still grows naturally.
const _depositMinQrVersion = 9;

QrImage _depositQrImage(String data) {
  final natural = QrCode.fromData(
    data: data,
    errorCorrectLevel: QrErrorCorrectLevel.M,
  );
  if (natural.typeNumber >= _depositMinQrVersion) {
    return QrImage(natural);
  }
  return QrImage(
    QrCode(_depositMinQrVersion, QrErrorCorrectLevel.M)..addData(data),
  );
}

class _DepositQrCode extends StatelessWidget {
  const _DepositQrCode({
    required this.data,
    required this.asset,
    this.size = 194,
    this.padding = AppSpacing.s,
    this.radius = AppRadii.medium,
    this.logoSize = 34,
  });

  final String data;
  final SwapAsset asset;

  /// Outer side length. Desktop pins 194; mobile uses Figma's 313px QR wrap.
  final double size;
  final double padding;
  final double radius;
  final double logoSize;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      key: const ValueKey('swap_deposit_tokens_qr_code'),
      width: size,
      height: size,
      padding: EdgeInsets.all(padding),
      decoration: BoxDecoration(
        color: colors.surface.qrCode,
        borderRadius: BorderRadius.circular(radius),
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          PrettyQrView(
            qrImage: _depositQrImage(data),
            decoration: const PrettyQrDecoration(
              quietZone: PrettyQrQuietZone.zero,
              // Match the receive screen's dotted QR (round modules + ring/dot
              // finder patterns) via the shared shape.
              shape: DotQrShape(),
            ),
          ),
          _DepositQrNetworkLogo(asset: asset, size: logoSize),
        ],
      ),
    );
  }
}

class _DepositQrNetworkLogo extends StatelessWidget {
  const _DepositQrNetworkLogo({required this.asset, this.size = 34});

  final SwapAsset asset;
  final double size;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final logo = Container(
      key: const ValueKey('swap_deposit_qr_logo'),
      width: size,
      height: size,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: colors.surface.qrCode,
        borderRadius: BorderRadius.circular(AppRadii.full),
      ),
      child: ClipOval(
        child: Image.asset(
          asset.chainIconAsset,
          fit: BoxFit.cover,
          semanticLabel: asset.chainLabel,
          errorBuilder: (context, _, _) =>
              _DepositQrNetworkLogoFallback(asset: asset),
        ),
      ),
    );
    if (Overlay.maybeOf(context) == null) return logo;
    return AppTooltip(
      message: asset.chainLabel,
      tapToShow: kAppFormFactor == AppFormFactor.mobile,
      child: logo,
    );
  }
}

class _DepositQrNetworkLogoFallback extends StatelessWidget {
  const _DepositQrNetworkLogoFallback({required this.asset});

  final SwapAsset asset;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final label = asset.chainLabel.trim().isEmpty
        ? asset.chainTicker
        : asset.chainLabel;
    return Container(
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: colors.background.raised,
        border: Border.all(color: colors.border.subtle),
        borderRadius: BorderRadius.circular(AppRadii.full),
      ),
      child: Text(
        label.trim().isEmpty ? '?' : label.trim().substring(0, 1).toUpperCase(),
        style: AppTypography.labelSmall.copyWith(color: colors.text.muted),
      ),
    );
  }
}

class _DepositDetailsList extends StatelessWidget {
  const _DepositDetailsList({
    required this.asset,
    required this.amountText,
    required this.depositAddress,
    this.memo,
    this.mobile = false,
  });

  final SwapAsset asset;
  final String amountText;
  final String depositAddress;
  final String? memo;
  final bool mobile;

  static const _desktopAmountRightWidth = 120.0;
  static const _desktopAddressRightWidth = 177.0;
  static const _desktopAmountLabelWidth = 60.0;
  static const _desktopAddressLabelWidth = 125.0;
  static const _desktopMemoLabelWidth = 60.0;

  @override
  Widget build(BuildContext context) {
    return Padding(
      key: const ValueKey('swap_deposit_details'),
      padding: EdgeInsets.symmetric(
        horizontal: mobile ? AppSpacing.s : AppSpacing.sm,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _detailRow(
            label: mobile
                ? context.l10n.swapDepositAmountToDeposit
                : context.l10n.commonAmount,
            value: groupSwapAmountText(amountText),
            copyText: _depositAmountCopyText(amountText, asset),
            toastMessage: mobile
                ? context.l10n.swapDepositAmountCopiedMobile
                : context.l10n.swapDepositAmountCopiedDesktop,
            copyKey: const ValueKey('swap_copy_deposit_amount'),
            rightKey: const ValueKey('swap_deposit_amount_right_item'),
            desktopLabelWidth: _desktopAmountLabelWidth,
            desktopRightWidth: _desktopAmountRightWidth,
            desktopAllowRightSlotGrowth: true,
            desktopValueOverflow: TextOverflow.visible,
          ),
          _detailRow(
            label: context.l10n.swapDepositOneTimeAddress,
            value: truncatedAddress(depositAddress),
            copyText: depositAddress,
            toastMessage: context.l10n.commonAddressCopied,
            copyKey: const ValueKey('swap_copy_deposit_address'),
            scaleValueToFit: true,
            rightKey: const ValueKey('swap_deposit_address_right_item'),
            desktopLabelWidth: _desktopAddressLabelWidth,
            desktopRightWidth: _desktopAddressRightWidth,
          ),
          if (memo?.trim().isNotEmpty ?? false)
            _detailRow(
              label: context.l10n.commonMemo,
              value: memo!.trim(),
              copyText: memo!.trim(),
              toastMessage: context.l10n.swapDepositMemoCopied,
              copyKey: const ValueKey('swap_copy_deposit_memo'),
              rightKey: const ValueKey('swap_deposit_memo_right_item'),
              desktopLabelWidth: _desktopMemoLabelWidth,
              desktopRightWidth: _desktopAddressRightWidth,
            ),
        ],
      ),
    );
  }

  Widget _detailRow({
    required String label,
    required String value,
    required String copyText,
    required String toastMessage,
    required Key copyKey,
    required Key rightKey,
    required double desktopLabelWidth,
    required double desktopRightWidth,
    bool desktopAllowRightSlotGrowth = false,
    TextOverflow desktopValueOverflow = TextOverflow.ellipsis,
    bool scaleValueToFit = false,
  }) {
    if (mobile) {
      return _MobileDepositDetailRow(
        label: label,
        value: value,
        copyText: copyText,
        toastMessage: toastMessage,
        copyKey: copyKey,
        rightKey: rightKey,
      );
    }
    return _DesktopDepositDetailRow(
      label: label,
      value: value,
      copyText: copyText,
      toastMessage: toastMessage,
      copyKey: copyKey,
      rightKey: rightKey,
      labelWidth: desktopLabelWidth,
      rightWidth: desktopRightWidth,
      allowRightSlotGrowth: desktopAllowRightSlotGrowth,
      valueOverflow: desktopValueOverflow,
      scaleValueToFit: scaleValueToFit,
    );
  }
}

class _DesktopDepositDetailRow extends StatelessWidget {
  const _DesktopDepositDetailRow({
    required this.label,
    required this.value,
    required this.copyText,
    required this.toastMessage,
    required this.copyKey,
    required this.rightKey,
    required this.labelWidth,
    required this.rightWidth,
    this.allowRightSlotGrowth = false,
    this.valueOverflow = TextOverflow.ellipsis,
    this.scaleValueToFit = false,
  });

  final String label;
  final String value;
  final String copyText;
  final String toastMessage;
  final Key copyKey;
  final Key rightKey;
  final double labelWidth;
  final double rightWidth;
  final bool allowRightSlotGrowth;
  final TextOverflow valueOverflow;
  final bool scaleValueToFit;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final valueTextStyle = AppTypography.labelLarge.copyWith(
      color: colors.text.accent,
    );
    return SizedBox(
      height: 32,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final rowWidth = constraints.maxWidth;
          final labelNaturalWidth =
              _textWidth(context, label, AppTypography.labelLarge) +
              (AppSpacing.xxs * 2);
          final rightNaturalWidth = _rightNaturalWidth(
            context,
            style: valueTextStyle,
          );
          final desiredRightWidth = allowRightSlotGrowth
              ? math.max(rightWidth, rightNaturalWidth)
              : rightWidth;
          final maxRightWidth = math.max(
            0.0,
            rowWidth - labelWidth - AppSpacing.s,
          );
          final effectiveRightWidth = math.min(
            desiredRightWidth,
            maxRightWidth,
          );
          final desiredLabelWidth = math.max(labelWidth, labelNaturalWidth);
          final maxLabelWidth = math.max(
            0.0,
            rowWidth - effectiveRightWidth - AppSpacing.s,
          );
          final effectiveLabelWidth = math.min(
            desiredLabelWidth,
            maxLabelWidth,
          );
          final shouldScaleValue =
              scaleValueToFit || effectiveRightWidth < desiredRightWidth;

          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              SizedBox(
                width: effectiveLabelWidth,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: _DepositDetailLabel(label),
                ),
              ),
              const SizedBox(width: AppSpacing.s),
              const Spacer(),
              SizedBox(
                width: effectiveRightWidth,
                child: Padding(
                  key: rightKey,
                  padding: const EdgeInsets.only(right: AppSpacing.xxs),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Expanded(
                        child: _DepositDetailValueText(
                          value,
                          overflow: valueOverflow,
                          scaleToFit: shouldScaleValue,
                          style: valueTextStyle,
                        ),
                      ),
                      const SizedBox(width: AppSpacing.xxs),
                      _DepositCopyButton(
                        copyKey: copyKey,
                        copyText: copyText,
                        toastMessage: toastMessage,
                        size: AppIconSize.medium,
                        color: colors.icon.muted,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  double _rightNaturalWidth(BuildContext context, {required TextStyle style}) {
    return _textWidth(context, value, style) +
        AppSpacing.xxs +
        AppIconSize.medium +
        AppSpacing.xxs;
  }

  double _textWidth(BuildContext context, String text, TextStyle style) {
    final textPainter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: Directionality.of(context),
      maxLines: 1,
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    return textPainter.width;
  }
}

class _MobileDepositDetailRow extends StatelessWidget {
  const _MobileDepositDetailRow({
    required this.label,
    required this.value,
    required this.copyText,
    required this.toastMessage,
    required this.copyKey,
    required this.rightKey,
  });

  static const _labelWidth = 134.0;
  static const _copyIconSize = 20.0;

  final String label;
  final String value;
  final String copyText;
  final String toastMessage;
  final Key copyKey;
  final Key rightKey;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final valueTextStyle = AppTypography.labelLarge.copyWith(
      color: colors.text.accent,
    );
    final valueText = Text(
      value,
      maxLines: 1,
      softWrap: false,
      overflow: TextOverflow.visible,
      textAlign: TextAlign.end,
      style: valueTextStyle,
    );
    return SizedBox(
      height: 32,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          SizedBox(
            width: _labelWidth,
            child: Align(
              alignment: Alignment.centerLeft,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: _DepositDetailLabel(label),
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.s),
          Expanded(
            child: Padding(
              key: rightKey,
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.xs,
                AppSpacing.xxs,
                AppSpacing.xxs,
                AppSpacing.xxs,
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerRight,
                      child: valueText,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xxs),
                  _DepositCopyButton(
                    copyKey: copyKey,
                    copyText: copyText,
                    toastMessage: toastMessage,
                    size: _copyIconSize,
                    color: colors.icon.regular.withValues(alpha: 0.72),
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

class _DepositDetailLabel extends StatelessWidget {
  const _DepositDetailLabel(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xxs),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.visible,
        style: AppTypography.labelLarge.copyWith(color: colors.text.secondary),
      ),
    );
  }
}

class _DepositCopyButton extends StatelessWidget {
  const _DepositCopyButton({
    required this.copyKey,
    required this.copyText,
    required this.toastMessage,
    required this.size,
    required this.color,
  });

  final Key copyKey;
  final String copyText;
  final String toastMessage;
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: size,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          key: copyKey,
          behavior: HitTestBehavior.opaque,
          onTap: () {
            copyTextWithToast(
              context,
              text: copyText,
              toastMessage: toastMessage,
            );
          },
          child: Center(
            child: AppIcon(AppIcons.copy, size: size, color: color),
          ),
        ),
      ),
    );
  }
}

class _DepositDetailValueText extends StatelessWidget {
  const _DepositDetailValueText(
    this.value, {
    this.overflow = TextOverflow.ellipsis,
    required this.scaleToFit,
    required this.style,
  });

  final String value;
  final TextOverflow overflow;
  final bool scaleToFit;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final text = Text(
      value,
      maxLines: 1,
      softWrap: false,
      overflow: scaleToFit ? TextOverflow.visible : overflow,
      textAlign: TextAlign.end,
      style: style,
    );
    if (!scaleToFit) return text;
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerRight,
      child: text,
    );
  }
}

String _formatCountdown(Duration remaining) {
  final totalSeconds = remaining.inSeconds <= 0 ? 0 : remaining.inSeconds;
  final minutes = (totalSeconds ~/ 60).toString().padLeft(2, '0');
  final seconds = (totalSeconds % 60).toString().padLeft(2, '0');
  return '$minutes:$seconds';
}

String _formatDepositDurationLabel(AppLocalizations l10n, Duration remaining) {
  if (remaining <= Duration.zero) return '00:00';
  if (remaining.inHours >= 1) {
    final hours = (remaining.inSeconds / Duration.secondsPerHour).ceil();
    return _formatHourLabel(l10n, hours);
  }
  return _formatMinuteLabel(l10n, remaining.inMinutes);
}

String _formatHourLabel(AppLocalizations l10n, int hours) {
  return hours == 1
      ? l10n.commonDurationOneHour
      : l10n.swapDepositHoursMany(hours);
}

String _formatMinuteLabel(AppLocalizations l10n, int minutes) {
  return minutes == 1
      ? l10n.commonDurationOneMinute
      : l10n.swapDepositMinutesMany(minutes);
}

String _depositAmountCopyText(String amountText, SwapAsset asset) {
  final trimmed = amountText.trim();
  final symbol = asset.symbol.trim();
  if (symbol.isEmpty) return trimmed;

  final symbolSuffix = ' $symbol';
  if (!trimmed.endsWith(symbolSuffix)) return trimmed;
  return trimmed.substring(0, trimmed.length - symbolSuffix.length).trimRight();
}
