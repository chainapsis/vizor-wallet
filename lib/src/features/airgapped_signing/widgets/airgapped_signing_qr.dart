import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart' show Dialog, DialogRoute;
import 'package:flutter/widgets.dart';
import 'package:pretty_qr_code/pretty_qr_code.dart' show QrImage;

import '../../../core/l10n/l10n.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../keystone/services/keystone_qr_sizing.dart';
import '../../keystone/widgets/keystone_pczt_qr_stage.dart';

/// A camera-facing desktop request with one clock for normal and focus views.
/// The normal view grows to preserve its data pattern as its border changes.
class AirgappedSigningQr extends StatefulWidget {
  const AirgappedSigningQr({
    required this.phase,
    required this.urParts,
    this.liveImage,
    required this.error,
    this.previousSurfaceSize = 264,
    this.minimumPatternSize = 360,
    this.liveScanTitle,
    this.controlsBuilder,
    this.fillSurface = false,
    super.key,
  });

  final KeystonePcztQrStagePhase phase;
  final List<String> urParts;
  final QrImage? liveImage;
  final String? error;
  final String? liveScanTitle;
  final Widget Function(VoidCallback resize, bool enlarged)? controlsBuilder;

  /// Keep a fixed outer square while live frames change module count.
  /// KeystoneQrGrid still rounds the module pitch inside that square.
  final bool fillSurface;
  final double previousSurfaceSize;
  final double minimumPatternSize;

  @override
  State<AirgappedSigningQr> createState() => _AirgappedSigningQrState();
}

class _AirgappedSigningQrState extends State<AirgappedSigningQr> {
  late final _playback = KeystoneQrPlaybackController(widget.urParts);
  KeystoneQrSizing _measure() => widget.liveImage == null
      ? KeystoneQrSizing.fromParts(widget.urParts)
      : KeystoneQrSizing.single(widget.liveImage!.moduleCount);
  late KeystoneQrSizing _sizing = _measure();
  final _liveRevision = ValueNotifier<int>(0);
  final _expandFocus = FocusNode();
  DialogRoute<void>? _focusRoute;

  bool get _ready =>
      widget.phase == KeystonePcztQrStagePhase.ready &&
      (widget.liveImage != null || widget.urParts.isNotEmpty);

  @override
  void didUpdateWidget(covariant AirgappedSigningQr oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.liveImage != widget.liveImage ||
        oldWidget.controlsBuilder != widget.controlsBuilder ||
        !listEquals(oldWidget.urParts, widget.urParts)) {
      _sizing = _measure();
      if (widget.liveImage != null && _ready) {
        // The transport advances one frame at a time. Keep focus open and
        // repaint it from the same frame instead of starting another clock.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _ready) _liveRevision.value++;
        });
        return;
      }
      _dismissAfterFrame();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _playback.updateParts(widget.urParts);
      });
    } else if (!_ready) {
      _dismissAfterFrame();
    }
  }

  void _dismissAfterFrame() {
    final route = _focusRoute;
    _focusRoute = null;
    if (route == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (route.isActive) route.navigator?.removeRoute(route);
    });
  }

  @override
  void dispose() {
    _dismissAfterFrame();
    _liveRevision.dispose();
    _playback.dispose();
    _expandFocus.dispose();
    super.dispose();
  }

  Widget _qr(double size, {required bool enlarged}) => KeystonePcztQrStage(
    key: ValueKey(enlarged ? 'keystone_qr_focus' : 'keystone_qr_normal'),
    phase: widget.phase,
    urParts: widget.liveImage == null ? widget.urParts : null,
    liveImage: widget.liveImage,
    error: widget.error,
    size: size,
    wholePixelModules: true,
    playback: _playback,
  );

  Future<void> _enlarge() async {
    if (!_ready || _focusRoute != null) return;
    final theme = AppTheme.of(context);
    final route = DialogRoute<void>(
      context: context,
      builder: (context) => AppTheme(
        data: theme,
        child: Dialog(
          insetPadding: const EdgeInsets.all(AppSpacing.sm),
          backgroundColor: theme.colors.background.base,
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.sm),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final ratio = MediaQuery.devicePixelRatioOf(context);
                final preferred = _sizing.sizeForPattern(432, ratio);
                return SizedBox(
                  width: math.min(640, constraints.maxWidth),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        widget.liveScanTitle ??
                            context.l10n.commonScanWithKeystone,
                        style: AppTypography.headlineSmall.copyWith(
                          color: context.colors.text.accent,
                        ),
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      Flexible(
                        child: ListenableBuilder(
                          listenable: _liveRevision,
                          builder: (_, _) => !mounted
                              ? const SizedBox.shrink()
                              : LayoutBuilder(
                                  builder: (_, space) => _qr(
                                    widget.fillSurface
                                        ? math.min(
                                            space.maxWidth,
                                            space.maxHeight,
                                          )
                                        : _sizing.fitWithin(
                                            math.min(
                                              preferred,
                                              math.min(
                                                space.maxWidth,
                                                space.maxHeight,
                                              ),
                                            ),
                                            ratio,
                                          ),
                                    enlarged: true,
                                  ),
                                ),
                        ),
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      if (widget.controlsBuilder != null)
                        ListenableBuilder(
                          listenable: _liveRevision,
                          builder: (_, _) => mounted && _ready
                              ? widget.controlsBuilder!(
                                  () => Navigator.of(context).pop(),
                                  true,
                                )
                              : const SizedBox.shrink(),
                        )
                      else
                        AppButton(
                          key: const ValueKey('keystone_qr_close_focus'),
                          variant: AppButtonVariant.ghost,
                          constrainContent: true,
                          growWithContent: true,
                          onPressed: () => Navigator.of(context).pop(),
                          child: Text(context.l10n.commonClose),
                        ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
    _focusRoute = route;
    await Navigator.of(context).push(route);
    if (identical(_focusRoute, route)) _focusRoute = null;
    // Navigator restores the previous keyboard target. A pointer-opened dialog
    // must not manufacture focus on the Enlarge button when it closes.
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (_, space) {
      final ratio = MediaQuery.devicePixelRatioOf(context);
      final preferred = math.max(
        _sizing.sizeForPattern(widget.minimumPatternSize, ratio),
        _sizing.sizePreservingPattern(widget.previousSurfaceSize, ratio),
      );
      final size = math.min(preferred, space.maxWidth);
      final enlarge = AppButton(
        key: const ValueKey('keystone_qr_enlarge'),
        focusNode: _expandFocus,
        size: AppButtonSize.large,
        variant: AppButtonVariant.ghost,
        constrainContent: true,
        growWithContent: true,
        onPressed: _ready ? _enlarge : null,
        child: Text(context.l10n.keystoneEnlargeQr),
      );
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: LayoutBuilder(
              builder: (_, qrSpace) => _qr(
                widget.fillSurface
                    ? math.min(space.maxWidth, qrSpace.maxHeight)
                    : _sizing.fitWithin(
                        math.min(size, qrSpace.maxHeight),
                        ratio,
                      ),
                enlarged: false,
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Visibility(
            visible: _ready,
            maintainSize: true,
            maintainAnimation: true,
            maintainState: true,
            child: widget.controlsBuilder?.call(_enlarge, false) ?? enlarge,
          ),
        ],
      );
    },
  );
}
