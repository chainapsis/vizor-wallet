import 'package:flutter/material.dart' show IconButton;
import 'package:flutter/widgets.dart';
import 'package:pretty_qr_code/pretty_qr_code.dart' show QrImage;

import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_pane_scroll_scaffold.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_modal_card.dart' show appModalShadow;
import '../../../core/widgets/vault_app_icon.dart';
import '../../airgapped_signing/widgets/airgapped_signing_focus.dart';
import '../../airgapped_signing/widgets/airgapped_signing_qr.dart';
import '../../keystone/widgets/keystone_pczt_qr_stage.dart';
import '../../onboarding/vault/vault_desktop_widgets.dart';
import 'vault_qr_playback.dart';

/// The request and camera share a square and a fixed header. Recovery replaces
/// both steps inside the same dialog, with its own exit action.
class VaultDesktopSigningModal extends StatelessWidget {
  const VaultDesktopSigningModal({
    required this.scanning,
    required this.onCancel,
    required this.description,
    required this.stage,
    this.action,
    this.round,
    super.key,
  });

  const VaultDesktopSigningModal.failure({
    required Widget child,
    required this.action,
    this.onCancel,
    super.key,
  }) : stage = child,
       scanning = onCancel != null,
       description = null,
       round = null;

  final Widget stage;
  final bool scanning;
  final VoidCallback? onCancel;
  final String? description;
  final String? round;
  final Widget? action;
  static const _surfaceWidth = 325.0;
  // Two lines including the slightly taller CJK fallback fonts.
  static const _captionHeight = 44.0;

  // Widen only when magnified text would otherwise push the QR below the fold.
  bool _largeText(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(14) > 18;

  @override
  Widget build(BuildContext context) => AirgappedSigningFocus(
    child: SafeArea(
      minimum: const EdgeInsets.all(AppSpacing.sm),
      child: Center(
        child: Container(
          key: const ValueKey('vault_sign_modal'),
          width: _largeText(context) ? 744 : 484,
          height: 636,
          decoration: BoxDecoration(
            color: context.colors.background.base,
            borderRadius: BorderRadius.circular(AppRadii.large),
            boxShadow: appModalShadow,
          ),
          padding: const EdgeInsets.only(
            top: AppSpacing.sm,
            bottom: AppSpacing.md,
          ),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
                child: _Header(scanning: scanning, onCancel: onCancel),
              ),
              Expanded(child: LayoutBuilder(builder: _step)),
            ],
          ),
        ),
      ),
    ),
  );

  Widget _step(BuildContext context, BoxConstraints space) {
    final wide = _largeText(context) && space.maxWidth >= 684;
    final compact = space.maxHeight < 550;
    final top = compact ? AppSpacing.s : AppSpacing.md;
    final gap = compact ? AppSpacing.sm : AppSpacing.md;
    // Reserve both rows below the QR even while a camera is starting or
    // has only one device. This keeps the square still across step changes.
    const controls = 48.0 + AppSpacing.s + 44.0;
    final heading =
        30 + AppSpacing.xs + _captionHeight + gap + (round == null ? 0 : 30);
    final side = (space.maxHeight - top - controls - (wide ? 48 : heading))
        .clamp(270.0, _surfaceWidth);
    Widget scrollBody(double viewportHeight) {
      final content = this.stage;
      if (description == null) {
        return ConstrainedBox(
          constraints: BoxConstraints(minHeight: viewportHeight),
          child: Center(child: content),
        );
      }
      final stage = SizedBox(width: side, child: content);
      if (wide) {
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: _heading(context, wide: true)),
            const SizedBox(width: AppSpacing.md),
            stage,
          ],
        );
      }
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Let extra lines consume the heading's spare space before the
          // QR moves. The 60/40 split restores 24px on each side at two lines.
          Container(
            constraints: BoxConstraints(minHeight: top + heading),
            padding: const EdgeInsets.only(
              top: AppSpacing.s,
              bottom: AppSpacing.sm,
            ),
            alignment: const Alignment(0, .2),
            child: _heading(context, wide: false),
          ),
          stage,
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          // Keep the scrollbar on the modal, outside the content padding.
          child: AppPaneScrollbar(
            key: ValueKey((scanning, round, description == null)),
            scrollbarKey: const ValueKey('vault_sign_scrollbar'),
            builder: (_, controller) => LayoutBuilder(
              builder: (_, viewport) => SingleChildScrollView(
                controller: controller,
                padding: EdgeInsets.fromLTRB(
                  AppSpacing.md,
                  wide && description != null ? top : 0,
                  AppSpacing.md,
                  0,
                ),
                child: scrollBody(viewport.maxHeight),
              ),
            ),
          ),
        ),
        if (action case final button?)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              AppSpacing.s,
              AppSpacing.md,
              0,
            ),
            child: Center(
              child: SizedBox(width: side, child: button),
            ),
          ),
      ],
    );
  }

  Widget _heading(BuildContext context, {required bool wide}) {
    final l = context.l10n;
    final align = wide ? TextAlign.start : TextAlign.center;
    return Column(
      crossAxisAlignment: wide
          ? CrossAxisAlignment.start
          : CrossAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (round case final label?) ...[
          Text(
            label,
            style: AppTypography.bodyMedium.copyWith(
              color: context.colors.text.secondary,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
        ],
        Text(
          scanning ? l.vaultDesktopResponseTitle : l.vaultDesktopRequestTitle,
          style: AppTypography.headlineMedium.copyWith(
            color: context.colors.text.accent,
          ),
          textAlign: align,
        ),
        const SizedBox(height: AppSpacing.xs),
        ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: _captionHeight,
            maxWidth: 340,
          ),
          child: Text(
            description!,
            textAlign: align,
            style: AppTypography.bodyMedium.copyWith(
              color: context.colors.text.secondary,
            ),
          ),
        ),
      ],
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.scanning, required this.onCancel});

  final bool scanning;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return SizedBox(
      height: 36,
      child: LayoutBuilder(
        builder: (_, space) => Row(
          children: [
            Expanded(
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child:
                    space.maxWidth < 320 ||
                        MediaQuery.textScalerOf(context).scale(14) > 19
                    ? const VaultAppIcon(size: 28)
                    : const VaultDesktopBrand(),
              ),
            ),
            if (onCancel != null)
              Semantics(
                container: true,
                label: context.l10n.ledgerProcedureStep(
                  scanning ? '2' : '1',
                  '2',
                ),
                child: Row(
                  spacing: AppSpacing.xxs,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final active in [!scanning, scanning])
                      Container(
                        width: 22,
                        height: 5,
                        decoration: BoxDecoration(
                          color: active
                              ? colors.background.brandCrimsonStrong
                              : colors.background.neutralSubtleOpacity,
                          borderRadius: BorderRadius.circular(AppRadii.full),
                        ),
                      ),
                  ],
                ),
              ),
            Expanded(
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                child: onCancel == null
                    ? null
                    : IconButton(
                        key: const ValueKey('vault_sign_cancel'),
                        tooltip: context.l10n.commonCancel,
                        onPressed: onCancel,
                        style: IconButton.styleFrom(
                          enabledMouseCursor: SystemMouseCursors.click,
                          backgroundColor:
                              colors.background.neutralSubtleOpacity,
                          minimumSize: const Size.square(36),
                        ),
                        icon: AppIcon(
                          AppIcons.cross,
                          size: 18,
                          color: colors.icon.accent,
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

class VaultDesktopRequest extends StatelessWidget {
  const VaultDesktopRequest({
    required this.frame,
    required this.position,
    required this.onChanged,
    super.key,
  });

  final QrImage? frame;
  final VaultQrPlayback? position;
  final ValueChanged<VaultQrAction> onChanged;

  @override
  Widget build(BuildContext context) => AirgappedSigningQr(
    phase: frame == null
        ? KeystonePcztQrStagePhase.preparing
        : KeystonePcztQrStagePhase.ready,
    urParts: const [],
    liveImage: frame,
    liveScanTitle: context.l10n.vaultScanWithVizorVault,
    fillSurface: true,
    error: null,
    controlsBuilder: (resize, enlarged) => VaultQrControls(
      position: position,
      onChanged: onChanged,
      onResize: resize,
      enlarged: enlarged,
    ),
  );
}
