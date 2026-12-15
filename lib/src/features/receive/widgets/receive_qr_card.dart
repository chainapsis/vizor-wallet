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
/// segmented control. A public receiver changes its background immediately.
class ReceiveQrCard extends StatelessWidget {
  const ReceiveQrCard({
    required this.address,
    required this.type,
    required this.loading,
    required this.quantumSafe,
    required this.scanOptimized,
    this.selector,
    this.keyRequest,
    this.renewing = false,
    this.onRenew,
    this.legacyTransparentAddress,
    this.postQuantumAddress,
    super.key,
  });
  final String address;
  final ReceiveAddressType type;
  final bool loading, quantumSafe, scanOptimized, renewing;
  final TransparentReceiveSelector? selector;
  final Widget? keyRequest;
  final VoidCallback? onRenew;
  final String? legacyTransparentAddress, postQuantumAddress;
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
    if (!shielded && selector != null) {
      final singleCard = scanOptimized || keyRequest != null;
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
          frameBuilder: (context, tabs) => SizedBox(
            width: width,
            height: tabHeight + bodyHeight,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned.fill(
                  child: IgnorePointer(
                    child: ExcludeSemantics(
                      child: _ReceiveJoinedBackground(quantumSafe: quantumSafe),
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
                Positioned(
                  left: singleCard ? 0 : 16,
                  top: singleCard ? tabHeight : tabHeight + 24,
                  child: singleCard
                      ? Container(
                          width: width,
                          height: bodyHeight,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 24,
                          ),
                          decoration: BoxDecoration(
                            color:
                                keyRequest == null ||
                                    (!_mobile && !scanOptimized)
                                ? background
                                : c.surface.card,
                            borderRadius: BorderRadius.circular(32),
                          ),
                          child: keyRequest ?? qr(),
                        )
                      : _TransparentQrPair(
                          legacyAddress:
                              legacyTransparentAddress ??
                              (!quantumSafe ? address : ''),
                          postQuantumAddress:
                              postQuantumAddress ??
                              (quantumSafe ? address : ''),
                          quantumSafe: quantumSafe,
                          loading: loading,
                          background: background,
                        ),
                ),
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
  const _ReceiveJoinedBackground({required this.quantumSafe});
  final bool quantumSafe;
  static const _mobile = kAppFormFactor == AppFormFactor.mobile;
  @override
  Widget build(BuildContext context) {
    final dark = AppTheme.of(context) == AppThemeData.dark;
    final rtl = Directionality.of(context) == TextDirection.rtl;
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

    // Only the selected silhouette paints. Keep the other asset warm without
    // crossfading its rim/shadow or adding a second body underneath it.
    return IndexedStack(
      index: quantumSafe ? 1 : 0,
      children: [image(false), image(true)],
    );
  }
}

/// Keep at most the latest bitmap of each public receiver in this card. The
/// visible QR finishes first; the other known address then renders offstage.
/// No address lookup/issuance is performed here. Updating data/theme flows into
/// the bitmap's existing generation guard and disposal path.
class _TransparentQrPair extends StatefulWidget {
  const _TransparentQrPair({
    required this.legacyAddress,
    required this.postQuantumAddress,
    required this.quantumSafe,
    required this.loading,
    required this.background,
  });
  final String legacyAddress, postQuantumAddress;
  final bool quantumSafe, loading;
  final Color background;

  @override
  State<_TransparentQrPair> createState() => _TransparentQrPairState();
}

class _TransparentQrPairState extends State<_TransparentQrPair> {
  bool _preload = false;

  void _ready() {
    if (mounted && !_preload) setState(() => _preload = true);
  }

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: ReceiveQrCard.qrSize,
    child: IndexedStack(
      index: widget.quantumSafe ? 1 : 0,
      children: [
        for (final pq in [false, true])
          if (_preload || pq == widget.quantumSafe)
            _qr(pq)
          else
            const SizedBox.square(dimension: ReceiveQrCard.qrSize),
      ],
    ),
  );

  Widget _qr(bool pq) {
    final address = pq ? widget.postQuantumAddress : widget.legacyAddress;
    if (widget.loading && pq == widget.quantumSafe && address.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    return ReceiveQrSurface(
      address: address,
      size: ReceiveQrCard.qrSize,
      paddingX: 0,
      paddingY: 0,
      type: ReceiveAddressType.transparent,
      quantumSafe: pq,
      backgroundColor: widget.background,
      showFrame: false,
      onReady: _ready,
    );
  }
}
