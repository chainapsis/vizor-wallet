import '../../../core/widgets/vault_app_icon.dart';
import 'package:zcash_wallet/src/core/l10n/l10n.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/layout/app_form_factor.dart';
import '../../../core/widgets/app_icon.dart';
import '../import/desktop_import_navigation.dart';
import '../mobile/mobile_connect_intro_layout.dart';
import '../mobile/mobile_onboarding_progress.dart';
import '../mobile/mobile_onboarding_progress_scope.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import 'vault_desktop_widgets.dart';
import '../shared/onboarding_chrome.dart';
import 'vault_account_scan_screen.dart' show vaultQuantumSafeAvailableProvider;

/// Explain viewing access before asking to open the camera.
class VaultIntroScreen extends ConsumerWidget {
  const VaultIntroScreen({this.backTarget, super.key});

  /// Desktop pane back target; mobile pops the route.
  final OnboardingBackTarget? backTarget;

  Future<void> _continue(BuildContext context) async {
    if (kAppFormFactor == AppFormFactor.mobile) {
      await context.pushOnboarding('/onboarding/vault/scan');
    } else {
      context.go(desktopImportLocation(context, '/onboarding/vault/scan'));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final accessTitle = l10n.vaultCheckWhatVizorCanSee;
    final accessBody = l10n.vaultVizorGetsViewingAccessToThisAccount;
    final vaultSteps = (
      title: l10n.vaultOnVizorVault,
      steps: [
        l10n.vaultTapConnectAWalletApp,
        if (ref.watch(vaultQuantumSafeAvailableProvider))
          l10n.vaultIntroQuantumSafeStep,
      ],
    );
    final vizorSteps = (
      title: l10n.keystoneOnVizor,
      steps: [l10n.vaultScanTheAccountQROnVizorVault],
    );

    if (kAppFormFactor == AppFormFactor.desktop) {
      return OnboardingPaneChrome(
        backTarget:
            backTarget ??
            OnboardingBackTarget.route(
              label: context.l10n.onboardingWelcome,
              routePath: '/welcome',
            ),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(
                      vertical: AppSpacing.sm,
                    ),
                    child: Column(
                      children: [
                        const VaultAppIcon(size: 64),
                        const SizedBox(height: AppSpacing.md),
                        VaultDesktopHeading(
                          title: l10n.vaultConnectVizorVault,
                          description: accessBody,
                        ),
                        const SizedBox(height: AppSpacing.md),
                        DecoratedBox(
                          decoration: BoxDecoration(
                            color: context.colors.background.homeCard,
                            borderRadius: BorderRadius.circular(AppRadii.large),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(AppSpacing.md),
                            child: Column(
                              children: [
                                _DeviceInstructions(
                                  icon: AppIcons.qr,
                                  title: vaultSteps.title,
                                  steps: vaultSteps.steps,
                                ),
                                const SizedBox(height: AppSpacing.md),
                                _DeviceInstructions(
                                  icon: AppIcons.monitor,
                                  title: vizorSteps.title,
                                  steps: vizorSteps.steps,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                AppButton(
                  onPressed: () => _continue(context),
                  leading: const AppIcon(AppIcons.camera),
                  minWidth: 196,
                  constrainContent: true,
                  growWithContent: true,
                  child: Text(l10n.vaultScanTheAccountQR),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return MobileConnectIntroLayout(
      progress: MobileOnboardingProgressScope.of(
        context,
      ).at(OnboardingFlow.vault, OnboardingStage.deviceIntro).value,
      onBack: () => Navigator.of(context).maybePop(),
      title: context.l10n.vaultConnectVizorVault,
      subtitle: context.l10n.vaultPrepareYourVizorVault,
      continueKey: const ValueKey('vault_intro_continue'),
      onContinue: () => _continue(context),
      firstCardKey: const ValueKey('vault_intro_access_card'),
      firstIconName: AppIcons.eye,
      preparationIcon: const VaultAppIcon(size: 24),
      firstTitle:
          '1. $accessTitle', // l10n-ignore: step number before a localized title
      firstBody: MobileConnectIntroBody(accessBody),
      prepareCardKey: const ValueKey('vault_intro_prepare_card'),
      stepGroups: [
        MobileConnectIntroStepGroup(
          title: vaultSteps.title,
          steps: vaultSteps.steps,
        ),
        MobileConnectIntroStepGroup(
          title: vizorSteps.title,
          steps: vizorSteps.steps,
        ),
      ],
    );
  }
}

class _DeviceInstructions extends StatelessWidget {
  const _DeviceInstructions({
    required this.icon,
    required this.title,
    required this.steps,
  });
  final String icon;
  final String title;
  final List<String> steps;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      AppIcon(icon, size: 20, color: context.colors.icon.brandCrimson),
      const SizedBox(width: AppSpacing.sm),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: AppTypography.bodyMediumStrong.copyWith(
                color: context.colors.text.primary,
              ),
            ),
            for (final step in steps) ...[
              const SizedBox(height: AppSpacing.xxs),
              Text(
                step,
                style: AppTypography.bodyMedium.copyWith(
                  color: context.colors.text.secondary,
                ),
              ),
            ],
          ],
        ),
      ),
    ],
  );
}
