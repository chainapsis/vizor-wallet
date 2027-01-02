import 'package:zcash_wallet/src/core/l10n/l10n.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/layout/app_desktop_shell.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../providers/rpc_endpoint_provider.dart';
import '../../../core/layout/app_form_factor.dart';
import '../import/desktop_import_navigation.dart';
import '../mobile/mobile_onboarding_progress_scope.dart';
import '../shared/onboarding_chrome.dart';
import '../shared/onboarding_sidebar_illustration.dart';
import '../shared/onboarding_flow_args.dart';
import 'vault_account_scan_controller.dart';

enum VaultOnboardingStep { intro, scan, account, birthday, customise, password }

VaultAccountDraft? vaultAccountDraftFrom(Object? args) => switch (args) {
  VaultBirthdayArgs() => args.draft,
  CustomiseAccountArgs() when args.flow == SetPasswordFlow.importVault =>
    args.setupArgs.vaultAccountDraft,
  SetPasswordScreenArgs() when args.flow == SetPasswordFlow.importVault =>
    args.vaultAccountDraft,
  _ => null,
};

bool hasCurrentVaultAccountDraft(BuildContext context, Object? args) {
  final container = ProviderScope.containerOf(context);
  final network = container.read(rpcEndpointProvider).networkName;
  return vaultAccountDraftFrom(args)?.matchesNetwork(network) ?? false;
}

/// Preserve the route's rejection while explaining a stale network draft.
String vaultPairingRecoveryLocation(
  BuildContext context,
  Object? args,
  String fallback, {
  String? scanLocation,
}) {
  if (vaultAccountDraftFrom(args) == null ||
      hasCurrentVaultAccountDraft(context, args)) {
    return fallback;
  }
  final uri = Uri.parse(scanLocation ?? fallback);
  return uri
      .replace(
        queryParameters: {...uri.queryParameters, 'notice': 'network-changed'},
      )
      .toString();
}

// Confirmation, birthday, customisation and password routes share one draft.
// A route change can dispose one screen while its successor still needs it.
final _pairingDraftLifetime = Provider.autoDispose
    .family<void, VaultAccountDraft>(
      (ref, draft) => ref.onDispose(draft.clear),
    );

class VaultPairingNetworkGuard extends ConsumerWidget {
  const VaultPairingNetworkGuard({
    required this.draft,
    required this.child,
    super.key,
  });
  final VaultAccountDraft draft;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(_pairingDraftLifetime(draft));
    final network = ref.watch(
      rpcEndpointProvider.select((value) => value.networkName),
    );
    if (!draft.matchesNetwork(network)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!context.mounted) return;
        if (kAppFormFactor == AppFormFactor.mobile) {
          context.goOnboarding(
            '/onboarding/vault/scan',
            extra: VaultScanNotice.networkChanged,
          );
        } else {
          context.go(
            desktopImportLocation(context, '/onboarding/vault/scan'),
            extra: VaultScanNotice.networkChanged,
          );
        }
      });
      return const SizedBox.shrink();
    }
    return child;
  }
}

Widget guardVaultPairing(Object? args, Widget child) {
  final draft = vaultAccountDraftFrom(args);
  return draft == null
      ? child
      : VaultPairingNetworkGuard(draft: draft, child: child);
}

class VaultOnboardingShell extends StatelessWidget {
  const VaultOnboardingShell({
    required this.location,
    required this.showPasswordStep,
    required this.child,
    this.addingQuantumSafe = false,
    this.updatingKeys = false,
    super.key,
  });

  final String location;
  final bool showPasswordStep;
  final Widget child;

  /// Receive opened the scan to add Quantum-Safe to an account Vizor has, so
  /// only the scan and the confirmation are steps.
  final bool addingQuantumSafe;
  final bool updatingKeys;

  @override
  Widget build(BuildContext context) {
    final step = location.contains('/customise-account')
        ? VaultOnboardingStep.customise
        : location.contains('/set-password')
        ? VaultOnboardingStep.password
        : location.contains('/birthday')
        ? VaultOnboardingStep.birthday
        : location.contains('/account')
        ? VaultOnboardingStep.account
        : location.contains('/intro')
        ? VaultOnboardingStep.intro
        : VaultOnboardingStep.scan;
    return AppDesktopShell(
      hideSidebarWhenNarrow: true,
      sidebarWidth: kAppDesktopSidebarWidth,
      sidebar: OnboardingSidebarChrome(
        steps: [
          for (final entry in [
            if (addingQuantumSafe || updatingKeys) ...[
              (
                VaultOnboardingStep.scan,
                context.l10n.vaultScanAccountQR,
                AppIcons.qr,
              ),
              (
                VaultOnboardingStep.account,
                updatingKeys
                    ? context.l10n.vaultUpdateKeysTitle
                    : context.l10n.vaultAddQuantumSafe,
                updatingKeys ? AppIcons.lock : AppIcons.transparentBalance,
              ),
            ] else ...[
              // Title Case sidebar labels match the Keystone onboarding steps.
              (
                VaultOnboardingStep.intro,
                context.l10n.keystoneStepHowToConnect,
                AppIcons.book,
              ),
              (
                VaultOnboardingStep.scan,
                context.l10n.vaultScanAccountQR,
                AppIcons.qr,
              ),
              (
                VaultOnboardingStep.account,
                context.l10n.settingsSectionAccount,
                AppIcons.user,
              ),
              (
                VaultOnboardingStep.birthday,
                context.l10n.onboardingStepWalletBirthdayHeight,
                AppIcons.block,
              ),
              (
                VaultOnboardingStep.customise,
                context.l10n.commonCustomiseAccount,
                AppIcons.user,
              ),
              if (showPasswordStep)
                (
                  VaultOnboardingStep.password,
                  context.l10n.onboardingStepSetPassword,
                  AppIcons.lock,
                ),
            ],
          ])
            OnboardingSidebarStepData(
              label: entry.$2,
              iconName: entry.$3,
              active: entry.$1 == step,
            ),
        ],
        illustration: OnboardingSidebarIllustration(
          artwork: switch (step) {
            VaultOnboardingStep.birthday =>
              OnboardingSidebarArtwork.walletDetails,
            VaultOnboardingStep.customise =>
              OnboardingSidebarArtwork.customiseAccount,
            VaultOnboardingStep.password =>
              OnboardingSidebarArtwork.setPassword,
            _ => OnboardingSidebarArtwork.intro,
          },
        ),
      ),
      pane: child,
    );
  }
}
