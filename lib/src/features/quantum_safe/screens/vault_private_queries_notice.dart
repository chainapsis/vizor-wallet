import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/layout/mobile/app_mobile_sheet.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_modal_card.dart';
import '../../settings/settings_focus.dart';
import 'post_quantum_move_page.dart';

/// Explains a deposit or withdrawal that Private queries refused: a sheet on
/// mobile, a dialog on desktop, with a way to the setting.
Future<void> showVaultPrivateQueriesNotice(
  BuildContext context,
  WidgetRef ref,
) {
  final l = context.l10n;
  void openSettings(BuildContext modal) {
    Navigator.of(modal).pop();
    openSettingsAt(context, ref, SettingsFocus.privateQueries);
  }

  Widget body(BuildContext modal) => Column(
    key: const ValueKey('vault_private_queries_notice'),
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(
        l.postQuantumPrivateQueriesBody,
        style: AppTypography.bodyMedium.copyWith(
          color: modal.colors.text.secondary,
        ),
      ),
      const SizedBox(height: AppSpacing.md),
      AppButton(
        key: const ValueKey('vault_private_queries_settings'),
        expand: true,
        onPressed: () => openSettings(modal),
        child: Text(l.postQuantumPrivateQueriesSettings),
      ),
      const SizedBox(height: AppSpacing.s),
      AppButton(
        variant: AppButtonVariant.ghost,
        expand: true,
        onPressed: () => Navigator.of(modal).pop(),
        child: Text(l.commonClose),
      ),
    ],
  );

  if (kAppFormFactor == AppFormFactor.mobile) {
    return showAppMobileSheet<void>(
      context: context,
      builder: (sheet) => MobileModalScaffold(
        title: l.postQuantumPrivateQueriesTitle,
        titleMaxLines: 3,
        onClose: () => Navigator.of(sheet).pop(),
        child: body(sheet),
      ),
    );
  }
  return showPostQuantumMoveDialog<void>(
    context: context,
    builder: (dialog) => AppModalCard(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l.postQuantumPrivateQueriesTitle,
            style: AppTypography.bodyLarge.copyWith(
              fontWeight: FontWeight.w600,
              color: dialog.colors.text.accent,
            ),
          ),
          const SizedBox(height: AppSpacing.s),
          body(dialog),
        ],
      ),
    ),
  );
}
