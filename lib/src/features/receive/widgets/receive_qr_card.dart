import 'dart:math' as math;
import 'package:flutter/material.dart' show CircularProgressIndicator;
import 'package:flutter/widgets.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_modal_card.dart' show appModalShadow;
import 'receive_address_widgets.dart';
import 'transparent_receive_selector.dart';

/// The card and its selected tab are one Figma surface. The QR itself has no
/// second frame. Selection semantics and label masking remain in the shared
/// segmented control; its fractional position also drives the background.
class ReceiveQrCard extends StatelessWidget {
  const ReceiveQrCard({
    required this.address,
    required this.type,
    required this.loading,
    required this.quantumSafe,
    required this.scanOptimized,
    this.selector,
    this.renewing = false,
    this.onRenew,
    super.key,
  });
  final String address;
  final ReceiveAddressType type;
  final bool loading, quantumSafe, scanOptimized, renewing;
  final TransparentReceiveSelector? selector;
  final VoidCallback? onRenew;
  static const _mobile = kAppFormFactor == AppFormFactor.mobile;
  static const width = _mobile ? 280.0 : 232.0;
  static const qrSize = _mobile ? 248.0 : 200.0;

  static double stageHeight(BuildContext context, bool hasSelector) => math.max(
    _mobile ? 370 : 285,
    hasSelector
        ? (_mobile ? 296 : 248) +
              TransparentReceiveSelector.preferredHeight(context, width) +
              (_mobile ? 24 : 0)
        : 0,
  );

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final shielded = type == ReceiveAddressType.shielded;
    final selector = this.selector;
    final background = scanOptimized
        ? c.surface.qrCode
        : shielded
        ? (AppTheme.of(context) == AppThemeData.dark
              ? c.surface.card
              : c.background.inverse)
        : c.background.ground;
    Widget qr() => SizedBox.square(
      dimension: qrSize,
      child: loading
          ? const Center(child: CircularProgressIndicator())
          : ReceiveQrSurface(
              address: address,
              size: qrSize,
              paddingX: 0,
              paddingY: 0,
              type: type,
              quantumSafe: !shielded && quantumSafe,
              scanOptimized: scanOptimized,
              backgroundColor: background,
              showFrame: false,
            ),
    );
    if (!shielded && selector != null && !scanOptimized) {
      final tabHeight = TransparentReceiveSelector.preferredHeight(
        context,
        width,
      );
      final bodyHeight = _mobile ? 296.0 : 248.0;
      return Center(
        child: TransparentReceiveSelector(
          width: width,
          selected: selector.selected,
          onChanged: selector.onChanged,
          frameBuilder: (context, position, tabs) => SizedBox(
            width: width,
            height: tabHeight + bodyHeight,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned.fill(
                  child: IgnorePointer(
                    child: ExcludeSemantics(
                      child: _ReceiveJoinedBackground(position: position),
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  top: 0,
                  height: tabHeight,
                  child: tabs,
                ),
                Positioned(left: 16, top: tabHeight + 24, child: qr()),
              ],
            ),
          ),
        ),
      );
    }
    final height = shielded && !_mobile ? 256.0 : (_mobile ? 296.0 : 248.0);
    return Center(
      child: SizedBox(
        width: width,
        height: stageHeight(context, selector != null),
        child: LayoutBuilder(
          builder: (context, box) {
            final top = (box.maxHeight - height) / 2;
            return Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned(
                  left: 0,
                  right: 0,
                  top: top,
                  height: height,
                  child: DecoratedBox(
                    key: const ValueKey('receive_plain_qr_card'),
                    decoration: BoxDecoration(
                      color: background,
                      borderRadius: BorderRadius.circular(32),
                      boxShadow: appModalShadow,
                    ),
                  ),
                ),
                Positioned(left: 16, top: top + 24, child: qr()),
                if (shielded)
                  Positioned(
                    left: 0,
                    right: 0,
                    top: top + height + (_mobile ? -24 : -21),
                    child: Center(
                      child: ReceiveRenewButton(
                        key: ValueKey(
                          _mobile
                              ? 'mobile_receive_renew_shielded_address_button'
                              : 'receive_renew_shielded_address_button',
                        ),
                        renewing: renewing,
                        size: _mobile ? 40 : 48,
                        onTap: onRenew,
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _ReceiveJoinedBackground extends StatelessWidget {
  const _ReceiveJoinedBackground({required this.position});
  final double position;
  static const _mobile = kAppFormFactor == AppFormFactor.mobile;
  @override
  Widget build(BuildContext context) {
    final dark = AppTheme.of(context) == AppThemeData.dark;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final t = position.clamp(0.0, 1.0);
    // Figma Tr-BG exports (desktop: 9728:146439/146444/146463/149225;
    // mobile: 9728:142146/142150/142177/143570). Rasterized at 3x to
    // preserve the original SVG filters, then verified lossless WebP. Their
    // 28/18 shadow margins are outside the card's layout bounds.
    Widget image(bool pq) {
      final lane = _mobile ? 'mobile' : 'desktop';
      final root = _mobile
          ? 'assets/illustrations'
          : 'assets/illustrations/desktop';
      final name =
          '$root/receive_card_${lane}_${pq ? 'pq' : 'legacy'}_${dark ? 'dark' : 'light'}.webp';
      final nativeHeight = _mobile ? 346.0 : 285.0;
      final imageHeight = _mobile ? 405.5 : 345.145;
      final imageWidth = _mobile ? 336.5 : (pq ? 287.087 : 287.022);
      return LayoutBuilder(
        builder: (_, box) {
          final scale = box.maxHeight / nativeHeight;
          return Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned(
                left: _mobile ? -28 : (pq ? -27.5 : -27.022),
                top: (_mobile && pq ? -18.5 : -18) * scale,
                width: imageWidth,
                height: imageHeight * scale,
                child: Transform.flip(
                  flipX: pq != rtl,
                  child: Image.asset(
                    name,
                    fit: BoxFit.fill,
                    filterQuality: FilterQuality.high,
                  ),
                ),
              ),
            ],
          );
        },
      );
    }

    return Stack(
      clipBehavior: Clip.none,
      children: [
        // Keep the shared body opaque while the tab silhouettes crossfade.
        // Source-over compositing two half-opacity images alone would expose
        // the window through the card's padding at the animation midpoint.
        Positioned(
          left: 1,
          right: 1,
          top:
              TransparentReceiveSelector.preferredHeight(
                context,
                ReceiveQrCard.width,
              ) +
              1,
          bottom: 1,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: context.colors.background.ground,
              borderRadius: BorderRadius.circular(32),
            ),
          ),
        ),
        Positioned.fill(
          child: Opacity(opacity: 1 - t, child: image(false)),
        ),
        Positioned.fill(
          child: Opacity(opacity: t, child: image(true)),
        ),
      ],
    );
  }
}
