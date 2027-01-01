import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../../core/formatting/sync_status_label.dart'
    show withTabularFigures;
import '../../../core/l10n/l10n.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/address_line_text.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_icon_hover_button.dart';
import '../../../core/widgets/mobile/mobile_serif_amount.dart';
import '../../home/widgets/home_card_inset.dart';
import '../domain/swap_contract.dart';
import '../models/swap_token_amount_formatting.dart';
import 'mobile/mobile_swap_review_header.dart' show trimSwapAmountText;
import 'one_time_address_label.dart';
import 'swap_asset_icon.dart';
import 'swap_deposit_countdown.dart';

/// The ZEC a hardware account is about to deposit for a swap or payment, and
/// what it buys. Built like the Home balance card: a dark block with the
/// amount the device signs, on a shelf with the asset it becomes.
class SwapZecDepositCard extends StatelessWidget {
  const SwapZecDepositCard({
    required this.payLabel,
    required this.payAmountText,
    required this.payFiatText,
    required this.receiveAsset,
    required this.receiveLabel,
    required this.receiveAmountText,
    required this.recipientLine,
    required this.onShowFullAddress,
    required this.expiresInLabel,
    this.expiresAt,
    this.openedAt,
    this.now,
    this.onExpired,
    this.oneTimeRefund = false,
    this.sending = false,
    this.mobile = false,
    super.key,
  });

  final String payLabel;
  final String payAmountText;
  final String payFiatText;
  final SwapAsset receiveAsset;
  final String receiveLabel;
  final String receiveAmountText;

  /// "To: ..." with the address it is delivered to.
  final AddressLine? recipientLine;
  final VoidCallback? onShowFullAddress;

  /// See [SwapDepositCountdown].
  final String expiresInLabel;
  final DateTime? expiresAt;
  final DateTime Function()? now;
  final VoidCallback? onExpired;

  /// When the order opened, for the share of its time that is left.
  final DateTime? openedAt;

  /// The swap returns unused ZEC to a one-time address.
  final bool oneTimeRefund;

  /// The signed deposit is being sent, so no time is left to decide.
  final bool sending;
  final bool mobile;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final radius = mobile ? AppRadii.xLarge : AppRadii.large;
    final secondary = AppTypography.labelLarge.copyWith(
      color: colors.text.secondary,
      fontWeight: FontWeight.w400,
    );
    final rowPadding = EdgeInsets.symmetric(
      horizontal: AppSpacing.base,
      vertical: mobile ? AppSpacing.sm + 2 : AppSpacing.sm,
    );
    final recipientLine = this.recipientLine;
    final onShowFullAddress = this.onShowFullAddress;
    return Container(
      key: const ValueKey('swap_zec_deposit_card'),
      decoration: BoxDecoration(
        color: colors.background.ground,
        borderRadius: BorderRadius.circular(radius),
        boxShadow: appSurfaceShadow(colors),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _amountBlock(context, radius),
          Padding(
            padding: rowPadding,
            child: Row(
              children: [
                SwapAssetIcon(
                  asset: receiveAsset,
                  size: 40,
                  badgeScale: 0.5,
                  overhangScale: 0.1,
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(receiveLabel, style: secondary),
                      const SizedBox(height: AppSpacing.xxs),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          groupSwapAmountText(
                            trimSwapAmountText(receiveAmountText),
                          ),
                          maxLines: 1,
                          style: kMobileSerifAmountStyle.copyWith(
                            color: colors.text.accent,
                            fontSize: mobile ? 24 : 22,
                            height: 28 / 24,
                            letterSpacing: -0.6,
                          ),
                        ),
                      ),
                      if (recipientLine != null) ...[
                        const SizedBox(height: AppSpacing.xxs),
                        AddressLineText(recipientLine, style: secondary),
                      ],
                    ],
                  ),
                ),
                if (onShowFullAddress != null) ...[
                  const SizedBox(width: AppSpacing.xs),
                  AppIconHoverButton(
                    key: const ValueKey('swap_zec_deposit_full_address'),
                    icon: AppIcons.eye,
                    semanticLabel: context.l10n.commonFullAddress,
                    onTap: onShowFullAddress,
                    size: 40,
                    iconSize: 20,
                    idleColor: colors.background.neutralSubtleOpacity,
                  ),
                ],
              ],
            ),
          ),
          if (oneTimeRefund) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.base),
              child: SizedBox(
                height: 1,
                child: ColoredBox(color: colors.border.subtle),
              ),
            ),
            Padding(
              // The label carries its own padding on the right.
              padding: rowPadding.copyWith(
                right: AppSpacing.base - AppSpacing.xs,
              ),
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(context.l10n.swapDepositRefunds, style: secondary),
                  const OneTimeAddressLabel(role: OneTimeAddressRole.refund),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _amountBlock(BuildContext context, double radius) {
    final colors = context.colors;
    final foreground = colors.text.homeCard;
    final label = AppTypography.labelLarge.copyWith(
      color: foreground,
      fontWeight: FontWeight.w400,
    );
    final amountStyle = mobile
        ? kMobileSerifAmountStyle
        : AppTypography.headlineLarge.copyWith(
            fontSize: 40,
            height: 44 / 40,
            fontWeight: FontWeight.w500,
          );
    final tickerStyle = mobile
        ? kMobileSerifTickerStyle
        : AppTypography.headlineMedium.copyWith(
            fontSize: 28,
            height: 31 / 28,
            fontWeight: FontWeight.w500,
          );
    final amount = trimSwapAmountText(payAmountText);
    final split = amount.lastIndexOf(' ');
    final number = split < 0 ? amount : amount.substring(0, split);
    final ticker = split < 0 ? '' : amount.substring(split + 1);
    return CustomPaint(
      foregroundPainter: HomeCardInset(radius),
      child: Container(
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: context.appTheme == AppThemeData.dark
              ? colors.surface.card
              : colors.background.homeCard,
          borderRadius: BorderRadius.circular(radius),
        ),
        child: Stack(
          children: [
            Positioned.fill(
              child: ExcludeSemantics(child: _CardEngraving(foreground)),
            ),
            Padding(
              padding: const EdgeInsets.all(AppSpacing.base),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _stateLine(context, foreground, label),
                  SizedBox(
                    height: mobile
                        ? AppSpacing.lg + AppSpacing.xs
                        : AppSpacing.lg,
                  ),
                  Text(
                    '$payLabel · $payFiatText',
                    style: label.copyWith(
                      color: foreground.withValues(alpha: 0.8),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  SizedBox(
                    width: double.infinity,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text.rich(
                        TextSpan(
                          text: '${groupSwapAmountText(number)} ',
                          children: [
                            TextSpan(
                              text: ticker,
                              style: tickerStyle.copyWith(color: foreground),
                            ),
                          ],
                        ),
                        maxLines: 1,
                        style: amountStyle.copyWith(color: foreground),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Whether the ZEC is out yet, and the time left to send it. Large text
  /// moves the time below the state.
  Widget _stateLine(BuildContext context, Color foreground, TextStyle label) {
    // As tall as the time left, so nothing moves when sending replaces it.
    const minHeight = BoxConstraints(minHeight: 30);
    if (sending) {
      return ConstrainedBox(
        key: const ValueKey('swap_zec_deposit_sending'),
        constraints: minHeight,
        child: Row(
          children: [
            TickerMode(
              enabled: !MediaQuery.disableAnimationsOf(context),
              child: AppIcon(AppIcons.loader, size: 20, color: foreground),
            ),
            const SizedBox(width: AppSpacing.xs),
            Flexible(
              child: Text(context.l10n.activityTitleSendingZec, style: label),
            ),
          ],
        ),
      );
    }
    return SizedBox(
      width: double.infinity,
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: AppSpacing.xs,
        runSpacing: AppSpacing.xs,
        children: [
          Text(context.l10n.swapDepositNotSentYet, style: label),
          SwapDepositCountdown(
            expiresInLabel: expiresInLabel,
            expiresAt: expiresAt,
            now: now,
            onExpired: onExpired,
            builder: (context, left, remaining) => ConstrainedBox(
              key: const ValueKey('swap_zec_deposit_time_left'),
              constraints: minHeight,
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  shape: const StadiumBorder(),
                  color: foreground.withValues(alpha: 0.1),
                ),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.xs,
                    AppSpacing.xxs,
                    AppSpacing.s,
                    AppSpacing.xxs,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox.square(
                        dimension: 16,
                        child: CustomPaint(
                          painter: _TimeLeftRing(
                            share: _shareLeft(remaining),
                            color: foreground,
                          ),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.xxs),
                      Flexible(
                        child: Text(
                          context.l10n.swapDepositTimeLeft(left),
                          style: withTabularFigures(label),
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
    );
  }

  double _shareLeft(Duration? remaining) {
    final expiresAt = this.expiresAt;
    final openedAt = this.openedAt;
    if (remaining == null || expiresAt == null || openedAt == null) return 1;
    final window = expiresAt.difference(openedAt);
    if (window <= Duration.zero) return 1;
    return (remaining.inMilliseconds / window.inMilliseconds).clamp(0.0, 1.0);
  }
}

/// The castle engraving of the record and status screens, let into the dark
/// block. The art is dark ink at a low alpha, so its light tones are drawn
/// instead: lit walls over the block, with the ink lines showing through.
class _CardEngraving extends StatelessWidget {
  const _CardEngraving(this.color);

  final Color color;

  static const _asset =
      'assets/illustrations/mobile_send_status_background.webp';

  /// How much of the art's lightness becomes opacity, and what is cut off.
  static const _gain = 0.42;
  static const _floor = -0.15;

  @override
  Widget build(BuildContext context) {
    const opaque = Color(0xFFFFFFFF);
    const clear = Color(0x00FFFFFF);
    return ShaderMask(
      blendMode: BlendMode.dstIn,
      // Clear under the amount.
      shaderCallback: (bounds) => const LinearGradient(
        stops: [0.4, 0.8],
        colors: [clear, opaque],
      ).createShader(bounds),
      child: ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (bounds) => const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: [0.1, 0.5, 0.7, 1],
          colors: [clear, opaque, opaque, Color(0x55FFFFFF)],
        ).createShader(bounds),
        child: ColorFiltered(
          colorFilter: ColorFilter.matrix([
            ...[0, 0, 0, 0, color.r * 255],
            ...[0, 0, 0, 0, color.g * 255],
            ...[0, 0, 0, 0, color.b * 255],
            ...[_gain / 3, _gain / 3, _gain / 3, 0, _floor * 255],
          ]),
          child: ClipRect(
            child: LayoutBuilder(
              builder: (context, box) => OverflowBox(
                alignment: Alignment.topLeft,
                minWidth: 0,
                maxWidth: double.infinity,
                minHeight: 0,
                maxHeight: double.infinity,
                child: Transform.translate(
                  offset: Offset(box.maxWidth * 0.2, 0),
                  child: Image.asset(
                    _asset,
                    width: box.maxWidth * 0.95,
                    fit: BoxFit.fitWidth,
                    filterQuality: FilterQuality.medium,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TimeLeftRing extends CustomPainter {
  const _TimeLeftRing({required this.share, required this.color});

  final double share;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    const stroke = 2.5;
    final bounds = (Offset.zero & size).deflate(stroke / 2);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round;
    canvas.drawOval(bounds, paint..color = color.withValues(alpha: 0.25));
    canvas.drawArc(
      bounds,
      -math.pi / 2,
      2 * math.pi * share,
      false,
      paint..color = color,
    );
  }

  @override
  bool shouldRepaint(_TimeLeftRing oldDelegate) =>
      oldDelegate.share != share || oldDelegate.color != color;
}
