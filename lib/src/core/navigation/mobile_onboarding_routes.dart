import 'package:flutter/widgets.dart' show BuildContext, Widget;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../providers/app_security_provider.dart';
import '../../features/payment_links/providers/gift_claim_flow_provider.dart';
import '../../features/payment_links/screens/gift_claim_screen.dart';
import '../../features/payment_links/screens/gift_passcode_screen.dart';

import '../../features/onboarding/mobile/mobile_biometrics_screen.dart';
import '../../features/onboarding/mobile/mobile_customise_account_screen.dart';
import '../../features/onboarding/mobile/mobile_create_steps.dart';
import '../../features/onboarding/mobile/mobile_import_birthday_screen.dart';
import '../../features/onboarding/mobile/mobile_import_manual_screen.dart';
import '../../features/onboarding/mobile/mobile_import_review_screen.dart';
import '../../features/onboarding/mobile/mobile_import_screens.dart';
import '../../features/onboarding/mobile/mobile_keystone_screens.dart';
import '../../features/onboarding/mobile/mobile_ledger_birthday_screen.dart';
import '../../features/onboarding/mobile/mobile_ledger_connect_screen.dart';
import '../../features/onboarding/mobile/mobile_method_selection_screen.dart';
import '../../features/onboarding/mobile/mobile_hardware_selection_screen.dart';
import '../../features/onboarding/mobile/mobile_passcode_screen.dart';
import '../../features/onboarding/mobile/mobile_secret_passphrase_screen.dart';
import '../../features/onboarding/mobile/mobile_welcome_screen.dart';
import '../../features/onboarding/mobile/mobile_onboarding_progress_scope.dart';
import '../../features/onboarding/mobile/mobile_wallet_link_screens.dart';
import '../../features/onboarding/ledger/ledger_setup_args.dart';
import '../../features/onboarding/shared/onboarding_flow_args.dart';
import '../../features/onboarding/vault/vault_account_scan_screen.dart';
import '../../features/onboarding/vault/vault_intro_screen.dart';
import '../../features/onboarding/vault/vault_onboarding_flow.dart';
import '../../features/onboarding/vault/vault_account_confirmation_screen.dart';
import '../../features/onboarding/vault/vault_wallet_birthday_screen.dart';
import 'mobile_page.dart';

/// Mobile onboarding tree: single-pane screens pushed as [MobilePage]s
/// (instant entry, animated exit, edge-swipe back) under the same route paths
/// as desktop onboarding, so the shared auth guard and `bootstrap.initialLocation`
/// keep working unchanged. Steps switch at once, without the fade and zoom, so a
/// flow reads as one screen moving through its steps.
///
/// Mobile-only additions: `/onboarding/set-passcode` (the passcode is
/// the wallet password on mobile) and `/onboarding/biometrics`.
List<RouteBase> mobileOnboardingRoutes() => [
  GoRoute(
    path: '/gift',
    pageBuilder: (_, state) => _mobileOnboardingPage(
      state,
      child: GiftClaimScreen(
        addingAccount: state.uri.queryParameters['addAccount'] == 'true',
      ),
    ),
  ),
  GoRoute(
    path: '/gift/passcode',
    redirect: (context, _) =>
        ProviderScope.containerOf(
              context,
            ).read(giftClaimFlowProvider)?.setupPersona ==
            null
        ? '/gift'
        : null,
    pageBuilder: (_, state) =>
        _mobileOnboardingPage(state, child: const GiftPasscodeScreen()),
  ),
  GoRoute(
    path: '/welcome',
    pageBuilder: (context, state) =>
        _mobileOnboardingPage(state, child: const MobileWelcomeScreen()),
  ),
  GoRoute(
    path: '/add-account',
    pageBuilder: (context, state) => _mobileOnboardingPage(
      state,
      child: const MobileWelcomeScreen(showBackButton: true),
    ),
  ),
  GoRoute(
    path: '/onboarding/method',
    pageBuilder: (context, state) => _mobileOnboardingPage(
      state,
      child: const MobileMethodSelectionScreen(),
    ),
  ),
  GoRoute(
    path: '/onboarding/hardware',
    pageBuilder: (context, state) => _mobileOnboardingPage(
      state,
      child: const MobileHardwareSelectionScreen(),
    ),
  ),
  GoRoute(
    path: '/onboarding/intro',
    pageBuilder: (context, state) => _mobileOnboardingPage(
      state,
      child: const MobileOnboardingIntroScreen(),
    ),
  ),
  GoRoute(
    path: '/onboarding/address-types',
    pageBuilder: (context, state) =>
        _mobileOnboardingPage(state, child: const MobileAddressTypesScreen()),
  ),
  GoRoute(
    path: '/onboarding/things-to-know',
    pageBuilder: (context, state) =>
        _mobileOnboardingPage(state, child: const MobileThingsToKnowScreen()),
  ),
  GoRoute(
    path: '/onboarding/secret-passphrase',
    pageBuilder: (context, state) {
      final args =
          mobileOnboardingPayload(state.extra) is CreateSecretPassphraseArgs
          ? mobileOnboardingPayload(state.extra) as CreateSecretPassphraseArgs
          : null;
      return _mobileOnboardingPage(
        state,
        child: MobileSecretPassphraseScreen(args: args),
      );
    },
  ),
  GoRoute(
    path: '/onboarding/set-passcode',
    redirect: (context, state) =>
        mobileOnboardingPayload(state.extra) is SetPasswordScreenArgs &&
            ((mobileOnboardingPayload(state.extra) as SetPasswordScreenArgs)
                        .flow ==
                    SetPasswordFlow.importWalletLink ||
                (mobileOnboardingPayload(state.extra) as SetPasswordScreenArgs)
                        .persona !=
                    null) &&
            ((mobileOnboardingPayload(state.extra) as SetPasswordScreenArgs)
                        .flow !=
                    SetPasswordFlow.importVault ||
                hasCurrentVaultAccountDraft(
                  context,
                  mobileOnboardingPayload(state.extra),
                ))
        ? null
        : vaultPairingRecoveryLocation(
            context,
            mobileOnboardingPayload(state.extra),
            '/welcome',
            scanLocation: '/onboarding/vault/scan',
          ),
    pageBuilder: (context, state) => _mobileOnboardingPage(
      state,
      child: guardVaultPairing(
        mobileOnboardingPayload(state.extra),
        MobilePasscodeScreen(
          args: mobileOnboardingPayload(state.extra) as SetPasswordScreenArgs,
        ),
      ),
    ),
  ),
  GoRoute(
    path: '/onboarding/customise-account',
    redirect: (context, state) {
      final args = mobileOnboardingPayload(state.extra);
      return args is CustomiseAccountArgs &&
              args.flow != SetPasswordFlow.importWalletLink &&
              args.flow != SetPasswordFlow.create &&
              (args.flow != SetPasswordFlow.importVault ||
                  hasCurrentVaultAccountDraft(context, args))
          ? null
          : vaultPairingRecoveryLocation(
              context,
              mobileOnboardingPayload(state.extra),
              '/welcome',
              scanLocation: '/onboarding/vault/scan',
            );
    },
    pageBuilder: (context, state) => _mobileOnboardingPage(
      state,
      child: guardVaultPairing(
        mobileOnboardingPayload(state.extra),
        MobileCustomiseAccountScreen(
          args: mobileOnboardingPayload(state.extra) as CustomiseAccountArgs,
        ),
      ),
    ),
  ),
  GoRoute(
    path: '/onboarding/biometrics',
    pageBuilder: (context, state) =>
        _mobileOnboardingPage(state, child: const MobileBiometricsScreen()),
  ),
  GoRoute(
    path: '/import',
    pageBuilder: (context, state) =>
        _mobileOnboardingPage(state, child: const MobileImportScreen()),
  ),
  GoRoute(
    path: '/import/manual',
    pageBuilder: (context, state) =>
        _mobileOnboardingPage(state, child: const MobileImportManualScreen()),
  ),
  GoRoute(
    path: '/import/review',
    redirect: (_, state) =>
        mobileOnboardingPayload(state.extra) is ImportSecretPassphraseArgs
        ? null
        : '/import',
    pageBuilder: (context, state) => _mobileOnboardingPage(
      state,
      child: MobileImportReviewScreen(
        args:
            mobileOnboardingPayload(state.extra) as ImportSecretPassphraseArgs,
      ),
    ),
  ),
  GoRoute(
    path: '/import/birthday',
    redirect: (_, state) =>
        mobileOnboardingPayload(state.extra) is ImportBirthdayArgs
        ? null
        : '/import',
    pageBuilder: (context, state) => _mobileOnboardingPage(
      state,
      child: MobileImportBirthdayScreen(
        args: mobileOnboardingPayload(state.extra) as ImportBirthdayArgs,
      ),
    ),
  ),
  GoRoute(
    path: '/onboarding/link-desktop',
    pageBuilder: (context, state) => _mobileOnboardingPage(
      state,
      child: const MobileWalletLinkIntroScreen(),
    ),
  ),
  GoRoute(
    path: '/onboarding/link-desktop/scan',
    pageBuilder: (context, state) =>
        _mobileOnboardingPage(state, child: const MobileWalletLinkScanScreen()),
  ),
  GoRoute(
    path: '/onboarding/link-desktop/accounts',
    pageBuilder: (context, state) => _mobileOnboardingPage(
      state,
      child: const MobileWalletLinkSelectAccountsScreen(),
    ),
  ),
  GoRoute(
    path: '/onboarding/link-desktop/contacts',
    pageBuilder: (context, state) => _mobileOnboardingPage(
      state,
      child: const MobileWalletLinkSelectContactsScreen(),
    ),
  ),
  GoRoute(
    path: '/onboarding/vault/intro',
    pageBuilder: (_, state) =>
        _mobileOnboardingPage(state, child: const VaultIntroScreen()),
  ),
  GoRoute(
    path: '/onboarding/vault/scan',
    pageBuilder: (_, state) =>
        _mobileOnboardingPage(state, child: const VaultAccountScanScreen()),
  ),
  GoRoute(
    path: '/onboarding/vault/account',
    redirect: (context, state) =>
        mobileOnboardingPayload(state.extra) is VaultBirthdayArgs &&
            hasCurrentVaultAccountDraft(
              context,
              mobileOnboardingPayload(state.extra),
            )
        ? null
        : vaultPairingRecoveryLocation(
            context,
            mobileOnboardingPayload(state.extra),
            '/onboarding/vault/scan',
          ),
    pageBuilder: (_, state) => _mobileOnboardingPage(
      state,
      child: guardVaultPairing(
        mobileOnboardingPayload(state.extra),
        VaultAccountConfirmationScreen(
          args: mobileOnboardingPayload(state.extra) as VaultBirthdayArgs,
        ),
      ),
    ),
  ),
  GoRoute(
    path: '/onboarding/vault/birthday',
    redirect: (context, state) =>
        mobileOnboardingPayload(state.extra) is VaultBirthdayArgs &&
            hasCurrentVaultAccountDraft(
              context,
              mobileOnboardingPayload(state.extra),
            )
        ? null
        : vaultPairingRecoveryLocation(
            context,
            mobileOnboardingPayload(state.extra),
            '/onboarding/vault/scan',
          ),
    pageBuilder: (_, state) => _mobileOnboardingPage(
      state,
      child: guardVaultPairing(
        mobileOnboardingPayload(state.extra),
        VaultWalletBirthdayScreen(
          args: mobileOnboardingPayload(state.extra) as VaultBirthdayArgs,
        ),
      ),
    ),
  ),
  // Keystone onboarding — same route paths as the desktop flow so the
  // shared redirect guard and deep links treat them identically.
  GoRoute(
    path: '/onboarding/keystone',
    pageBuilder: (context, state) =>
        _mobileOnboardingPage(state, child: const MobileKeystoneIntroScreen()),
  ),
  GoRoute(
    path: '/onboarding/keystone/scan',
    pageBuilder: (context, state) =>
        _mobileOnboardingPage(state, child: const MobileKeystoneScanScreen()),
  ),
  GoRoute(
    path: '/onboarding/keystone/select-account',
    pageBuilder: (context, state) => _mobileOnboardingPage(
      state,
      child: const MobileKeystoneSelectAccountScreen(),
    ),
  ),
  GoRoute(
    path: '/onboarding/keystone/birthday',
    pageBuilder: (context, state) => _mobileOnboardingPage(
      state,
      child: const MobileKeystoneBirthdayScreen(),
    ),
  ),
  GoRoute(
    path: '/onboarding/ledger',
    redirect: (context, _) => _mobileLedgerRedirect(context),
    pageBuilder: (context, state) =>
        _mobileOnboardingPage(state, child: const MobileLedgerConnectScreen()),
  ),
  GoRoute(
    path: '/onboarding/ledger/birthday',
    redirect: (context, state) async =>
        await _mobileLedgerRedirect(context) ??
        (mobileOnboardingPayload(state.extra) is LedgerBirthdayArgs
            ? null
            : '/onboarding/ledger'),
    pageBuilder: (context, state) => _mobileOnboardingPage(
      state,
      child: MobileLedgerBirthdayScreen(
        args: mobileOnboardingPayload(state.extra) as LedgerBirthdayArgs,
      ),
    ),
  ),
  GoRoute(
    path: '/onboarding/ledger/customise-account',
    redirect: (context, state) async =>
        await _mobileLedgerRedirect(context) ??
        (mobileOnboardingPayload(state.extra) is LedgerCustomiseAccountArgs
            ? null
            : '/onboarding/ledger'),
    pageBuilder: (context, state) => _mobileOnboardingPage(
      state,
      child: MobileLedgerCustomiseAccountScreen(
        args:
            mobileOnboardingPayload(state.extra) as LedgerCustomiseAccountArgs,
      ),
    ),
  ),
  // Legacy keystone aliases land on the mobile flow entry.
  GoRoute(path: '/import-keystone', redirect: (_, _) => '/onboarding/keystone'),
  GoRoute(
    path: '/import-keystone/set-password',
    redirect: (_, _) => '/onboarding/keystone',
  ),
];

// Fresh wallets may export a Ledger account before configuring a passcode.
// The account mutation separately requires a prepared setup or unlocked wallet.
Future<String?> _mobileLedgerRedirect(BuildContext context) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final security = container.read(appSecurityProvider);
  return security.requiresUnlock ? '/unlock' : null;
}

MobilePage<void> _mobileOnboardingPage(
  GoRouterState state, {
  required Widget child,
}) {
  final extra = state.extra;
  return MobilePage<void>(
    key: state.pageKey,
    transition: MobilePageTransition.onboarding,
    child: MobileOnboardingProgressFrame(
      setupMode: extra is MobileOnboardingRouteArgs ? extra.setupMode : null,
      child: child,
    ),
  );
}
