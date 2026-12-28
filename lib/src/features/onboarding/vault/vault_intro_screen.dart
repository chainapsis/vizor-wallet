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
import '../shared/desktop_connect_intro_layout.dart';
import '../shared/onboarding_chrome.dart';
import 'vault_account_scan_screen.dart' show vaultQuantumSafeAvailableProvider;

/// Intro before the Vizor Vault account scan, in the Keystone intro layout of
/// each form factor: what viewing access Vizor gets, then how to show the
/// account QR.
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
        bodyPadding: EdgeInsets.zero,
        child: DesktopConnectIntroLayout(
          title: context.l10n.vaultConnectVizorVault,
          subtitle: context.l10n.vaultPrepareYourVizorVault,
          firstIconName: AppIcons.eye,
          preparationIcon: const VaultAppIcon(size: 24),
          firstTitle: accessTitle,
          firstBody: DesktopConnectIntroBody(accessBody),
          stepGroups: [vaultSteps, vizorSteps],
          continueLabel: context.l10n.keystoneImReadyNow,
          onContinue: () => _continue(context),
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
