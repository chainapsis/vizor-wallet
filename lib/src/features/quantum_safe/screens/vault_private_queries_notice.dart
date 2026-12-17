import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/layout/mobile/app_mobile_sheet.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_modal_card.dart';
import '../../settings/settings_focus.dart';
import 'post_quantum_move_page.dart';

const _mobile = kAppFormFactor == AppFormFactor.mobile;

/// Explains a deposit or withdrawal that Private queries refused: a sheet on
/// mobile, a dialog on desktop, with a way to the setting. It opens only
/// after Continue or Max is refused, never on its own.
Future<void> showVaultPrivateQueriesNotice(
  BuildContext context,
  WidgetRef ref,
) {
  void openSettings(BuildContext modal) {
    Navigator.of(modal).pop();
    openSettingsAt(context, ref, SettingsFocus.privateQueries);
  }

  if (_mobile) {
    return showAppMobileSheet<void>(
      context: context,
      builder: (sheet) => MobileModalScaffold(
        title: context.l10n.postQuantumPrivateQueriesTitle,
        showTitle: false,
        onClose: () => Navigator.of(sheet).pop(),
        child: _NoticeBody(
          onSettings: () => openSettings(sheet),
          onClose: () => Navigator.of(sheet).pop(),
        ),
      ),
    );
  }
  return showPostQuantumMoveDialog<void>(
    context: context,
    builder: (dialog) => AppModalCard(
      child: _NoticeBody(
        onSettings: () => openSettings(dialog),
        onClose: () => Navigator.of(dialog).pop(),
      ),
    ),
  );
}

/// The hidden eye, a "Coming soon" badge, then the copy and the two actions,
/// centred.
class _NoticeBody extends StatelessWidget {
  const _NoticeBody({required this.onSettings, required this.onClose});
  final VoidCallback onSettings, onClose;

  @override
  Widget build(BuildContext context) {
    final c = context.colors, l = context.l10n;
    return Column(
      key: const ValueKey('vault_private_queries_notice'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: Container(
            width: _mobile ? 72 : 64,
            height: _mobile ? 72 : 64,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: c.background.neutralSubtleOpacity,
            ),
            child: AppIcon(
              AppIcons.eyeClosed,
              size: _mobile ? 36 : 32,
              color: c.icon.accent,
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Center(
          child: Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.s,
              vertical: AppSpacing.xxs,
            ),
            decoration: BoxDecoration(
              color: c.background.brandCrimsonSubtle,
              borderRadius: BorderRadius.circular(AppRadii.full),
            ),
            child: Text(
              l.postQuantumPrivateQueriesComing,
              style: AppTypography.labelMedium.copyWith(
                fontWeight: FontWeight.w600,
                color: c.text.brandCrimson,
              ),
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.s),
        Text(
          l.postQuantumPrivateQueriesTitle,
          textAlign: TextAlign.center,
          style: AppTypography.bodyLarge.copyWith(
            fontWeight: FontWeight.w600,
            color: c.text.accent,
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          l.postQuantumPrivateQueriesBody,
          textAlign: TextAlign.center,
          style: AppTypography.bodyMedium.copyWith(color: c.text.secondary),
        ),
        const SizedBox(height: AppSpacing.md),
        AppButton(
          key: const ValueKey('vault_private_queries_settings'),
          expand: true,
          onPressed: onSettings,
          child: Text(l.postQuantumPrivateQueriesSettings),
        ),
        const SizedBox(height: AppSpacing.s),
        AppButton(
          variant: AppButtonVariant.ghost,
          expand: true,
          onPressed: onClose,
          child: Text(l.commonClose),
        ),
      ],
    );
  }
}
