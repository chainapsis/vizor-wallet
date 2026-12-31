import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../providers/account_models.dart';
import '../../../core/config/network_config.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/profile_pictures.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_profile_picture.dart';
import '../../../core/widgets/app_context_menu.dart';
import '../../../core/widgets/app_tappable.dart';
import '../../../core/widgets/untranslated_details.dart';
import 'receive_address_widgets.dart';
import 'transparent_receive_selector.dart';
import 'receive_qr_card.dart';
import 'hardware_receive_prompt.dart';
import 'quantum_safe_vault_key.dart';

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
    this.signer,
    this.renewing = false,
    this.errorText,
    this.errorDetails,
    this.onRetry,
    this.hardwarePrompt,
    this.onScanVaultAccount,
    this.onPrivateQueriesSettings,
    required this.onKeyHelp,
    this.onRenew,
    this.legacyTransparentAddress,
    this.postQuantumAddress,
    required this.onCopy,
    this.onCopyPq,
    this.onVerifyPq,
    this.scrollingHeader,
    this.onMobileOptions,
    this.onRequest,
    this.onShare,
    required this.onAbout,
    super.key,
  }) : assert(
         kAppFormFactor == AppFormFactor.mobile
             ? onMobileOptions != null
             : onRequest != null,
       );
  final ReceiveAddressType type;
  final PageController controller;
  final ValueChanged<ReceiveAddressType> onTypeChanged;
  final ValueChanged<int> onPageChanged;
  final String shieldedAddress, transparentAddress, accountName;
  final String? legacyTransparentAddress, postQuantumAddress;
  final String? pictureId, errorText, errorDetails;
  final bool loadingShielded, loadingTransparent, quantumSafe, renewing;
  final TransparentReceiveSelector? transparentSelector;
  final VoidCallback? onRenew;
  final VoidCallback? onRetry;
  final HardwareSignerKind? signer;
  final HardwareReceivePrompt? hardwarePrompt;
  final VoidCallback? onScanVaultAccount;

  /// Set when Private queries keep the Post-quantum address from being
  /// checked: the card explains it and offers the setting instead of a QR.
  final VoidCallback? onPrivateQueriesSettings;
  final ValueChanged<HardwareSignerKind> onKeyHelp;
  final VoidCallback onCopy, onAbout;
  final VoidCallback? onCopyPq;
  final VoidCallback? onVerifyPq;
  final VoidCallback? onRequest;

  /// Desktop only: shares the address from the options menu. Null hides it.
  final ValueChanged<BuildContext>? onShare;
  final ValueChanged<BuildContext>? onMobileOptions;
  final Widget? scrollingHeader;
  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: _layout);

  Widget _layout(BuildContext context, BoxConstraints box) {
    const mobile = kAppFormFactor == AppFormFactor.mobile;
    final c = context.colors, l = context.l10n;
    final address = type == ReceiveAddressType.shielded
        ? shieldedAddress
        : transparentAddress;
    final pq = type == ReceiveAddressType.transparent && quantumSafe;
    final addressStyle = mobile
        ? AppTypography.labelLarge
        : AppTypography.bodyLarge.copyWith(fontWeight: FontWeight.w600);
    final addressHeight = addressStyle.fontSize! * addressStyle.height!;
    final hardware = signer != null && transparentSelector != null;
    final prompt = pq ? hardwarePrompt : null;
    final gap = hardware
        ? (mobile ? 10.0 : 8.0)
        : (mobile ? AppSpacing.s : AppSpacing.xs);
    final identity = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            AppProfilePicture(
              profilePictureId: pictureId ?? kDefaultProfilePictureId,
              size: mobile
                  ? AppProfilePictureSize.large
                  : AppProfilePictureSize.medium,
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                accountName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTypography.labelLarge.copyWith(
                  fontWeight: FontWeight.w400,
                  color: c.text.accent,
                ),
              ),
            ),
          ],
        ),
        SizedBox(height: gap),
        if (prompt != null)
          Text(
            prompt.title(l),
            textAlign: TextAlign.center,
            style: addressStyle.copyWith(
              color: c.text.accent,
              fontWeight: FontWeight.w600,
            ),
          )
        else if (address.isEmpty)
          SizedBox(height: addressHeight)
        else
          ReceiveAddressLine(
            key: ValueKey(
              '${mobile ? 'mobile_receive_address_line_' : 'receive_address_line_'}${type.name}',
            ),
            type: type,
            address: address,
            onShowHelp: onAbout,
            scaleToFit: true,
            showHelp: false,
            height: addressHeight,
            textStyle: addressStyle,
          ),
      ],
    );
    final description = Padding(
      padding: EdgeInsets.only(top: gap),
      child: SizedBox(
        width: hardware ? (mobile ? 250 : 218) : (mobile ? 246 : 190),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: hardware ? (mobile ? 50 : 40) : 0,
          ),
          child: Consumer(
            builder: (context, ref, _) {
              final message =
                  prompt?.message(l, ref) ?? l.receiveQuantumSafeLanding;
              return Text(
                // Keep the hyphenated term together, preserving the spoken label.
                prompt == null ? message.replaceAll('-', '-\u2060') : message,
                semanticsLabel: message,
                textAlign: TextAlign.center,
                style:
                    (mobile
                            ? AppTypography.bodyMedium
                            : AppTypography.bodySmall)
                        .copyWith(color: c.text.secondary),
              );
            },
          ),
        ),
      ),
    );
    const mobileHardwareActionWidth = 192.0;
    final split = mobile && box.maxWidth >= 560;
    final dock = hardware && !split && box.maxHeight < (mobile ? 720 : 650);
    final needsVaultKey = pq && onScanVaultAccount != null;
    final primary =
        (needsVaultKey
            ? QuantumSafeVaultKey(
                key: mobile ? ValueKey(prompt?.accountUuid) : null,
                accountName: accountName,
                pictureId: pictureId,
                onScan: onScanVaultAccount!,
              )
            : prompt?.primary(context)) ??
        (mobile
            ? LayoutBuilder(
                builder: (context, constraints) => IntrinsicWidth(
                  child: AppButton(
                    constrainContent: true,
                    growWithContent: true,
                    key: const ValueKey('mobile_receive_copy'),
                    contentPadding: hardware || constraints.maxWidth < 180
                        ? const EdgeInsets.symmetric(horizontal: AppSpacing.xs)
                        : null,
                    height: 44,
                    onPressed: address.isEmpty ? null : onCopy,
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
                      textAlign: TextAlign.center,
                      semanticsLabel: type == ReceiveAddressType.shielded
                          ? l.commonCopyShieldedAddress
                          : quantumSafe
                          ? l.receiveCopyPostQuantumAddress
                          : l.receiveCopyTransparentAddress,
                    ),
                  ),
                ),
              )
            : ReceiveCopyAddressButton(
                key: const ValueKey('receive_copy_address_button'),
                label: l.commonCopyAddress,
                type: type,
                enabled: address.isNotEmpty,
                onTap: onCopy,
                compact: true,
                quantumSafe: quantumSafe,
              ));
    final actions = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: mobile
              ? SizedBox(
                  width: hardware ? mobileHardwareActionWidth : null,
                  child: primary,
                )
              // Copy and the hardware setup actions hug their labels, but
              // never shrink below the English Copy button.
              : IntrinsicWidth(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minWidth: 140),
                    child: primary,
                  ),
                ),
        ),
        const SizedBox(width: AppSpacing.xs),
        if (prompt != null && !needsVaultKey)
          prompt.secondary(context, onKeyHelp)
        else if (mobile)
          Builder(
            builder: (anchor) => AppButton(
              key: const ValueKey('receive_options'),
              variant: AppButtonVariant.secondary,
              height: 44,
              minWidth: 44,
              contentPadding: EdgeInsets.zero,
              onPressed: address.isEmpty
                  ? null
                  : () => onMobileOptions!(anchor),
              child: const RotatedBox(
                quarterTurns: 1,
                child: AppIcon(AppIcons.options),
              ),
            ),
          )
        else
          _ReceiveOptions(
            address: address,
            poolName: type == ReceiveAddressType.shielded
                ? l.poolShielded
                : quantumSafe
                ? l.poolQuantumSafe
                : l.poolTransparent,
            quantumSafe: pq,
            onShare: onShare,
            onVerifyPq: type == ReceiveAddressType.shielded ? onVerifyPq : null,
            onCopyPq: type == ReceiveAddressType.shielded ? onCopyPq : null,
            onRequest: onRequest!,
            onAbout: onAbout,
          ),
      ],
    );
    // Reserve the same information and action slots for all three receivers.
    // A PQ explanation rearranges content inside them, not the whole page.
    final bottom = TweenAnimationBuilder<double>(
      tween: Tween(begin: pq ? 1 : 0, end: pq ? 1 : 0),
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 160),
      curve: Curves.easeOutCubic,
      builder: (context, progress, _) => ConstrainedBox(
        key: const ValueKey('receive_details_slot'),
        constraints: BoxConstraints(
          minHeight: dock
              ? 0
              : mobile
              ? 210
              : 180,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: hardware
              ? MainAxisAlignment.center
              : MainAxisAlignment.start,
          children: [
            if (mobile && !hardware) SizedBox(height: 16 - 6.5 * progress),
            ConstrainedBox(
              constraints: BoxConstraints(
                // Hold the account, address/title and two lines of guidance
                // steady across setup, retry, and the usable address.
                minHeight: hardware
                    ? (mobile ? 119 : 104)
                    : mobile
                    ? 110 + 13 * progress
                    : 110,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  identity,
                  if (progress > 0)
                    ExcludeSemantics(
                      excluding: !pq,
                      child: ClipRect(
                        child: Align(
                          alignment: Alignment.topCenter,
                          heightFactor: progress,
                          // Collapse the reserved space smoothly, but never
                          // label a newly selected Legacy address as PQ.
                          child: Opacity(
                            opacity: pq ? progress : 0,
                            child: description,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (errorText != null || onRetry != null) ...[
              const SizedBox(height: 12),
              if (errorText != null)
                Text(
                  errorText!,
                  textAlign: TextAlign.center,
                  style: AppTypography.bodyMedium.copyWith(
                    color: c.text.secondary,
                  ),
                ),
              ...untranslatedDetailsButton(errorDetails),
              if (onRetry != null)
                AppButton(
                  variant: AppButtonVariant.ghost,
                  onPressed: onRetry,
                  child: Text(l.commonRetry),
                ),
            ],
            SizedBox(height: hardware ? 20 : 24),
            if (!dock) actions,
            if (!hardware) SizedBox(height: mobile ? 16 - 6.5 * progress : 10),
          ],
        ),
      ),
    );
    const pagerWidth = 304.0;
    final pager = SizedBox(
      height: ReceiveQrCard.stageHeight(context, transparentSelector != null),
      child: _ReceivePagerFade(
        child: PageView(
          key: ValueKey(
            mobile ? 'mobile_receive_qr_pager' : 'receive_qr_pager',
          ),
          controller: controller,
          onPageChanged: onPageChanged,
          allowImplicitScrolling: true,
          clipBehavior: split ? Clip.hardEdge : Clip.none,
          children: [
            for (final pool in ReceiveAddressType.values)
              AnimatedBuilder(
                animation: controller,
                builder: (context, child) {
                  if (!split) return child!;
                  final page =
                      controller.hasClients &&
                          controller.position.haveDimensions
                      ? controller.page ?? type.index.toDouble()
                      : type.index.toDouble();
                  return Opacity(
                    opacity: (1 - (page - pool.index).abs()).clamp(0.0, 1.0),
                    child: child,
                  );
                },
                child: KeyedSubtree(
                  key: ValueKey(
                    '${mobile ? 'mobile_receive_qr_' : 'receive_qr_'}${pool.name}',
                  ),
                  child: ReceiveQrCard(
                    address: pool == ReceiveAddressType.shielded
                        ? shieldedAddress
                        : transparentAddress,
                    type: pool,
                    loading: pool == ReceiveAddressType.shielded
                        ? loadingShielded
                        : loadingTransparent,
                    quantumSafe: quantumSafe,
                    scanOptimized:
                        signer == HardwareSignerKind.keystone ||
                        signer == HardwareSignerKind.vault,
                    legacyTransparentAddress: legacyTransparentAddress,
                    postQuantumAddress: postQuantumAddress,
                    selector: transparentSelector,
                    placeholder: pool == ReceiveAddressType.transparent
                        ? hardwarePrompt?.placeholder(context) ??
                              (onPrivateQueriesSettings == null
                                  ? null
                                  : _PrivateQueriesPlaceholder(
                                      onSettings: onPrivateQueriesSettings!,
                                    ))
                        : null,
                    renewing: renewing,
                    onRenew: onRenew,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    final content = SingleChildScrollView(
      key: mobile ? const ValueKey('mobile_receive_wide_scroll') : null,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ?scrollingHeader,
          ConstrainedBox(
            constraints: BoxConstraints(minHeight: dock ? 0 : box.maxHeight),
            child: Center(
              child: Padding(
                padding: EdgeInsets.only(
                  left: mobile ? 16 : 12,
                  right: mobile ? 16 : 12,
                  top: dock
                      ? 0
                      : mobile
                      ? AppSpacing.s
                      : AppSpacing.md,
                  bottom: mobile ? 0 : 16,
                ),
                child: SizedBox(
                  width: split
                      ? double.infinity
                      : mobile
                      ? 361
                      : 396,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (mobile)
                        SizedBox(height: dock ? 0 : 15.5)
                      else ...[
                        Text(
                          l.receiveTitle(kZcashDefaultCurrencyTicker),
                          style: AppTypography.headlineLarge.copyWith(
                            fontWeight: FontWeight.w500,
                            color: c.text.accent,
                          ),
                        ),
                        const SizedBox(height: AppSpacing.md),
                      ],
                      AnimatedBuilder(
                        animation: controller,
                        builder: (context, _) => ReceiveTabs(
                          selectedType: type,
                          onChanged: onTypeChanged,
                          width: mobile ? 284 : 244,
                          height: mobile ? 44 : 38,
                          themeSelection: true,
                          labelStyle: AppTypography.labelLarge,
                          labelFontWeight: FontWeight.w500,
                          position:
                              controller.hasClients &&
                                  controller.position.haveDimensions
                              ? controller.page
                              : type.index.toDouble(),
                        ),
                      ),
                      SizedBox(height: mobile ? 16 : 24),
                      // Keep the pager mounted across changes in window width.
                      Flex(
                        direction: split ? Axis.horizontal : Axis.vertical,
                        mainAxisSize: MainAxisSize.min,
                        spacing: mobile ? AppSpacing.sm : AppSpacing.md,
                        children: [
                          SizedBox(
                            width: split ? pagerWidth : double.infinity,
                            child: pager,
                          ),
                          SizedBox(
                            key: mobile
                                ? ValueKey(
                                    split
                                        ? 'mobile_receive_split'
                                        : 'mobile_receive_stacked',
                                  )
                                : null,
                            width: split
                                ? box.maxWidth - 3 * AppSpacing.sm - pagerWidth
                                : double.infinity,
                            child: bottom,
                          ),
                        ],
                      ),
                      SizedBox(height: mobile ? 15.5 : 8),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
    if (!dock) return content;
    // Keep both actions reachable without scrolling a short window. The
    // QR keeps its scan geometry and scrolls with the address above them.
    return Column(
      children: [
        Expanded(child: content),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          child: actions,
        ),
      ],
    );
  }
}

class _ReceiveOptions extends StatefulWidget {
  const _ReceiveOptions({
    required this.address,
    required this.poolName,
    required this.quantumSafe,
    required this.onShare,
    required this.onCopyPq,
    required this.onVerifyPq,
    required this.onRequest,
    required this.onAbout,
  });
  final String address, poolName;
  final bool quantumSafe;
  final ValueChanged<BuildContext>? onShare;
  final VoidCallback? onCopyPq;
  final VoidCallback? onVerifyPq;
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
                width: null,
                raised: true,
                // 36px trigger, with the 8px gap on both sides when flipped.
                anchorSpan: 36 + AppSpacing.xs * 2,
                children: [
                  if (widget.onCopyPq case final copy?) ...[
                    AppContextMenuItem(
                      key: const ValueKey('receive_copyPq_button'),
                      height: 32,
                      iconName: AppIcons.copy,
                      label: context.l10n.receiveCopyPqAddress,
                      onTap: () => _action(copy),
                    ),
                    const SizedBox(height: AppSpacing.xxs),
                  ],
                  if (widget.onVerifyPq case final verify?) ...[
                    AppContextMenuItem(
                      key: const ValueKey('receive_verifyPq_button'),
                      height: 32,
                      iconName: AppIcons.vizorVault,
                      label: context.l10n.receiveVerifyPqAddress,
                      onTap: () => _action(verify),
                    ),
                    const SizedBox(height: AppSpacing.xxs),
                  ],
                  if (widget.onShare case final onShare?) ...[
                    AppContextMenuItem(
                      key: const ValueKey('receive_share_address_button'),
                      height: 32,
                      iconName: AppIcons.share,
                      label: context.l10n.receiveSharePoolAddress(
                        widget.poolName,
                      ),
                      onTap: () => _action(() => onShare(this.context)),
                    ),
                    const SizedBox(height: AppSpacing.xxs),
                  ],
                  AppContextMenuItem(
                    key: const ValueKey('receive_request_button'),
                    height: 32,
                    iconName: AppIcons.request,
                    label: context.l10n.receiveRequestPoolZec(
                      widget.poolName,
                      kZcashDefaultCurrencyTicker,
                    ),
                    onTap: () => _action(widget.onRequest),
                  ),
                  const SizedBox(height: AppSpacing.xxs),
                  const AppContextMenuDivider(),
                  const SizedBox(height: AppSpacing.xxs),
                  AppContextMenuItem(
                    key: const ValueKey('receive_about_button'),
                    height: 32,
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
          height: 36,
          minWidth: 36,
          contentPadding: EdgeInsets.zero,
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
  Widget build(BuildContext context) => Stack(
    clipBehavior: Clip.none,
    children: [
      // The fade and clip cover the same horizontal bounds. Include the card's
      // outer shadows vertically so neither they nor the floating renew button
      // are cut by the pager's nominal stage height.
      Positioned(
        left: 0,
        right: 0,
        top: -64,
        bottom: -64,
        child: ClipRect(
          child: ShaderMask(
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
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 64),
              child: child,
            ),
          ),
        ),
      ),
    ],
  );
}

/// In place of the Post-quantum QR while Private queries is on: what can't be
/// done yet, and a way to the setting. It doesn't ask to turn it off.
class _PrivateQueriesPlaceholder extends StatelessWidget {
  const _PrivateQueriesPlaceholder({required this.onSettings});
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) {
    final c = context.colors, l = context.l10n;
    // The card is a fixed square; larger text scrolls rather than clipping.
    const mobile = kAppFormFactor == AppFormFactor.mobile;
    final body = mobile ? AppTypography.bodyMedium : AppTypography.bodySmall;
    return Center(
      key: const ValueKey('receive_private_queries_placeholder'),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              l.receivePostQuantumPrivateQueriesTitle,
              textAlign: TextAlign.center,
              style: AppTypography.bodyMedium.copyWith(
                fontWeight: FontWeight.w600,
                color: c.text.accent,
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              l.receivePostQuantumPrivateQueriesBody,
              textAlign: TextAlign.center,
              style: body.copyWith(color: c.text.secondary),
            ),
            // The vault notice's text action, with room for a 24pt target.
            AppTappable(
              key: const ValueKey('receive_private_queries_settings'),
              onTap: onSettings,
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.xs),
                child: Text(
                  l.postQuantumPrivateQueriesSettings,
                  style: AppTypography.bodyMedium.copyWith(
                    fontWeight: FontWeight.w600,
                    color: c.text.accent,
                    decoration: TextDecoration.underline,
                    decorationColor: c.text.accent,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
