import 'package:zcash_wallet/src/core/l10n/l10n.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/layout/app_form_factor.dart';
import '../../../providers/rpc_endpoint_provider.dart';
import '../import/desktop_import_navigation.dart';
import '../mobile/mobile_import_birthday_screen.dart';
import '../mobile/mobile_onboarding_progress.dart';
import '../mobile/mobile_onboarding_progress_scope.dart';
import '../shared/onboarding_chrome.dart';
import '../shared/onboarding_flow_args.dart';
import '../shared/wallet_birthday_screen.dart';
import 'vault_account_scan_controller.dart';

final vaultBirthdayMetadataEnabledProvider = Provider<bool>((_) => true);

class VaultWalletBirthdayScreen extends ConsumerWidget {
  const VaultWalletBirthdayScreen({required this.args, super.key});
  final VaultBirthdayArgs args;

  Future<void> _confirm(BuildContext context, WidgetRef ref, int height) async {
    if (!args.draft.matchesNetwork(ref.read(rpcEndpointProvider).networkName)) {
      throw StateError(kVaultAccountNetworkChanged);
    }
    final setup = CustomiseAccountArgs(
      setupArgs: SetPasswordScreenArgs.importVault(
        draft: args.draft,
        birthdayHeight: height,
      ),
    );
    if (kAppFormFactor == AppFormFactor.mobile) {
      context.pushOnboarding('/onboarding/customise-account', extra: setup);
    } else {
      context.go(desktopImportLocation(context, setup.routePath), extra: setup);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final loadMetadata = ref.watch(vaultBirthdayMetadataEnabledProvider);
    if (kAppFormFactor == AppFormFactor.mobile) {
      return MobileImportBirthdayScreen(
        // A new scan/back payload starts from a fresh entry.
        key: ObjectKey(args),
        loadChainMetadata: loadMetadata,
        restoreConfirmedHeight: true,
        args: ImportBirthdayArgs(
          mnemonic: '',
          initialBirthdayHeight: args.initialBirthdayHeight,
        ),
        position: MobileOnboardingProgressScope.of(
          context,
        ).at(OnboardingFlow.vault, OnboardingStage.birthday),
        onHeightConfirmed: (height) => _confirm(context, ref, height),
      );
    }
    return WalletBirthdayScreen(
      key: ObjectKey(args),
      keyPrefix: 'vault_birthday',
      vaultAccount: true,
      initialBirthdayHeight: args.initialBirthdayHeight,
      backTarget: OnboardingBackTarget.route(
        label: context.l10n.settingsSectionAccount,
        routePath: desktopImportLocation(context, '/onboarding/vault/account'),
        routeExtra: args,
      ),
      onHeightConfirmed: (height) => _confirm(context, ref, height),
    );
  }
}
