import 'package:flutter/material.dart' show Material, MaterialType, showDialog;
import 'package:flutter/widgets.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_desktop_shell.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/layout/app_main_sidebar.dart';
import '../../../core/layout/app_pane_floating_bar.dart';
import '../../../core/layout/app_pane_scroll_scaffold.dart';
import '../../../core/layout/content_overlay_inset.dart';
import '../../../core/layout/mobile/mobile_sticky_bottom_action.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../pay/widgets/pay_wizard_page.dart';
import '../../pay/widgets/pay_wizard_stepper.dart';
import 'post_quantum_vault_views.dart';

const _mobile = kAppFormFactor == AppFormFactor.mobile;

/// Desktop dialogs open above the page Scaffold. Give both the source picker
/// and address preview a Material text style without painting another surface.
Future<T?> showPostQuantumMoveDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
}) => showDialog<T>(
  context: context,
  barrierColor: context.colors.background.neutralScrim,
  builder: (_) => Padding(
    padding: contentOverlayInsets.value,
    child: Center(
      child: SingleChildScrollView(
        child: Material(
          type: MaterialType.transparency,
          child: Builder(builder: builder),
        ),
      ),
    ),
  ),
);

/// Deposit has three steps on desktop. Withdrawal goes directly to review.
class PostQuantumMovePage extends StatelessWidget {
  const PostQuantumMovePage({
    required this.title,
    required this.children,
    required this.onContinue,
    this.step,
    this.actionLabel,
    this.cancelLabel,
    this.onCancel,
    super.key,
  });
  final String title;
  final int? step;
  final List<Widget> children;
  final String? actionLabel, cancelLabel;
  final VoidCallback? onContinue, onCancel;

  @override
  Widget build(BuildContext context) {
    final review = cancelLabel != null;
    final actions = Column(
      crossAxisAlignment: _mobile
          ? CrossAxisAlignment.stretch
          : CrossAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: [
        AppButton(
          expand: _mobile,
          minWidth: 196,
          growWithContent: true,
          onPressed: onContinue,
          child: Text(actionLabel ?? context.l10n.commonContinue),
        ),
        if (review) ...[
          const SizedBox(height: AppSpacing.s),
          AppButton(
            variant: AppButtonVariant.ghost,
            expand: _mobile,
            minWidth: 196,
            onPressed: onCancel,
            child: Text(cancelLabel!),
          ),
        ],
      ],
    );
    if (_mobile) {
      return PostQuantumPageShell(
        title: title,
        mobileTopInset: AppSpacing.s,
        child: Column(
          children: [
            Expanded(
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(
                  AppSpacing.sm,
                  review ? 42 : 18,
                  AppSpacing.sm,
                  AppSpacing.sm,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: children,
                ),
              ),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(
                AppSpacing.sm,
                AppSpacing.s,
                AppSpacing.sm,
                review || MediaQuery.viewInsetsOf(context).bottom > 0
                    ? kMobileFooterGap
                    : AppSpacing.md,
              ),
              child: actions,
            ),
          ],
        ),
      );
    }
    return AppDesktopShell(
      sidebar: const AppMainSidebar(),
      pane: AppDesktopPane(
        padding: EdgeInsets.zero,
        child: AppPaneFloatingBar(
          visible: true,
          overlayWidth: PayWizardPage.contentWidth,
          bar: actions,
          builder: (context, bottomReserve) => AppPaneScrollScaffold(
            toolbar: const AppPaneToolbar(backLinkMinWidth: 60),
            padding: EdgeInsets.only(
              top: review ? AppSpacing.sm : 28,
              bottom: bottomReserve,
            ),
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: PayWizardPage.contentWidth,
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        title,
                        textAlign: TextAlign.center,
                        style: AppTypography.headlineSmall.copyWith(
                          color: context.colors.text.accent,
                        ),
                      ),
                      if (step != null) ...[
                        const SizedBox(height: AppSpacing.sm),
                        PayWizardStepper(
                          currentIndex: step!,
                          middleLabel: context.l10n.postQuantumConfirm,
                        ),
                      ],
                      SizedBox(
                        height: review
                            ? AppSpacing.md
                            : step == 1
                            ? 36
                            : 44,
                      ),
                      ...children,
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
