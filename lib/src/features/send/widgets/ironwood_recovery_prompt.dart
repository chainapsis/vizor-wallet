import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_modal_shape.dart';

/// A public scan is permission for one spend. Closing or leaving the
/// dialog unanswered must never start downloading blocks.
Future<bool> confirmPublicIronwoodRecovery(BuildContext context) async {
  final navigator = Navigator.of(context, rootNavigator: true);
  final route = DialogRoute<bool>(
    context: context,
    barrierDismissible: false,
    builder: (dialog) {
      final l = dialog.l10n;
      final colors = dialog.colors;
      return Dialog(
        backgroundColor: colors.background.ground,
        shape: appModalShape(BorderRadius.circular(AppRadii.medium)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  l.keySwitchPublicRecoveryTitle,
                  style: AppTypography.bodyMediumStrong.copyWith(
                    color: colors.text.accent,
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                Text(
                  l.keySwitchPublicRecoveryBody,
                  style: AppTypography.bodyMedium.copyWith(
                    color: colors.text.secondary,
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                AppButton(
                  expand: true,
                  constrainContent: true,
                  growWithContent: true,
                  variant: AppButtonVariant.destructive,
                  onPressed: () => navigator.pop(true),
                  child: Text(
                    l.keySwitchPublicRecoveryConfirm,
                    textAlign: TextAlign.center,
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),
                AppButton(
                  expand: true,
                  constrainContent: true,
                  growWithContent: true,
                  variant: AppButtonVariant.ghost,
                  onPressed: () => navigator.pop(false),
                  child: Text(l.commonCancel),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
  // Dismiss the warning before the native signing request expires.
  final timer = Timer(const Duration(seconds: 110), () {
    if (route.isActive) navigator.removeRoute(route);
  });
  try {
    return await navigator.push(route) == true;
  } finally {
    timer.cancel();
  }
}
