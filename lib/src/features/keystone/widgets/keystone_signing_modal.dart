import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_modal_card.dart' show appModalShadow;
import 'keystone_pczt_qr_stage.dart';
import 'keystone_scan_help.dart';
import 'keystone_signing_focus.dart';
import 'keystone_signing_qr.dart';

enum KeystoneSigningModalPhase { preparing, ready, failed }

class KeystoneSigningModal extends StatelessWidget {
  const KeystoneSigningModal({
    required this.phase,
    required this.urParts,
    required this.error,
    required this.title,
    required this.subtitle,
    required this.instruction,
    required this.primaryLabel,
    required this.onPrimary,
    required this.secondaryLabel,
    required this.onSecondary,
    this.networkUpgradeNotice = false,
    super.key,
  });

  final KeystoneSigningModalPhase phase;
  final List<String> urParts;
  final String? error;
  final String title;
  final String subtitle;
  final String? instruction;
  final String? primaryLabel;
  final VoidCallback? onPrimary;
  final String? secondaryLabel;
  final VoidCallback? onSecondary;

  /// Shows [KeystoneNetworkUpgradeNotice]: callers pass
  /// `keystoneNetworkUpgradeNoticeProvider`.
  final bool networkUpgradeNotice;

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
      Text(
        subtitle,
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
          variant: ghost ? AppButtonVariant.ghost : AppButtonVariant.primary,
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
      KeystoneSigningFocus(child: _buildContent(context));

  Widget _buildContent(BuildContext context) {
    final hasInstruction = instruction?.isNotEmpty == true;
    final hasActions = primaryLabel != null || secondaryLabel != null;
    final helpVisible =
        phase == KeystoneSigningModalPhase.ready && urParts.isNotEmpty;
    final qr = KeystoneSigningQr(
      phase: switch (phase) {
        KeystoneSigningModalPhase.preparing =>
          KeystonePcztQrStagePhase.preparing,
        KeystoneSigningModalPhase.ready => KeystonePcztQrStagePhase.ready,
        KeystoneSigningModalPhase.failed => KeystonePcztQrStagePhase.failed,
      },
      urParts: urParts,
      error: error,
    );
    return LayoutBuilder(
      builder: (_, constraints) {
        final width = math.min(
          760.0,
          math.max(0.0, constraints.maxWidth - AppSpacing.md * 2),
        );
        final split =
            width >= 696 && MediaQuery.textScalerOf(context).scale(14) <= 21;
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
                              child: SingleChildScrollView(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    _header(context),
                                    if (hasInstruction) ...[
                                      const SizedBox(height: AppSpacing.sm),
                                      _instruction(context),
                                    ],
                                    if (networkUpgradeNotice) ...[
                                      const SizedBox(height: AppSpacing.sm),
                                      const KeystoneNetworkUpgradeNotice(),
                                    ],
                                    if (helpVisible) ...[
                                      const SizedBox(height: AppSpacing.xs),
                                      KeystoneScanHelp(
                                        visible: true,
                                        urParts: urParts,
                                      ),
                                    ],
                                  ],
                                ),
                              ),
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
                      if (networkUpgradeNotice) ...[
                        const SizedBox(height: AppSpacing.xs),
                        const KeystoneNetworkUpgradeNotice(),
                      ],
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
