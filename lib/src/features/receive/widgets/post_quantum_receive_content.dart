import 'package:flutter/material.dart'
    show CircularProgressIndicator, showDialog, SelectableText;
import 'package:flutter/widgets.dart';
import '../../../core/config/network_config.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/profile_pictures.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_profile_picture.dart';
import '../../../core/widgets/app_context_menu.dart';
import '../../../core/widgets/app_modal_card.dart';
import '../../../core/widgets/untranslated_details.dart';
import 'receive_address_widgets.dart';
import 'transparent_receive_selector.dart';

/// NU7 and NU8 share the Receive layout. Only the inner public-address choice
/// is conditional. QR paging and the pool label-mask transition stay paired.
class PostQuantumReceiveContent extends StatelessWidget {
  const PostQuantumReceiveContent({
    required this.type,
    required this.controller,
    required this.onTypeChanged,
    required this.onPageChanged,
    required this.shieldedAddress,
    required this.transparentAddress,
    required this.loadingShielded,
    required this.loadingTransparent,
    required this.accountName,
    this.pictureId,
    this.transparentSelector,
    this.quantumSafe = false,
    this.scanOptimized = false,
    this.renewing = false,
    this.errorText,
    this.errorDetails,
    this.onRenew,
    required this.onCopy,
    required this.onRequest,
    required this.onAbout,
    super.key,
  });
  final ReceiveAddressType type;
  final PageController controller;
  final ValueChanged<ReceiveAddressType> onTypeChanged;
  final ValueChanged<int> onPageChanged;
  final String shieldedAddress, transparentAddress, accountName;
  final String? pictureId, errorText, errorDetails;
  final bool loadingShielded,
      loadingTransparent,
      quantumSafe,
      scanOptimized,
      renewing;
  final Widget? transparentSelector;
  final VoidCallback? onRenew;
  final VoidCallback onCopy, onRequest, onAbout;
  @override
  Widget build(BuildContext context) {
    const mobile = kAppFormFactor == AppFormFactor.mobile;
    final c = context.colors, l = context.l10n;
    final dark = AppTheme.of(context) == AppThemeData.dark;
    Color qrBackground(ReceiveAddressType pool) => scanOptimized
        ? c.surface.qrCode
        : pool == ReceiveAddressType.shielded
        ? (dark ? c.background.ground : c.background.inverse)
        : (dark ? c.surface.card : c.background.ground);
    final address = type == ReceiveAddressType.shielded
        ? shieldedAddress
        : transparentAddress;
    final loading = type == ReceiveAddressType.shielded
        ? loadingShielded
        : loadingTransparent;
    const cardWidth = mobile ? 280.0 : 232.0;
    const cardHeight = mobile ? 296.0 : 248.0;
    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: box.maxHeight),
          child: Center(
            child: Padding(
              padding: EdgeInsets.symmetric(
                vertical: mobile ? 16 : 24,
                horizontal: 12,
              ),
              child: SizedBox(
                width: 420,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (!mobile) ...[
                      Text(
                        l.receiveTitle(kZcashDefaultCurrencyTicker),
                        style: AppTypography.headlineLarge.copyWith(
                          color: c.text.accent,
                        ),
                      ),
                      const SizedBox(height: 24),
                    ],
                    AnimatedBuilder(
                      animation: controller,
                      builder: (context, _) => ReceiveTabs(
                        selectedType: type,
                        onChanged: onTypeChanged,
                        width: mobile ? 300 : 244,
                        height: mobile ? 44 : 38,
                        labelStyle: AppTypography.labelLarge,
                        labelFontWeight: FontWeight.w500,
                        position:
                            controller.hasClients &&
                                controller.position.haveDimensions
                            ? controller.page
                            : type.index.toDouble(),
                      ),
                    ),
                    const SizedBox(height: 24),
                    SizedBox(
                      height: transparentSelector != null
                          ? cardHeight +
                                (mobile ? 24 : 0) +
                                TransparentReceiveSelector.preferredHeight(
                                  context,
                                  cardWidth,
                                )
                          : (mobile ? 332 : 280),
                      child: _ReceivePagerFade(
                        child: PageView(
                          key: ValueKey(
                            mobile
                                ? 'mobile_receive_qr_pager'
                                : 'receive_qr_pager',
                          ),
                          controller: controller,
                          onPageChanged: onPageChanged,
                          allowImplicitScrolling: true,
                          clipBehavior: Clip.none,
                          children: [
                            for (final pool in ReceiveAddressType.values)
                              Center(
                                child: Column(
                                  key: ValueKey(
                                    '${mobile ? 'mobile_receive_qr_' : 'receive_qr_'}${pool.name}',
                                  ),
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (pool ==
                                            ReceiveAddressType.transparent &&
                                        transparentSelector != null)
                                      SizedBox(
                                        width: cardWidth,
                                        child: transparentSelector!,
                                      ),
                                    Stack(
                                      clipBehavior: Clip.none,
                                      alignment: Alignment.bottomCenter,
                                      children: [
                                        Container(
                                          width: cardWidth,
                                          height: cardHeight,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 16,
                                            vertical: 24,
                                          ),
                                          decoration: BoxDecoration(
                                            color: qrBackground(pool),
                                            borderRadius: BorderRadius.circular(
                                              24,
                                            ),
                                          ),
                                          child:
                                              (pool ==
                                                      ReceiveAddressType
                                                          .shielded
                                                  ? loadingShielded
                                                  : loadingTransparent)
                                              ? const Center(
                                                  child:
                                                      CircularProgressIndicator(),
                                                )
                                              : ReceiveQrSurface(
                                                  address:
                                                      pool ==
                                                          ReceiveAddressType
                                                              .shielded
                                                      ? shieldedAddress
                                                      : transparentAddress,
                                                  size: mobile ? 248 : 200,
                                                  paddingX: 0,
                                                  paddingY: 0,
                                                  type: pool,
                                                  quantumSafe:
                                                      pool ==
                                                          ReceiveAddressType
                                                              .transparent &&
                                                      quantumSafe,
                                                  scanOptimized: scanOptimized,
                                                  backgroundColor: qrBackground(
                                                    pool,
                                                  ),
                                                ),
                                        ),
                                        if (pool == ReceiveAddressType.shielded)
                                          Transform.translate(
                                            offset: const Offset(0, 16),
                                            child: ReceiveRenewButton(
                                              key: const ValueKey(
                                                'receive_renew_shielded_address_button',
                                              ),
                                              renewing: renewing,
                                              size: 40,
                                              onTap: onRenew,
                                            ),
                                          ),
                                      ],
                                    ),
                                    if (pool == ReceiveAddressType.shielded)
                                      const SizedBox(height: 16),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 24),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        AppProfilePicture(
                          profilePictureId:
                              pictureId ?? kDefaultProfilePictureId,
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            accountName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTypography.labelMedium.copyWith(
                              color: c.text.accent,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    AnimatedBuilder(
                      animation: controller,
                      builder: (context, _) {
                        final position =
                            controller.hasClients &&
                                controller.position.haveDimensions
                            ? controller.page!
                            : type.index.toDouble();
                        final arrival = (position - type.index).abs().clamp(
                          0.0,
                          1.0,
                        );
                        const handover = .65;
                        final showSelected = arrival <= handover;
                        final shown = showSelected
                            ? type
                            : ReceiveAddressType.values[position.round().clamp(
                                0,
                                1,
                              )];
                        final opacity = showSelected
                            ? 1 - arrival / handover
                            : (arrival - handover) / (1 - handover);
                        final current = shown == ReceiveAddressType.shielded
                            ? shieldedAddress
                            : transparentAddress;
                        if (current.isEmpty) return const SizedBox(height: 24);
                        return Opacity(
                          opacity: opacity.clamp(0, 1),
                          child: Transform.translate(
                            offset: Offset(
                              (Directionality.of(context) == TextDirection.rtl
                                      ? 1
                                      : -1) *
                                  (position - shown.index) *
                                  12,
                              0,
                            ),
                            child: ReceiveAddressLine(
                              key: ValueKey(
                                '${mobile ? 'mobile_receive_address_line_' : 'receive_address_line_'}${shown.name}',
                              ),
                              type: shown,
                              address: current,
                              onShowHelp: onAbout,
                              scaleToFit: mobile,
                              showHelp: false,
                              textStyle: AppTypography.labelLarge.copyWith(
                                fontWeight: FontWeight.w500,
                                letterSpacing: -.06,
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                    if (type == ReceiveAddressType.transparent &&
                        quantumSafe) ...[
                      const SizedBox(height: 12),
                      SizedBox(
                        width: 250,
                        child: Text(
                          l.receiveQuantumSafeLanding,
                          textAlign: TextAlign.center,
                          style: AppTypography.bodySmall.copyWith(
                            color: c.text.secondary,
                          ),
                        ),
                      ),
                    ],
                    if (errorText != null) ...[
                      const SizedBox(height: 12),
                      Text(
                        errorText!,
                        textAlign: TextAlign.center,
                        style: AppTypography.bodyMedium.copyWith(
                          color: c.text.secondary,
                        ),
                      ),
                    ],
                    if (errorText != null)
                      ...untranslatedDetailsButton(errorDetails),
                    const SizedBox(height: 24),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (!mobile)
                          ReceiveCopyAddressButton(
                            key: ValueKey(
                              type == ReceiveAddressType.shielded
                                  ? 'receive_copy_shielded_address_button'
                                  : 'receive_copy_transparent_address_button',
                            ),
                            label: l.commonCopyAddress,
                            type: type,
                            enabled: address.isNotEmpty && !loading,
                            onTap: onCopy,
                            compact: true,
                            quantumSafe: quantumSafe,
                          )
                        else
                          AppButton(
                            key: const ValueKey('mobile_receive_copy'),
                            onPressed: address.isEmpty || loading
                                ? null
                                : onCopy,
                            leading: AppIcon(
                              type == ReceiveAddressType.shielded
                                  ? AppIcons.shieldKeyhole
                                  : quantumSafe
                                  ? AppIcons.postQuantum
                                  : AppIcons.transparentBalance,
                              size: 16,
                            ),
                            child: Text(
                              l.commonCopyAddress,
                              semanticsLabel:
                                  type == ReceiveAddressType.shielded
                                  ? l.commonCopyShieldedAddress
                                  : quantumSafe
                                  ? l.receiveCopyPostQuantumAddress
                                  : l.receiveCopyTransparentAddress,
                            ),
                          ),
                        const SizedBox(width: 8),
                        _ReceiveOptions(
                          address: address,
                          poolName: type == ReceiveAddressType.shielded
                              ? l.poolShielded
                              : quantumSafe
                              ? l.poolQuantumSafe
                              : l.poolTransparent,
                          quantumSafe: quantumSafe,
                          onRequest: onRequest,
                          onAbout: onAbout,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ReceiveOptions extends StatefulWidget {
  const _ReceiveOptions({
    required this.address,
    required this.poolName,
    required this.quantumSafe,
    required this.onRequest,
    required this.onAbout,
  });
  final String address, poolName;
  final bool quantumSafe;
  final VoidCallback onRequest, onAbout;
  @override
  State<_ReceiveOptions> createState() => _OptionsState();
}

class _OptionsState extends State<_ReceiveOptions> {
  final _portal = OverlayPortalController();
  final _link = LayerLink();
  bool _open = false;
  void _dismiss() {
    _portal.hide();
    if (mounted) setState(() => _open = false);
  }

  void _toggle() {
    if (_open) {
      _dismiss();
    } else {
      setState(() => _open = true);
      _portal.show();
    }
  }

  void _action(VoidCallback action) {
    _dismiss();
    action();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_open,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) _dismiss();
    },
    child: CompositedTransformTarget(
      link: _link,
      child: OverlayPortal(
        controller: _portal,
        overlayChildBuilder: (context) => Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _dismiss,
              ),
            ),
            CompositedTransformFollower(
              link: _link,
              targetAnchor: Alignment.bottomRight,
              followerAnchor: Alignment.topRight,
              offset: const Offset(0, 8),
              child: AppContextMenu(
                width: 240,
                children: [
                  AppContextMenuItem(
                    key: const ValueKey('receive_show_address_button'),
                    height: kAppFormFactor == AppFormFactor.mobile ? 44 : 26,
                    iconName: AppIcons.qr,
                    label: context.l10n.receiveShowPoolAddress(widget.poolName),
                    onTap: () => _action(
                      () => showDialog<void>(
                        context: context,
                        builder: (_) => Center(
                          child: AppModalCard(
                            child: SelectableText(
                              widget.address,
                              style: AppTypography.bodyMedium.copyWith(
                                color: context.colors.text.accent,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  AppContextMenuItem(
                    key: const ValueKey('receive_request_button'),
                    height: kAppFormFactor == AppFormFactor.mobile ? 44 : 26,
                    iconName: AppIcons.coins,
                    label: context.l10n.receiveRequestPoolZec(
                      widget.poolName,
                      kZcashDefaultCurrencyTicker,
                    ),
                    onTap: () => _action(widget.onRequest),
                  ),
                  AppContextMenuItem(
                    key: const ValueKey('receive_about_button'),
                    height: kAppFormFactor == AppFormFactor.mobile ? 44 : 26,
                    iconName: AppIcons.help,
                    label: widget.quantumSafe
                        ? context.l10n.receiveAboutPostQuantumVault
                        : context.l10n.receiveAboutPoolAddresses(
                            widget.poolName,
                          ),
                    onTap: () => _action(widget.onAbout),
                  ),
                ],
              ),
            ),
          ],
        ),
        child: AppButton(
          key: const ValueKey('receive_options'),
          variant: AppButtonVariant.secondary,
          onPressed: widget.address.isEmpty ? null : _toggle,
          child: const RotatedBox(
            quarterTurns: 1,
            child: AppIcon(AppIcons.options),
          ),
        ),
      ),
    ),
  );
}

class _ReceivePagerFade extends StatelessWidget {
  const _ReceivePagerFade({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => ShaderMask(
    blendMode: BlendMode.dstIn,
    shaderCallback: (rect) => const LinearGradient(
      colors: [
        Color(0x00FFFFFF),
        Color(0xFFFFFFFF),
        Color(0xFFFFFFFF),
        Color(0x00FFFFFF),
      ],
      stops: [0, .025, .975, 1],
    ).createShader(rect),
    child: child,
  );
}
