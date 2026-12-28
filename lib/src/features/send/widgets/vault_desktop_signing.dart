import 'package:flutter/widgets.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_modal_card.dart' show appModalShadow;
import '../../airgapped_signing/widgets/airgapped_signing_focus.dart';
import '../../onboarding/vault/vault_desktop_widgets.dart';

/// Keep the request, camera and recovery actions over the same review screen.
class VaultDesktopSigningModal extends StatelessWidget {
  const VaultDesktopSigningModal({
    required this.child,
    this.onCancel,
    super.key,
  });

  final Widget child;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) => AirgappedSigningFocus(
    child: SafeArea(
      minimum: const EdgeInsets.all(AppSpacing.sm),
      child: Center(
        child: SizedBox(
          key: const ValueKey('vault_sign_modal'),
          width: 468,
          height: 656,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: context.colors.background.base,
              borderRadius: BorderRadius.circular(AppRadii.large),
              boxShadow: appModalShadow,
            ),
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.md),
              child: Column(
                children: [
                  Row(
                    children: [
                      const Expanded(child: VaultDesktopBrand()),
                      if (onCancel != null)
                        Flexible(
                          child: Align(
                            alignment: AlignmentDirectional.centerEnd,
                            child: IntrinsicWidth(
                              child: AppButton(
                                variant: AppButtonVariant.ghost,
                                size: AppButtonSize.medium,
                                leading: const AppIcon(AppIcons.cross),
                                growWithContent: true,
                                constrainContent: true,
                                onPressed: onCancel,
                                child: Text(context.l10n.commonCancel),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  Expanded(child: child),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class VaultDesktopSigningStep extends StatelessWidget {
  const VaultDesktopSigningStep({
    required this.scanning,
    required this.round,
    required this.description,
    required this.stage,
    this.action,
    super.key,
  });

  final bool scanning;
  final String? round;
  final String description;
  final Widget stage;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final colors = context.colors.background;
    return Column(
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, space) => Align(
              alignment: Alignment.topCenter,
              child: SingleChildScrollView(
                key: ValueKey(scanning),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox(height: AppSpacing.sm),
                    Semantics(
                      container: true,
                      label: l.ledgerProcedureStep(scanning ? '2' : '1', '2'),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        spacing: AppSpacing.xxs,
                        children: [
                          for (final active in [!scanning, scanning])
                            Container(
                              width: 22,
                              height: 5,
                              decoration: BoxDecoration(
                                color: active
                                    ? colors.brandCrimsonStrong
                                    : colors.neutralSubtleOpacity,
                                borderRadius: BorderRadius.circular(
                                  AppRadii.full,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (round case final label?) ...[
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        label,
                        style: AppTypography.bodyMedium.copyWith(
                          color: context.colors.text.secondary,
                        ),
                      ),
                    ],
                    const SizedBox(height: AppSpacing.sm),
                    VaultDesktopHeading(
                      title: scanning
                          ? l.vaultScanTheSignedResponse
                          : l.vaultScanWithVizorVault,
                      description: description,
                    ),
                    const SizedBox(height: AppSpacing.md),
                    // Reserve room for the camera picker or the QR tools.
                    SizedBox(
                      width: scanning
                          ? (space.maxHeight - 200).clamp(284.0, 334.0)
                          : (space.maxHeight - 190).clamp(270.0, 380.0),
                      child: stage,
                    ),
                    const SizedBox(height: AppSpacing.sm),
                  ],
                ),
              ),
            ),
          ),
        ),
        ?action,
      ],
    );
  }
}
