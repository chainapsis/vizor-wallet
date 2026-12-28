import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../services/sapling_params.dart';

/// The Sapling proving parameters for a proposal that needs them, asking
/// before a download. Null when the user declines.
Future<SaplingParamsStatus?> confirmSaplingParams(
  BuildContext context, {
  required void Function(String message) log,
}) async {
  var params = await loadSaplingParamsStatus();
  if (params.complete) return params;
  if (!context.mounted) return null;
  final confirmed = await showDialog<bool>(
    context: context,
    barrierColor: Colors.transparent,
    builder: (dialog) => SaplingParamsPrompt(
      onDownload: () => Navigator.of(dialog).pop(true),
      onCancel: () => Navigator.of(dialog).pop(false),
    ),
  );
  if (confirmed != true) return null;
  await downloadMissingSaplingParams(params, log: log);
  params = await loadSaplingParamsStatus();
  return params.complete ? params : null;
}

class SaplingParamsPrompt extends StatelessWidget {
  const SaplingParamsPrompt({
    required this.onDownload,
    required this.onCancel,
    super.key,
  });

  final VoidCallback onDownload;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;

    return Material(
      type: MaterialType.transparency,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onCancel,
              child: BackdropFilter(
                filter: ui.ImageFilter.blur(sigmaX: 15, sigmaY: 15),
                child: ColoredBox(color: colors.background.neutralScrim),
              ),
            ),
          ),
          Center(
            child: Container(
              width: 312,
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.sm,
                AppSpacing.md,
                AppSpacing.sm,
                AppSpacing.md,
              ),
              decoration: BoxDecoration(
                color: colors.background.ground,
                borderRadius: BorderRadius.circular(AppRadii.large),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          color: colors.background.neutralSubtleOpacity,
                          shape: BoxShape.circle,
                        ),
                        child: Center(
                          child: AppIcon(
                            AppIcons.importWallet,
                            size: AppIconSize.medium,
                            color: colors.icon.regular,
                          ),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.xs),
                      Expanded(
                        child: Text(
                          context.l10n.sendSaplingDownloadTitle,
                          style: AppTypography.bodyLarge.copyWith(
                            color: colors.text.accent,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.md),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.xxs,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          context.l10n.sendSaplingDownloadBody,
                          style: AppTypography.bodyMedium.copyWith(
                            color: colors.text.accent,
                          ),
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          context.l10n.sendSaplingDownloadNote,
                          style: AppTypography.bodyMedium.copyWith(
                            color: colors.text.secondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  AppButton(
                    onPressed: onDownload,
                    minWidth: 280,
                    child: Text(context.l10n.commonDownload),
                  ),
                  const SizedBox(height: AppSpacing.s),
                  AppButton(
                    onPressed: onCancel,
                    variant: AppButtonVariant.ghost,
                    minWidth: 280,
                    child: Text(context.l10n.commonCancel),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
