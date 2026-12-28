import 'dart:math' show pi;

import 'package:flutter/material.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_button.dart';
import '../../../rust/api/vault_batch.dart';

/// An immutable position in a single signing round. Autoplay includes repair
/// frames. Manual navigation always addresses the original frames.
class VaultQrPlayback {
  const VaultQrPlayback(
    this.layout, {
    this.index = 0,
    this.paused = false,
    this.low = false,
  });

  final VaultRequestPlayback layout;
  final int index;
  final bool paused;
  final bool low;

  int get count => low ? layout.lowDensityFrameCount : layout.frameCount;
  int get _cycle => low ? layout.lowDensityCycleLength : layout.cycleLength;
  bool get playing => count > 1 && !paused;

  VaultQrPlayback advance() =>
      VaultQrPlayback(layout, index: (index + 1) % _cycle, low: low);

  VaultQrPlayback step(int delta) => VaultQrPlayback(
    layout,
    index: (index + delta) % count,
    paused: true,
    low: low,
  );

  VaultQrPlayback toggle() =>
      paused ? VaultQrPlayback(layout, index: index, low: low) : step(0);

  VaultQrPlayback changeDensity() {
    final target = low ? layout.frameCount : layout.lowDensityFrameCount;
    // Keep the current shard in view when paused. During automatic playback
    // pick up at the next shard, including in the repair half of the cycle.
    final mapped = (index + (paused ? 0 : 1)) * target ~/ count;
    return VaultQrPlayback(
      layout,
      index: mapped % (low ? layout.cycleLength : layout.lowDensityCycleLength),
      paused: paused,
      low: !low,
    );
  }
}

typedef VaultQrAction = VaultQrPlayback Function(VaultQrPlayback position);

class VaultQrControls extends StatelessWidget {
  const VaultQrControls({
    required this.position,
    required this.onChanged,
    this.onResize,
    this.enlarged = false,
    super.key,
  });

  final VaultQrPlayback? position;
  final ValueChanged<VaultQrAction> onChanged;
  final VoidCallback? onResize;
  final bool enlarged;

  @override
  Widget build(BuildContext context) {
    const mobile = kAppFormFactor == AppFormFactor.mobile;
    const side = mobile ? 44.0 : 36.0;
    final colors = context.colors;
    final l = context.l10n;
    final current = position;
    Widget button(
      String key,
      String label,
      String icon,
      VoidCallback action, {
      bool previous = false,
      bool primary = false,
    }) {
      final glyph = AppIcon(
        icon,
        size: mobile ? 22 : 20,
        color: colors.icon.accent,
      );
      return SizedBox.square(
        dimension: side,
        child: IconButton(
          key: ValueKey(key),
          tooltip: label,
          onPressed: action,
          style: IconButton.styleFrom(
            padding: EdgeInsets.zero,
            enabledMouseCursor: SystemMouseCursors.click,
            backgroundColor: primary
                ? colors.background.neutralSubtleOpacity
                : null,
          ),
          icon: previous
              ? Transform.flip(flipX: true, child: glyph)
              : icon == AppIcons.expand
              ? Transform.rotate(angle: pi / 4, child: glyph)
              : glyph,
        ),
      );
    }

    final resizeKey = enlarged
        ? 'keystone_qr_close_focus'
        : 'keystone_qr_enlarge';
    final resizeLabel = enlarged ? l.commonClose : l.keystoneEnlargeQr;
    if (current == null || current.count == 1) {
      return SizedBox(
        height: mobile ? 44 : 40,
        child: onResize == null
            ? null
            : Center(
                child: AppButton(
                  key: ValueKey(resizeKey),
                  size: AppButtonSize.medium,
                  variant: AppButtonVariant.ghost,
                  leading: enlarged ? null : const AppIcon(AppIcons.expand),
                  onPressed: onResize,
                  child: Text(resizeLabel),
                ),
              ),
      );
    }

    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: mobile ? 44 : 40),
      child: SizedBox(
        width: 325,
        child: Wrap(
          alignment: WrapAlignment.spaceAround,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (onResize case final resize?)
              button(
                resizeKey,
                resizeLabel,
                enlarged ? AppIcons.cross : AppIcons.expand,
                resize,
              ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                button(
                  'vault_qr_previous',
                  l.vaultQrPreviousFrame,
                  AppIcons.skip,
                  () => onChanged((p) => p.step(-1)),
                  previous: true,
                ),
                button(
                  'vault_qr_playback',
                  current.paused ? l.vaultQrPlay : l.vaultQrPause,
                  current.paused ? AppIcons.play : AppIcons.pause,
                  () => onChanged((p) => p.toggle()),
                  primary: true,
                ),
                button(
                  'vault_qr_next',
                  l.vaultQrNextFrame,
                  AppIcons.skip,
                  () => onChanged((p) => p.step(1)),
                ),
                Visibility(
                  visible: current.paused,
                  maintainSize: true,
                  maintainState: true,
                  maintainAnimation: true,
                  child: SizedBox(
                    width: MediaQuery.textScalerOf(context).scale(
                      current.layout.lowDensityFrameCount >= 100 ||
                              current.layout.frameCount >= 100
                          ? (mobile ? 60 : 52)
                          : (mobile ? 40 : 36),
                    ),
                    child: Text(
                      '${current.index + 1}/${current.count}',
                      textAlign: TextAlign.center,
                      style: AppTypography.bodySmall.copyWith(
                        color: colors.text.secondary,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            if (current.layout.lowDensityFrameCount > 0)
              Semantics(
                toggled: current.low,
                child: TextButton(
                  key: const ValueKey('vault_qr_density'),
                  onPressed: () => onChanged((p) => p.changeDensity()),
                  style:
                      TextButton.styleFrom(
                        minimumSize: const Size(0, side),
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        enabledMouseCursor: SystemMouseCursors.click,
                        splashFactory: NoSplash.splashFactory,
                      ).copyWith(
                        overlayColor: WidgetStateProperty<Color?>.fromMap({
                          WidgetState.focused: colors.text.accent.withValues(
                            alpha: .1,
                          ),
                          WidgetState.any: Colors.transparent,
                        }),
                      ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          l.vaultQrLowDensity,
                          style: AppTypography.bodySmall.copyWith(
                            fontWeight: FontWeight.w500,
                            color: colors.text.accent,
                          ),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.xs),
                      Container(
                        width: 32,
                        height: 20,
                        padding: const EdgeInsets.all(2),
                        decoration: BoxDecoration(
                          color: current.low
                              ? colors.background.brandCrimsonStrong
                              : colors.icon.regular.withValues(alpha: .65),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: AnimatedAlign(
                          duration: MediaQuery.disableAnimationsOf(context)
                              ? Duration.zero
                              : const Duration(milliseconds: 120),
                          alignment: current.low
                              ? Alignment.centerRight
                              : Alignment.centerLeft,
                          child: const DecoratedBox(
                            decoration: BoxDecoration(
                              color: Colors.white,
                              shape: BoxShape.circle,
                            ),
                            child: SizedBox.square(dimension: 16),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
