import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart' show Dialog, DialogRoute;
import 'package:flutter/widgets.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../services/keystone_qr_sizing.dart';
import 'keystone_pczt_qr_stage.dart';

/// A camera-facing desktop request with one clock for normal and focus views.
/// The normal view grows to preserve its data pattern as its border changes.
class KeystoneSigningQr extends StatefulWidget {
  const KeystoneSigningQr({
    required this.phase,
    required this.urParts,
    required this.error,
    this.previousSurfaceSize = 264,
    this.minimumPatternSize = 360,
    this.focusTitle,
    this.caption,
    super.key,
  });

  final KeystonePcztQrStagePhase phase;
  final List<String> urParts;
  final String? error;
  final double previousSurfaceSize;
  final double minimumPatternSize;

  /// Alternate camera instructions for uses outside the signing flow.
  final String? focusTitle;
  final Widget? caption;

  @override
  State<KeystoneSigningQr> createState() => _KeystoneSigningQrState();
}

class _KeystoneSigningQrState extends State<KeystoneSigningQr> {
  late final _playback = KeystoneQrPlaybackController(widget.urParts);
  late KeystoneQrSizing _sizing = KeystoneQrSizing.fromParts(widget.urParts);
  final _expandFocus = FocusNode();
  DialogRoute<void>? _focusRoute;

  bool get _ready =>
      widget.phase == KeystonePcztQrStagePhase.ready &&
      widget.urParts.isNotEmpty;

  @override
  void didUpdateWidget(covariant KeystoneSigningQr oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!listEquals(oldWidget.urParts, widget.urParts)) {
      _sizing = KeystoneQrSizing.fromParts(widget.urParts);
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
    _playback.dispose();
    _expandFocus.dispose();
    super.dispose();
  }

  Widget _qr(double size, {required bool enlarged}) => KeystonePcztQrStage(
    key: ValueKey(enlarged ? 'keystone_qr_focus' : 'keystone_qr_normal'),
    phase: widget.phase,
    urParts: widget.urParts,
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
                        widget.focusTitle ??
                            context.l10n.commonScanWithKeystone,
                        style: AppTypography.headlineSmall.copyWith(
                          color: context.colors.text.accent,
                        ),
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      Flexible(
                        child: LayoutBuilder(
                          builder: (_, space) => _qr(
                            _sizing.fitWithin(
                              math.min(
                                preferred,
                                math.min(space.maxWidth, space.maxHeight),
                              ),
                              ratio,
                            ),
                            enlarged: true,
                          ),
                        ),
                      ),
                      const SizedBox(height: AppSpacing.sm),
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
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: LayoutBuilder(
              builder: (_, qrSpace) => _qr(
                _sizing.fitWithin(math.min(size, qrSpace.maxHeight), ratio),
                enlarged: false,
              ),
            ),
          ),
          if (widget.caption case final caption?) ...[
            const SizedBox(height: AppSpacing.xs),
            caption,
          ],
          const SizedBox(height: AppSpacing.xs),
          AppButton(
            key: const ValueKey('keystone_qr_enlarge'),
            focusNode: _expandFocus,
            variant: AppButtonVariant.ghost,
            constrainContent: true,
            growWithContent: true,
            onPressed: _ready ? _enlarge : null,
            child: Text(context.l10n.keystoneEnlargeQr),
          ),
        ],
      );
    },
  );
}
