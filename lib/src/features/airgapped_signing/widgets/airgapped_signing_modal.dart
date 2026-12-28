import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:pretty_qr_code/pretty_qr_code.dart' show QrImage;

import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_modal_card.dart'
    show AppModalCard, appModalShadow;
import '../../../core/l10n/l10n.dart';
import '../../keystone/widgets/keystone_pczt_qr_stage.dart';
import '../../keystone/widgets/keystone_scan_help.dart';
import 'airgapped_signing_focus.dart';
import 'airgapped_signing_qr.dart';

enum AirgappedSigningModalPhase { preparing, ready, failed }

class AirgappedSigningModal extends StatelessWidget {
  const AirgappedSigningModal({
    required this.phase,
    List<String>? urParts,
    this.liveImage,
    required this.error,
    required this.title,
    required this.subtitle,
    required this.instruction,
    required this.primaryLabel,
    required this.onPrimary,
    required this.secondaryLabel,
    required this.onSecondary,
    this.liveScanTitle,
    this.auxiliaryAction,
    super.key,
  }) : assert(urParts == null || liveImage == null),
       urParts = urParts ?? const <String>[];

  final AirgappedSigningModalPhase phase;
  final List<String> urParts;
  final QrImage? liveImage;
  final String? error;

  /// A live transport supplies a single current frame and its own device title.
  final String? liveScanTitle;
  final Widget? auxiliaryAction;
  final String title;
  final String? subtitle;
  final String? instruction;
  final String? primaryLabel;
  final VoidCallback? onPrimary;
  final String? secondaryLabel;
  final VoidCallback? onSecondary;

  Widget _header(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        title,
        style: AppTypography.bodyLarge.copyWith(
          color: context.colors.text.accent,
          fontWeight: FontWeight.w600,
        ),
      ),
      if (subtitle case final label?)
        Text(
          label,
          style: AppTypography.bodyMedium.copyWith(
            color: context.colors.text.secondary,
          ),
        ),
    ],
  );

  Widget _instruction(BuildContext context) => Text(
    instruction!,
    style: AppTypography.bodyMedium.copyWith(color: context.colors.text.accent),
  );

  Widget _actions() {
    final primary = primaryLabel;
    final secondary = secondaryLabel;
    Widget button(String label, VoidCallback? action, {bool ghost = false}) =>
        AppButton(
          key: ValueKey(
            ghost
                ? 'keystone_signing_secondary_action'
                : 'keystone_signing_primary_action',
          ),
          onPressed: action,
          variant:
              ghost &&
                  (primary != null ||
                      phase != AirgappedSigningModalPhase.failed)
              ? AppButtonVariant.ghost
              : AppButtonVariant.primary,
          expand: true,
          constrainContent: true,
          growWithContent: true,
          child: Text(label),
        );
    if (primary != null && secondary != null) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          button(primary, onPrimary),
          const SizedBox(height: AppSpacing.xs),
          button(secondary, onSecondary, ghost: true),
        ],
      );
    }
    if (primary != null) return button(primary, onPrimary);
    if (secondary != null) return button(secondary, onSecondary, ghost: true);
    return const SizedBox.shrink();
  }

  @override
  Widget build(BuildContext context) =>
      AirgappedSigningFocus(child: _buildContent(context));

  Widget _buildContent(BuildContext context) {
    if (phase == AirgappedSigningModalPhase.failed) {
      return AppModalCard(
        width: 396,
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _header(context),
                    const SizedBox(height: AppSpacing.s),
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        error ??
                            context
                                .l10n
                                .commonKeystoneSigningCouldNotBePrepared,
                        style: AppTypography.bodyMedium.copyWith(
                          color: context.colors.text.destructive,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            _actions(),
          ],
        ),
      );
    }
    final hasInstruction = instruction?.isNotEmpty == true;
    final hasActions = primaryLabel != null || secondaryLabel != null;
    final helpVisible =
        liveScanTitle == null &&
        phase == AirgappedSigningModalPhase.ready &&
        urParts.isNotEmpty;
    // Reserve room for scan guidance and help in the split layout so
    // the title and Cancel stay put as the QR becomes available.
    final details = ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: hasActions
            ? MediaQuery.textScalerOf(context).scale(AppSpacing.xl3)
            : 0,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          _header(context),
          if (hasInstruction) ...[
            const SizedBox(height: AppSpacing.sm),
            _instruction(context),
          ],
          ?auxiliaryAction,
          if (helpVisible) ...[
            const SizedBox(height: AppSpacing.xs),
            KeystoneScanHelp(visible: true, urParts: urParts),
          ],
        ],
      ),
    );
    return LayoutBuilder(
      builder: (_, constraints) {
        final width = math.min(
          760.0,
          math.max(0.0, constraints.maxWidth - AppSpacing.md * 2),
        );
        final split =
            width >= 696 &&
            (liveScanTitle != null ||
                MediaQuery.textScalerOf(context).scale(14) <= 21);
        final qr = AirgappedSigningQr(
          // Reserve the full square before the first frame tells us its grid.
          fillSurface: split,
          liveScanTitle: liveScanTitle,
          liveImage: liveImage,
          phase: switch (phase) {
            AirgappedSigningModalPhase.preparing =>
              KeystonePcztQrStagePhase.preparing,
            AirgappedSigningModalPhase.ready => KeystonePcztQrStagePhase.ready,
            AirgappedSigningModalPhase.failed =>
              KeystonePcztQrStagePhase.failed,
          },
          urParts: urParts,
          error: error,
        );
        return ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: math.max(0, constraints.maxHeight - AppSpacing.md * 2),
          ),
          child: Container(
            width: width,
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.sm,
              AppSpacing.base,
              AppSpacing.sm,
              AppSpacing.sm,
            ),
            decoration: BoxDecoration(
              color: context.colors.background.base,
              borderRadius: BorderRadius.circular(AppRadii.large),
              boxShadow: appModalShadow,
            ),
            child: split
                ? Row(
                    children: [
                      Expanded(flex: 2, child: qr),
                      const SizedBox(width: AppSpacing.md),
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: SingleChildScrollView(child: details),
                            ),
                            if (hasActions) ...[
                              const SizedBox(height: AppSpacing.sm),
                              _actions(),
                            ],
                          ],
                        ),
                      ),
                    ],
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _header(context),
                      const SizedBox(height: AppSpacing.s),
                      Flexible(child: qr),
                      if (hasInstruction) ...[
                        const SizedBox(height: AppSpacing.s),
                        _instruction(context),
                      ],
                      ?auxiliaryAction,
                      if (helpVisible) ...[
                        const SizedBox(height: AppSpacing.xs),
                        KeystoneScanHelp(visible: true, urParts: urParts),
                      ],
                      if (hasActions) ...[
                        const SizedBox(height: AppSpacing.s),
                        _actions(),
                      ],
                    ],
                  ),
          ),
        );
      },
    );
  }
}
