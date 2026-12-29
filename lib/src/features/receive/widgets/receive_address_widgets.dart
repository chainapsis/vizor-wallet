import '../../../core/widgets/app_button.dart';

/// Receive-address building blocks shared by the desktop receive screen
/// and the mobile receive screen: the shielded/transparent segmented
/// tabs, the QR surface with the embedded pool badge, the renew button,
/// the compact address line, and the copy button.

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show CircularProgressIndicator, Colors;
import 'package:flutter/physics.dart';
import 'package:flutter/widgets.dart';
import 'package:pretty_qr_code/pretty_qr_code.dart';

import '../../../core/formatting/address_display.dart';
import '../../../../main.dart' show log;
import '../../../core/config/network_config.dart'
    show kZcashDefaultCurrencyTicker;
import '../../../core/l10n/l10n.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_segmented_control.dart';
import '../../../core/widgets/dot_qr_shape.dart';

/// Which receiving pool an address belongs to.
enum ReceiveAddressType { shielded, transparent }

class ReceiveTabs extends StatelessWidget {
  const ReceiveTabs({
    required this.selectedType,
    required this.onChanged,
    this.width = 256,
    this.height = 36,
    this.iconSize = AppIconSize.medium,
    this.iconGap = AppSpacing.xxs,
    this.labelStyle,
    this.labelFontWeight = FontWeight.w400,
    this.alwaysDarkSelected = false,
    this.themeSelection = false,
    this.position,
    super.key,
  });

  final ReceiveAddressType selectedType;
  final ValueChanged<ReceiveAddressType> onChanged;

  /// 256 matches the desktop pane; mobile stretches wider.
  final double width;

  /// 36 matches the desktop pane; the mobile receive frame uses 44.
  final double height;
  final double iconSize;
  final double iconGap;
  final TextStyle? labelStyle;
  final FontWeight? labelFontWeight;

  /// Mobile Figma keeps the selected segment dark on both tabs; the
  /// desktop pane lightens it on the transparent tab.
  final bool alwaysDarkSelected;

  /// The new Receive design uses one theme-based selected color for both pools.
  final bool themeSelection;

  /// Pager page to track mid-swipe; see [AppSegmentedControl.position].
  final double? position;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    // 0 is the dark shielded chip, 1 the light transparent one; a tracked
    // position blends them mid-slide instead of flipping halfway.
    final lightness = themeSelection || alwaysDarkSelected
        ? 0.0
        : position?.clamp(0.0, 1.0) ??
              (selectedType == ReceiveAddressType.shielded ? 0.0 : 1.0);
    final activeBg = Color.lerp(
      colors.background.inverse,
      const Color(0xFFF7F7F7),
      lightness,
    )!;
    final activeText = Color.lerp(
      colors.text.inverse,
      const Color(0xFF141818),
      lightness,
    )!;

    return AppSegmentedControl<ReceiveAddressType>(
      key: const ValueKey('receive_address_type_tabs'),
      width: width,
      height: height,
      selected: selectedType,
      onChanged: onChanged,
      backgroundColor: themeSelection ? colors.background.ground : null,
      selectedBackground: activeBg,
      selectedForeground: activeText,
      indicatorKey: const ValueKey('receive_address_type_tabs_indicator'),
      iconSize: iconSize,
      iconGap: iconGap,
      labelStyle: labelStyle,
      labelFontWeight: labelFontWeight,
      position: position,
      segments: [
        AppSegment(
          value: ReceiveAddressType.shielded,
          label: context.l10n.poolShielded,
          icon: AppIcons.shieldKeyhole,
          key: ValueKey('receive_address_type_tab_shielded'),
        ),
        AppSegment(
          value: ReceiveAddressType.transparent,
          label: context.l10n.poolTransparent,
          icon: AppIcons.transparentBalance,
          key: ValueKey('receive_address_type_tab_transparent'),
        ),
      ],
    );
  }
}

const _scanOptimizedQrInk = Color(0xFF000000);

class ReceiveQrSurface extends StatelessWidget {
  const ReceiveQrSurface({
    required this.address,
    required this.size,
    required this.paddingX,
    required this.paddingY,
    required this.type,
    this.badgeSize = 48,
    this.quantumSafe = false,
    this.scanOptimized = false,
    this.backgroundColor,
    this.showFrame = true,
    this.onReady,
    super.key,
  });

  static const _wrapperRadius = 32.0;

  final String address;
  final double size;
  final double paddingX;
  final double paddingY;
  final ReceiveAddressType type;

  /// Diameter of the embedded pool badge — 48 on desktop, 56 in the
  /// mobile receive frame.
  final double badgeSize;

  /// Keystone scans this QR to verify the address on the device, and its
  /// decoder rejects the inverted surface and the round finder patterns. When
  /// set, draw black square modules on the theme-invariant QR surface instead.
  final bool scanOptimized;
  final bool quantumSafe;
  final Color? backgroundColor;

  /// The surrounding card owns its background and border in the new layout.
  final bool showFrame;

  /// Signals that the current address/style bitmap has finished rendering.
  final VoidCallback? onReady;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = AppTheme.of(context) == AppThemeData.dark;
    final isShielded = type == ReceiveAddressType.shielded;
    final usesDarkQrSurface = !scanOptimized && (isDark || isShielded);
    final qrColor = scanOptimized
        ? _scanOptimizedQrInk
        : usesDarkQrSurface
        ? (isDark ? colors.text.accent : colors.text.inverse)
        : colors.text.accent;
    final qrBackground = scanOptimized
        ? colors.surface.qrCode
        : backgroundColor ??
              (usesDarkQrSurface
                  ? (isDark
                        ? colors.background.ground
                        : colors.background.inverse)
                  : colors.background.ground);
    final embeddedImageAsset = quantumSafe
        ? (usesDarkQrSurface
              ? 'assets/icons/receive_qr_post_quantum_light.webp'
              : 'assets/icons/receive_qr_post_quantum_dark.webp')
        : _ReceiveQrEmbeddedImage.assetFor(
            type,
            usesDarkQrSurface: usesDarkQrSurface,
          );

    return Container(
      width: size + paddingX * 2,
      height: size + paddingY * 2,
      padding: EdgeInsets.symmetric(horizontal: paddingX, vertical: paddingY),
      decoration: showFrame
          ? BoxDecoration(
              color: qrBackground,
              borderRadius: BorderRadius.circular(_wrapperRadius),
              border: Border.all(
                color: usesDarkQrSurface
                    ? colors.border.subtle
                    : colors.border.inverseOpacity,
              ),
            )
          : null,
      child: address.isNotEmpty
          ? _CachedQrBitmap(
              data: address,
              color: qrColor,
              size: size,
              type: type,
              embeddedImageAsset: embeddedImageAsset,
              embeddedImageScale: badgeSize / size,
              scanOptimized: scanOptimized,
              hexagonalBadge: quantumSafe && !isShielded && !scanOptimized,
              onReady: onReady,
            )
          : Center(
              child: Text(
                context.l10n.receiveAddressLoadFailed,
                textAlign: TextAlign.center,
                style: AppTypography.bodySmall.copyWith(
                  color: colors.text.secondary,
                ),
              ),
            ),
    );
  }
}

abstract final class _ReceiveQrEmbeddedImage {
  static const _shield = 'assets/icons/receive_qr_shield_crimson.png';
  static const _transparentLight =
      'assets/icons/receive_qr_transparent_light.png';
  static const _transparentDark =
      'assets/icons/receive_qr_transparent_dark.png';

  static String assetFor(
    ReceiveAddressType type, {
    required bool usesDarkQrSurface,
  }) {
    return switch (type) {
      ReceiveAddressType.shielded => _shield,
      ReceiveAddressType.transparent =>
        usesDarkQrSurface ? _transparentLight : _transparentDark,
    };
  }
}

class _CachedQrBitmap extends StatefulWidget {
  const _CachedQrBitmap({
    required this.data,
    required this.color,
    required this.size,
    required this.type,
    required this.embeddedImageAsset,
    required this.embeddedImageScale,
    required this.scanOptimized,
    required this.hexagonalBadge,
    this.onReady,
  });

  static const _bitmapSize = 1536;

  final String data;
  final Color color;
  final double size;
  final ReceiveAddressType type;
  final String embeddedImageAsset;
  final double embeddedImageScale;
  final bool scanOptimized;
  final bool hexagonalBadge;
  final VoidCallback? onReady;

  @override
  State<_CachedQrBitmap> createState() => _CachedQrBitmapState();
}

const _transparentMinimumQrVersion = 9;

/// Owns only the first badge frame and can detach before decoding finishes.
/// No Canvas is recorded while an asset stream is still asynchronous.
class _QrBadgeLoad {
  _QrBadgeLoad(ImageProvider provider) {
    _stream = provider.resolve(ImageConfiguration.empty);
    _listener = ImageStreamListener(
      (info, synchronous) {
        if (_result.isCompleted) {
          info.dispose();
          return;
        }
        _stopListening();
        _result.complete(info);
      },
      onError: (Object error, StackTrace? stack) {
        if (_result.isCompleted) return;
        _stopListening();
        _result.completeError(error, stack);
      },
    );
    _stream.addListener(_listener);
  }

  final _result = Completer<ImageInfo?>();
  late final ImageStream _stream;
  late final ImageStreamListener _listener;
  bool _listening = true;

  Future<ImageInfo?> get image => _result.future;

  void cancel() {
    _stopListening();
    if (!_result.isCompleted) _result.complete(null);
  }

  void _stopListening() {
    if (!_listening) return;
    _listening = false;
    _stream.removeListener(_listener);
  }
}

/// Gives the QR painter a synchronous, single-frame snapshot. Bypass the
/// global cache: a cache reset must neither start a new decode nor retain a
/// separate cache entry for every generated QR.
class _QrBadgeSnapshot extends ImageProvider<_QrBadgeSnapshot> {
  _QrBadgeSnapshot(this.info);

  final ImageInfo info;

  @override
  Future<_QrBadgeSnapshot> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  void resolveStreamForKey(
    ImageConfiguration configuration,
    ImageStream stream,
    _QrBadgeSnapshot key,
    ImageErrorListener handleError,
  ) {
    stream.setCompleter(
      OneFrameImageStreamCompleter(SynchronousFuture(info.clone())),
    );
  }
}

class _CachedQrBitmapState extends State<_CachedQrBitmap> {
  ui.Image? _image;
  _QrBadgeLoad? _badgeLoad;
  Object? _error;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_renderQr());
  }

  @override
  void didUpdateWidget(covariant _CachedQrBitmap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.data != widget.data ||
        oldWidget.color != widget.color ||
        oldWidget.type != widget.type ||
        oldWidget.embeddedImageAsset != widget.embeddedImageAsset ||
        oldWidget.embeddedImageScale != widget.embeddedImageScale ||
        oldWidget.scanOptimized != widget.scanOptimized ||
        oldWidget.hexagonalBadge != widget.hexagonalBadge) {
      final previous = _image;
      setState(() {
        _image = null;
        _error = null;
      });
      _disposeImageAfterFrame(previous);
      unawaited(_renderQr());
    }
  }

  @override
  void dispose() {
    _generation++;
    _badgeLoad?.cancel();
    _badgeLoad = null;
    _image?.dispose();
    super.dispose();
  }

  Future<void> _renderQr() async {
    final generation = ++_generation;
    _badgeLoad?.cancel();
    ImageInfo? badge;
    _QrBadgeLoad? load;
    try {
      load = _QrBadgeLoad(AssetImage(widget.embeddedImageAsset));
      _badgeLoad = load;
      badge = await load.image;
      if (badge == null || !mounted || generation != _generation) return;
      final qrCode = _qrCodeForData(
        widget.data,
        widget.type,
        QrErrorCorrectLevel.M,
      );
      final qrImage = QrImage(qrCode);
      final image = await qrImage.toImage(
        size: _CachedQrBitmap._bitmapSize,
        decoration: PrettyQrDecoration(
          quietZone: PrettyQrQuietZone.zero,
          image: PrettyQrDecorationImage(
            image: _QrBadgeSnapshot(badge),
            scale: widget.embeddedImageScale,
            fit: BoxFit.fill,
            filterQuality: FilterQuality.high,
            isAntiAlias: true,
            clipper: widget.hexagonalBadge
                ? const _ReceiveQrPostQuantumClipper()
                : const _ReceiveQrEmbeddedImageClipper(),
            position: PrettyQrDecorationImagePosition.embedded,
          ),
          shape: widget.scanOptimized
              ? PrettyQrSquaresSymbol(color: widget.color)
              : DotQrShape(
                  color: widget.color,
                  // Transparent receive addresses make a very dense code;
                  // clamp the finder dots so they stay proportional.
                  finderReferenceDimension:
                      widget.type == ReceiveAddressType.transparent
                      ? 49.0
                      : null,
                ),
        ),
      );
      if (!mounted || generation != _generation) {
        image.dispose();
        return;
      }

      final previous = _image;
      setState(() {
        _image = image;
        _error = null;
      });
      _disposeImageAfterFrame(previous);
      widget.onReady?.call();
    } catch (e) {
      log('Receive: ERROR rendering QR bitmap: $e');
      if (!mounted || generation != _generation) return;
      final previous = _image;
      setState(() {
        _image = null;
        _error = e;
      });
      _disposeImageAfterFrame(previous);
    } finally {
      badge?.dispose();
      if (identical(_badgeLoad, load)) _badgeLoad = null;
    }
  }

  void _disposeImageAfterFrame(ui.Image? image) {
    if (image == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => image.dispose());
  }

  @override
  Widget build(BuildContext context) {
    final image = _image;
    if (image != null) {
      return RawImage(
        image: image,
        width: widget.size,
        height: widget.size,
        fit: BoxFit.fill,
        filterQuality: FilterQuality.medium,
      );
    }

    if (_error != null) {
      return SizedBox(
        width: widget.size,
        height: widget.size,
        child: Center(
          child: Text(
            context.l10n.receiveQrUnavailable,
            style: AppTypography.bodySmall.copyWith(
              color: context.colors.text.secondary,
            ),
          ),
        ),
      );
    }

    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: const Center(child: CircularProgressIndicator(strokeWidth: 2)),
    );
  }
}

QrCode _qrCodeForData(
  String data,
  ReceiveAddressType type,
  int errorCorrectLevel,
) {
  final natural = QrCode.fromData(
    data: data,
    errorCorrectLevel: errorCorrectLevel,
  );
  if (type != ReceiveAddressType.transparent ||
      natural.typeNumber >= _transparentMinimumQrVersion) {
    return natural;
  }
  return QrCode(_transparentMinimumQrVersion, errorCorrectLevel)..addData(data);
}

/// A small margin around the flat-topped Post-quantum badge. The QR painter
/// removes whole intersecting modules, preserving the surrounding module grid.
class _ReceiveQrPostQuantumClipper implements PrettyQrClipper {
  const _ReceiveQrPostQuantumClipper();

  @override
  Path getClip(Size size) => Path()
    ..moveTo(size.width * .25, 0)
    ..lineTo(size.width * .75, 0)
    ..lineTo(size.width, size.height * .5)
    ..lineTo(size.width * .75, size.height)
    ..lineTo(size.width * .25, size.height)
    ..lineTo(0, size.height * .5)
    ..close();
}

class _ReceiveQrEmbeddedImageClipper implements PrettyQrClipper {
  const _ReceiveQrEmbeddedImageClipper();

  static const _cornerRadiusRatio = 9.789 / 36.0;

  @override
  Path getClip(Size size) {
    final radius = size.shortestSide * _cornerRadiusRatio;
    return Path()..addRRect(
      RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(radius)),
    );
  }
}

class ReceiveRenewButton extends StatefulWidget {
  const ReceiveRenewButton({
    required this.renewing,
    required this.size,
    required this.onTap,
    super.key,
  });

  final bool renewing;
  final double size;
  final VoidCallback? onTap;

  @override
  State<ReceiveRenewButton> createState() => _ReceiveRenewButtonState();
}

/// The renew icon itself spins while a renewal runs, starting on the tap,
/// and slows into its upright rest when the renewal ends.
class _ReceiveRenewButtonState extends State<ReceiveRenewButton>
    with SingleTickerProviderStateMixin {
  /// One turn per period while renewing.
  static const _spinPeriod = Duration(milliseconds: 700);

  /// At least this much of a turn is left to slow down in.
  static const _minimumSettleTurn = 0.15;

  // Critically damped, so the icon slows into place without overshoot.
  static const _settleResponse = 0.5;
  static final SpringDescription _settleSpring =
      SpringDescription.withDampingRatio(
        mass: 1,
        stiffness:
            (2 * math.pi / _settleResponse) * (2 * math.pi / _settleResponse),
        ratio: 1,
      );

  late final AnimationController _turns = AnimationController.unbounded(
    vsync: this,
  );
  bool _spinning = false;

  @override
  void initState() {
    super.initState();
    if (widget.renewing) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.renewing) _spin();
      });
    }
  }

  @override
  void didUpdateWidget(ReceiveRenewButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.renewing) {
      _spin();
    } else {
      _settle();
    }
  }

  @override
  void dispose() {
    _turns.dispose();
    super.dispose();
  }

  bool get _motionDisabled =>
      MediaQuery.maybeOf(context)?.disableAnimations ?? false;

  void _handleTap() {
    _spin();
    widget.onTap?.call();
    // A tap that starts no renewal still finishes its turn.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !widget.renewing) _settle();
    });
  }

  void _spin() {
    if (_spinning || _motionDisabled) return;
    _spinning = true;
    // Pick up from wherever a settling turn left the icon.
    _turns.value = _turns.value % 1;
    _turns.repeat(min: 0, max: 1, period: _spinPeriod);
  }

  void _settle() {
    if (!_spinning) return;
    _spinning = false;
    final from = _turns.value;
    // Rest upright, carrying the spin's speed into the stop.
    _turns.animateWith(
      SpringSimulation(
        _settleSpring,
        from,
        (from + _minimumSettleTurn).ceilToDouble(),
        Duration.millisecondsPerSecond / _spinPeriod.inMilliseconds,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final renewing = widget.renewing;
    final onTap = widget.onTap;
    final size = widget.size;

    return Semantics(
      button: true,
      enabled: onTap != null && !renewing,
      child: MouseRegion(
        cursor: onTap == null || renewing
            ? SystemMouseCursors.basic
            : SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: renewing || onTap == null ? null : _handleTap,
          child: SizedBox(
            width: size,
            height: size,
            child: DecoratedBox(
              decoration: ShapeDecoration(
                color: colors.background.homeCard,
                shadows: [
                  BoxShadow(
                    color: colors.macosUtility.window,
                    blurRadius: 0,
                    spreadRadius: 4,
                  ),
                ],
                shape: CircleBorder(
                  side: BorderSide(
                    color: colors.border.inverseOpacity,
                    width: 2,
                  ),
                ),
              ),
              child: Center(
                child: RotationTransition(
                  turns: _turns,
                  child: AppIcon(
                    AppIcons.renew,
                    size: AppIconSize.large,
                    color: colors.text.homeCard,
                    semanticLabel:
                        context.l10n.receiveGenerateNewShieldedAddress,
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

class ReceiveAddressLine extends StatelessWidget {
  const ReceiveAddressLine({
    required this.type,
    required this.address,
    required this.onShowHelp,
    this.secondaryTint = false,
    this.height = 24,
    this.helpButtonSize = 24,
    this.helpIconSize,
    this.helpGap = AppSpacing.xxs,
    this.helpIconColor,
    this.textStyle,
    this.scaleToFit = false,
    this.showHelp = true,
    super.key,
  });

  final ReceiveAddressType type;
  final String address;
  final VoidCallback onShowHelp;

  /// The mobile receive frame renders the address in the secondary
  /// grey; the desktop pane keeps the dark accent.
  final bool secondaryTint;

  final double height;
  final double helpButtonSize;
  final double? helpIconSize;
  final double helpGap;
  final Color? helpIconColor;
  final TextStyle? textStyle;
  final bool scaleToFit;
  final bool showHelp;

  @override
  Widget build(BuildContext context) {
    final addressText = RichText(
      overflow: scaleToFit ? TextOverflow.visible : TextOverflow.clip,
      maxLines: 1,
      textAlign: TextAlign.center,
      text: TextSpan(
        style: (textStyle ?? AppTypography.labelLarge).copyWith(
          color: secondaryTint
              ? context.colors.text.secondary
              : context.colors.text.accent,
        ),
        children: _addressSpans(context, address),
      ),
    );
    return SizedBox(
      height: height,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Flexible(
            child: scaleToFit
                ? FittedBox(fit: BoxFit.scaleDown, child: addressText)
                : addressText,
          ),
          if (showHelp) ...[
            SizedBox(width: helpGap),
            _IconOnlyButton(
              iconName: AppIcons.help,
              size: helpButtonSize,
              iconSize: helpIconSize,
              iconColor: helpIconColor,
              onTap: onShowHelp,
              semanticLabel: context.l10n.receiveAboutAddressType,
            ),
          ],
        ],
      ),
    );
  }
}

List<TextSpan> _addressSpans(BuildContext context, String address) {
  if (address.isEmpty) {
    return [
      TextSpan(
        text: context.l10n.receiveAddressCouldNotLoad,
        style: TextStyle(color: context.colors.text.secondary),
      ),
    ];
  }

  return [TextSpan(text: truncatedLongAddress(address))];
}

class _IconOnlyButton extends StatelessWidget {
  const _IconOnlyButton({
    required this.iconName,
    required this.size,
    this.iconSize,
    this.iconColor,
    required this.onTap,
    required this.semanticLabel,
  });

  final String iconName;
  final double size;
  final double? iconSize;
  final Color? iconColor;
  final VoidCallback onTap;
  final String semanticLabel;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: SizedBox(
            width: size,
            height: size,
            child: Center(
              child: AppIcon(
                iconName,
                size: iconSize ?? AppIconSize.medium,
                color: iconColor ?? context.colors.button.ghost.label,
                semanticLabel: semanticLabel,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class ReceiveCopyAddressButton extends StatefulWidget {
  const ReceiveCopyAddressButton({
    required this.label,
    required this.type,
    required this.enabled,
    required this.onTap,
    this.compact = false,
    this.quantumSafe = false,
    super.key,
  });

  final bool compact, quantumSafe;
  final String label;
  final ReceiveAddressType type;
  final bool enabled;
  final VoidCallback onTap;

  @override
  State<ReceiveCopyAddressButton> createState() =>
      _ReceiveCopyAddressButtonState();
}

class _ReceiveCopyAddressButtonState extends State<ReceiveCopyAddressButton> {
  // Pointer hover only fires on desktop; touch platforms never enter, so the
  // button stays at its resting tokens there.
  bool _hovered = false;

  void _setHovered(bool value) {
    if (_hovered == value) return;
    setState(() => _hovered = value);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.compact) {
      // Hug the label; constrainContent alone would fill the row. The minimum is
      // the English width, so shorter translations keep the same button.
      return IntrinsicWidth(
        child: AppButton(
          size: AppButtonSize.mediumLarge,
          minWidth: 140,
          iconGap: 0,
          constrainContent: true,
          growWithContent: true,
          onPressed: widget.enabled ? widget.onTap : null,
          leading: AppIcon(
            widget.type == ReceiveAddressType.shielded
                ? AppIcons.shieldKeyhole
                : widget.quantumSafe
                ? AppIcons.postQuantum
                : AppIcons.transparentBalance,
            size: 16,
          ),
          child: Text(widget.label, textAlign: TextAlign.center),
        ),
      );
    }
    final colors = context.colors;
    final label = widget.label;
    final enabled = widget.enabled;
    final onTap = widget.onTap;
    final isShielded = widget.type == ReceiveAddressType.shielded;
    final hovered = enabled && _hovered;
    final background = enabled
        ? (isShielded
              ? (hovered
                    ? colors.button.primary.bgHover
                    : colors.button.primary.bg)
              : (hovered
                    ? colors.button.secondary.bgHover
                    : colors.button.secondary.bg))
        : colors.button.disabled.bg;
    final labelColor = enabled
        ? (isShielded
              ? (hovered
                    ? colors.button.primary.labelHover
                    : colors.button.primary.label)
              : colors.button.secondary.label)
        : colors.button.disabled.label;
    final borderColor = enabled && isShielded
        ? (hovered
              ? colors.button.primary.borderHover
              : colors.button.primary.border)
        : Colors.transparent;

    return Semantics(
      button: true,
      enabled: enabled,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onEnter: (_) => _setHovered(true),
        onExit: (_) => _setHovered(false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: enabled ? onTap : null,
          child: DecoratedBox(
            decoration: ShapeDecoration(
              color: background,
              shape: StadiumBorder(
                side: isShielded
                    ? BorderSide(color: borderColor, width: 1.5)
                    : BorderSide.none,
              ),
            ),
            child: SizedBox(
              width: 230,
              height: 44,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    AppIcon(
                      isShielded
                          ? AppIcons.shieldKeyhole
                          : AppIcons.transparentBalance,
                      size: 20,
                      color: labelColor,
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Flexible(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.labelMedium.copyWith(
                          color: labelColor,
                        ),
                      ),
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

/// One bullet of the address-type explainer.
class ReceiveAddressInfoItem {
  const ReceiveAddressInfoItem({required this.iconName, required this.text});

  final String iconName;
  final String text;
}

/// Copy for the address-type explainer, shared by the desktop info
/// dialog and the mobile info sheet so the two form factors cannot
/// drift apart.
String receiveAddressInfoTitle(
  AppLocalizations l10n,
  ReceiveAddressType type,
) => type == ReceiveAddressType.shielded
    ? l10n.commonShieldedAddress
    : l10n.commonTransparentAddress;

String receiveAddressInfoSubtitle(
  AppLocalizations l10n,
  ReceiveAddressType type,
) => type == ReceiveAddressType.shielded
    ? l10n.receiveInfoShieldedSubtitle
    : l10n.receiveInfoTransparentSubtitle;

/// [touchUi] picks the interaction verb in the renew bullet ("tap" on
/// phones, "click" with a pointer).
List<ReceiveAddressInfoItem> receiveAddressInfoItems(
  AppLocalizations l10n,
  ReceiveAddressType type, {
  required bool touchUi,
}) {
  if (type == ReceiveAddressType.shielded) {
    return [
      ReceiveAddressInfoItem(
        iconName: AppIcons.shieldKeyhole,
        text: touchUi
            ? l10n.receiveInfoShieldedHiddenMobile
            : l10n.receiveInfoShieldedHiddenDesktop,
      ),
      ReceiveAddressInfoItem(
        iconName: AppIcons.renew,
        text: touchUi
            ? l10n.receiveInfoShieldedRenewTap
            : l10n.receiveInfoShieldedRenewClick,
      ),
      ReceiveAddressInfoItem(
        iconName: AppIcons.wallet,
        text: l10n.receiveInfoShieldedDiversified,
      ),
    ];
  }
  return [
    ReceiveAddressInfoItem(
      iconName: AppIcons.unlock,
      text: touchUi
          ? l10n.receiveInfoTransparentPublicMobile
          : l10n.receiveInfoTransparentPublicDesktop,
    ),
    ReceiveAddressInfoItem(
      iconName: AppIcons.dragon,
      text: l10n.receiveInfoTransparentExchanges,
    ),
    ReceiveAddressInfoItem(
      iconName: AppIcons.renew,
      text: l10n.receiveInfoTransparentRotates,
    ),
    ReceiveAddressInfoItem(
      iconName: touchUi ? AppIcons.shieldKeyhole : AppIcons.shieldAsset,
      text: l10n.receiveInfoTransparentShieldFirst(kZcashDefaultCurrencyTicker),
    ),
  ];
}
