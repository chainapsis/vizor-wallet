import '../figma_compare/figma_compare_viewport.dart';
import '../src/features/quantum_safe/screens/post_quantum_vault_views.dart';
import 'package:zcash_wallet/src/providers/post_quantum_activation_provider.dart';
import '../src/core/storage/wallet_balance_cache.dart';
import '../src/features/quantum_safe/screens/quantum_vault_flow.dart';
import '../src/features/quantum_safe/quantum_safe_move_in.dart';
import '../src/features/quantum_safe/screens/quantum_safe_storage_screens.dart';
import '../src/features/quantum_safe/screens/quantum_vault_screens.dart';
import '../src/features/quantum_safe/screens/post_quantum_amount_view.dart';
import '../src/features/quantum_safe/screens/vault_private_queries_notice.dart';
import '../src/features/send/screens/mobile/mobile_send_status_screen.dart';
import '../src/core/formatting/address_display.dart' show truncatedAddress;
import '../src/core/navigation/external_action_guard_provider.dart';
import '../src/core/layout/mobile/mobile_adaptive_frame.dart';
import '../src/core/layout/mobile/mobile_navigation_scope.dart';
import '../src/services/native_mobile_navigation_geometry.dart';
import '../src/providers/sync_display_progress_provider.dart';
import '../src/core/navigation/mobile_shield_page.dart';
import '../figma_compare/ledger_shield_capture.dart';
import '../figma_compare/keystone_shield_capture.dart';
import '../src/features/home/widgets/mobile/shield/mobile_shield_backdrop.dart';
import '../src/features/settings/widgets/viewing_key_content.dart';
import '../src/rust/api/wallet.dart' show AccountViewingKeys;
import '../src/features/onboarding/import/desktop_import_method_selection_screen.dart';
import '../src/features/onboarding/import/desktop_hardware_selection_screen.dart';
import '../src/providers/enhance_pir_provider.dart';
// ignore_for_file: depend_on_referenced_packages
// widgetbook is dev-only; see `widgetbook.dart` for the boundary.

import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart' show ThemeMode, MaterialApp, Material;
import 'package:flutter/widgets.dart';
import '../src/features/voting/screens/voting_polls_screen.dart';
import '../src/providers/voting/voting_home_entry_provider.dart';
import '../src/features/payment_links/models/vizor_payment_link.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    as frb;
import 'package:go_router/go_router.dart';
import '../src/features/onboarding/mobile/mobile_onboarding_progress.dart';
import '../src/features/onboarding/mobile/mobile_onboarding_progress_scope.dart';

import '../src/app_bootstrap.dart';
import '../src/features/activity/screens/activity_transaction_status_screen.dart';
import '../src/features/activity/screens/mobile/mobile_transaction_status_screen.dart';
import '../src/features/address_book/providers/address_book_provider.dart';
import '../src/features/send/models/send_prefill_args.dart';
import '../src/features/send/screens/send_screen.dart';
import '../src/features/send/widgets/send_recipient_resolver.dart';
import '../src/features/payment_links/services/payment_link_received_store.dart';
import '../src/features/payment_links/services/payment_link_recovery_reconciler.dart';
import '../src/core/config/rpc_endpoint_config.dart';
import '../src/core/config/swap_feature_config.dart';
import '../src/core/config/zcash_explorer.dart';
import '../src/core/navigation/mobile_routes.dart';
import '../src/core/layout/app_layout.dart';
import '../src/features/activity/activity_eta_provider.dart';
import '../src/features/swap/providers/swap_activity_store.dart';
import '../src/features/activity/screens/activity_screen.dart';
import '../src/core/layout/mobile/app_mobile_sheet.dart';
import '../src/core/layout/mobile/app_mobile_shell.dart';
import '../src/core/layout/mobile/app_mobile_tab_bar.dart';
import '../src/core/privacy/sensitive_privacy_overlay.dart';
import '../src/core/security/software_wallet_secret.dart';
import '../src/core/profile_pictures.dart';
import '../src/core/l10n/app_language.dart';
import '../src/core/l10n/l10n.dart';
import '../src/core/theme/app_theme.dart';
import 'keystone_use_cases.dart' show keystonePreviewUrParts;
import 'voting_use_cases.dart' show buildVotingPollsPreviewScope;
import '../src/features/keystone/widgets/keystone_pczt_qr_stage.dart';
import '../src/core/widgets/app_icon.dart';
import '../src/core/zcash/spendable_wait.dart';
import '../src/core/widgets/app_button.dart';
import '../src/features/accounts/screens/accounts_screen.dart';
import '../src/features/about/screens/about_screen.dart';
import '../src/features/accounts/screens/mobile/mobile_accounts_screen.dart';
import '../src/features/accounts/screens/mobile/mobile_account_removal_passcode_screen.dart';
import '../src/features/accounts/widgets/mobile/mobile_accounts_sheet.dart';
import '../src/features/activity/swap_activity_row_items_provider.dart';
import '../src/features/activity/swap_activity_row_mapper.dart';
import '../src/features/swap/models/swap_models.dart';
import '../src/features/activity/gift_card_activity_index.dart';
import '../src/features/activity/screens/mobile/mobile_activity_screen.dart';
import '../src/features/home/screens/home_screen.dart';
import '../src/features/home/screens/mobile/mobile_home_screen.dart';
import '../src/features/home/services/transparent_shielding_service.dart';
import '../src/features/migration/providers/ironwood_migration_announcement_provider.dart';
import '../src/features/migration/providers/optional_orchard_migration_provider.dart';
import '../src/features/migration/providers/ironwood_migration_coordinator_provider.dart';
import '../src/features/migration/screens/ironwood_migration_flow_screen.dart';
import '../src/features/migration/screens/mobile/mobile_ironwood_migration_flow_screen.dart';
import '../src/features/migration/widgets/ironwood_migration_privacy_lock_host.dart';
import '../src/features/migration/widgets/mobile/mobile_ironwood_keystone_signing_view.dart';
import '../src/features/onboarding/lost_password_screen.dart';
import '../src/features/onboarding/import/import_secret_passphrase_screen.dart';
import '../src/features/onboarding/import/import_split_view.dart';
import '../src/features/onboarding/mobile/forgot_passcode_sheet.dart';
import '../src/features/onboarding/mobile/mobile_biometrics_screen.dart';
import '../src/features/onboarding/mobile/mobile_customise_account_screen.dart';
import '../src/features/onboarding/mobile/mobile_import_manual_screen.dart';
import '../src/features/onboarding/mobile/mobile_import_review_screen.dart';
import '../src/features/onboarding/mobile/mobile_import_screens.dart';
import '../src/features/onboarding/mobile/mobile_gift_education_screen.dart';
import '../src/features/onboarding/mobile/mobile_passcode_screen.dart';
import '../src/features/onboarding/mobile/mobile_secret_passphrase_screen.dart';
import '../src/features/onboarding/mobile/mobile_unlock_screen.dart';
import '../src/features/onboarding/create/customise_account_screen.dart';
import '../src/features/onboarding/create/desktop_gift_education_screen.dart';
import '../src/features/onboarding/shared/onboarding_flow_args.dart';
import '../src/features/settings/screens/settings_change_password_screen.dart';
import '../src/features/settings/screens/settings_endpoint_screen.dart';
import '../src/features/settings/screens/wallet_pir_endpoint_screen.dart';
import '../src/providers/wallet_pir_server_provider.dart';
import 'pir_endpoint_preview.dart';
import '../src/features/settings/screens/settings_explorer_screen.dart';
import '../src/features/settings/screens/settings_screen.dart';
import '../src/features/settings/screens/settings_seed_phrase_screen.dart';
import '../src/features/settings/screens/settings_uninstall_screen.dart';
import '../src/features/settings/screens/settings_viewing_key_screen.dart';
import '../src/features/wallet_link/models/wallet_link_models.dart';
import '../src/features/wallet_link/screens/wallet_link_desktop_screen.dart';
import '../src/features/onboarding/unlock_screen.dart';
import '../src/features/onboarding/welcome.dart';
import '../src/features/settings/screens/mobile/mobile_explorer_screen.dart';
import '../src/features/settings/screens/mobile/mobile_seed_phrase_screen.dart';
import '../src/features/settings/screens/mobile/mobile_settings_screen.dart';
import '../src/features/settings/screens/mobile/mobile_viewing_key_screen.dart';
import '../src/providers/account_provider.dart';
import '../src/providers/app_security_provider.dart';
import '../src/providers/hide_balance_on_unlock_provider.dart';
import '../src/providers/biometric_unlock_provider.dart';
import '../src/providers/network_privacy_provider.dart';
import '../src/providers/privacy_mode_provider.dart';
import '../src/providers/receive_address_provider.dart';
import '../src/features/quantum_safe/quantum_safe_hardware.dart';
import '../src/providers/quantum_safe_discovery_provider.dart'
    show HardwareKeyPolicy, KeystoneBonsaiKeysNeeded;
import '../src/providers/sync_failure.dart';
import '../src/providers/spendable_wait_provider.dart';
import '../src/providers/sync_provider.dart';
import '../src/providers/zec_price_change_provider.dart';
import '../src/features/quantum_safe/post_quantum_native.dart' as rust_sync;
import '../src/services/biometric_unlock.dart';
import '../src/providers/pending_activity_evidence_provider.dart';

const _previewMnemonic =
    'abandon ability able about above absent absorb abstract absurd abuse '
    'access accident account accuse achieve acid acoustic acquire across act '
    'action actor actress actual';

const _previewLongWordMnemonic =
    'business question physical security language purchase abstract accident '
    'distance elephant hospital umbrella';

final _previewImportWordList = _previewMnemonic.split(' ');

bool _previewMnemonicValidator(String mnemonic) => mnemonic.isNotEmpty;

/// Placeholder string only — long enough to exercise the viewing-key card's
/// wrapping, but not a real bech32-encoded UFVK.
const _previewUfvk =
    'uview1qthqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq'
    'qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq'
    'qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq'
    'qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq'
    'qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq'
    'qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq'
    'qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq'
    'previewonly';

const _previewUivk =
    'uivk1qthqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq'
    'qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq'
    'qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq'
    'qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq'
    'previewonly';

const _previewImportReviewMnemonic =
    'caution dream solar agent witness logic hurdle focus benefit rough index '
    'genuine puzzle sudden modify active effort merit fossil carbon drift '
    'narrow across raise';

const _previewInvalidImportMnemonic =
    'abandon ability able about above absent absorb abstract cin';
const _previewImportReviewMnemonic15 =
    'caution dream solar agent witness logic hurdle focus benefit rough index '
    'genuine puzzle sudden modify';
const _previewImportReviewMnemonic12 =
    'caution dream solar agent witness logic hurdle focus benefit rough index '
    'genuine';
const _previewImportReviewMnemonic18 =
    'caution dream solar agent witness logic hurdle focus benefit rough index '
    'genuine puzzle sudden modify active effort merit';
const _previewErrorToastDuration = Duration(hours: 1);

const _previewManualAcceptedWords = [
  'abandon',
  'ability',
  'able',
  'about',
  'above',
  'absent',
  'absorb',
  'abstract',
  'absurd',
  'abuse',
  'access',
];

const _previewManualWordList = [..._previewManualAcceptedWords, 'age', 'agent'];

/// Welcome screen in its large-layout form. Wrapped in a `ProviderScope`
/// with `appLayoutProvider` overridden to a no-op so the dev window does
/// not get reshaped by the screen's on-mount `setMode(large)` call, and
/// in a minimal `GoRouter` so the in-screen `context.go(...)` calls
/// resolve instead of throwing if a reviewer taps a button during the
/// preview.
Widget buildWelcomeLargeUseCase(
  BuildContext context, {
  bool showBackButton = false,
  bool animateBackground = true,
}) {
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
      appLayoutProvider.overrideWith(_NoOpLayoutNotifier.new),
      networkPrivacyProvider.overrideWith(
        () => _PreviewNetworkPrivacyNotifier(const NetworkPrivacyState.off()),
      ),
    ],
    child: _WelcomeHarness(
      showBackButton: showBackButton,
      animateBackground: animateBackground,
    ),
  );
}

Widget buildDesktopAddAccountWelcomeUseCase(BuildContext context) =>
    buildWelcomeLargeUseCase(context, showBackButton: true);

Widget buildWelcomeNetworkSettingsUseCase(BuildContext context) {
  return _buildWelcomeNetworkSettingsUseCase(const NetworkPrivacyState.off());
}

Widget buildWelcomeNetworkSettingsTorConnectingUseCase(BuildContext context) {
  return _buildWelcomeNetworkSettingsUseCase(
    const NetworkPrivacyState(
      torEnabled: true,
      status: NetworkPrivacyConnectionStatus.connecting,
    ),
  );
}

Widget buildWelcomeNetworkSettingsTorConnectedUseCase(BuildContext context) {
  return _buildWelcomeNetworkSettingsUseCase(
    const NetworkPrivacyState(
      torEnabled: true,
      status: NetworkPrivacyConnectionStatus.connected,
    ),
  );
}

Widget _buildWelcomeNetworkSettingsUseCase(
  NetworkPrivacyState networkPrivacyState, {
  bool recoveryChanging = false,
  bool recoveryEnabled = false,
}) {
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
      appLayoutProvider.overrideWith(_NoOpLayoutNotifier.new),
      enhancePirAvailableProvider.overrideWithValue(true),
      enhancePirProvider.overrideWith(
        () => _PreviewWelcomePrivacy(recoveryEnabled),
      ),
      if (recoveryChanging)
        enhancePirTransitionProvider.overrideWith(
          _PreviewEnhancePirChanging.new,
        ),
      networkPrivacyProvider.overrideWith(
        () => _PreviewNetworkPrivacyNotifier(networkPrivacyState),
      ),
    ],
    child: const _WelcomeHarness(showNetworkSettingsInitially: true),
  );
}

Widget buildCustomiseAccountUseCase(BuildContext context) {
  return ProviderScope(
    overrides: [
      accountProvider.overrideWith(
        () => _PreviewAccountNotifier(const AccountState()),
      ),
    ],
    child: const _CustomiseAccountHarness(),
  );
}

Widget buildImportCustomiseAccountUseCase(BuildContext context) {
  return ColoredBox(
    color: context.colors.macosUtility.window,
    child: ProviderScope(
      overrides: [
        accountProvider.overrideWith(
          () => _PreviewAccountNotifier(const AccountState()),
        ),
      ],
      child: ImportOnboardingShell(
        activeStep: ImportOnboardingStep.customiseAccount,
        showPasswordStep: true,
        child: CustomiseAccountScreen(
          args: const CustomiseAccountArgs(
            setupArgs: SetPasswordScreenArgs.importWallet(
              mnemonic: _previewMnemonic,
              birthdayHeight: 2500000,
            ),
          ),
          random: Random(1234),
          continueToSecurity: true,
          onFinish: (_, _) async {},
        ),
      ),
    ),
  );
}

Widget buildUnlockLoginUseCase(BuildContext context) {
  return ProviderScope(
    overrides: [appLayoutProvider.overrideWith(_NoOpLayoutNotifier.new)],
    child: _UnlockHarness(),
  );
}

Widget buildIronwoodMigrationPrivacyLockUseCase(BuildContext context) {
  return const ProviderScope(child: IronwoodMigrationVirtualUnlockScreen());
}

Widget buildLostPasswordCountdownUseCase(BuildContext context) {
  return ProviderScope(
    overrides: [appLayoutProvider.overrideWith(_NoOpLayoutNotifier.new)],
    child: IgnorePointer(
      child: LostPasswordScreen(
        initialCountdownSeconds: 3,
        countdownEnabled: false,
        onBack: () {},
        onReset: () async {},
      ),
    ),
  );
}

Widget buildLostPasswordEnabledUseCase(BuildContext context) {
  return ProviderScope(
    overrides: [appLayoutProvider.overrideWith(_NoOpLayoutNotifier.new)],
    child: IgnorePointer(
      child: LostPasswordScreen(
        initialCountdownSeconds: 0,
        countdownEnabled: false,
        onBack: () {},
        onReset: () async {},
      ),
    ),
  );
}

Widget buildMobileUnlockPasscodeUseCase(BuildContext context) {
  return _buildMobileUnlockUseCase(BiometricUnlockState.initial);
}

Widget buildMobileUnlockFaceIdUseCase(BuildContext context) {
  return _buildMobileUnlockUseCase(
    const BiometricUnlockState(
      availability: BiometricAvailability(
        supported: true,
        enrolled: true,
        kind: BiometricKind.face,
      ),
      enabled: true,
    ),
  );
}

Widget buildMobileUnlockFaceIdOptInUseCase(BuildContext context) =>
    _buildMobileUnlockOptInUseCase(BiometricKind.face);

Widget buildMobileUnlockTouchIdOptInUseCase(BuildContext context) =>
    _buildMobileUnlockOptInUseCase(BiometricKind.touchId);

Widget buildMobileUnlockFingerprintOptInUseCase(BuildContext context) =>
    _buildMobileUnlockOptInUseCase(BiometricKind.fingerprint);

Widget _buildMobileUnlockOptInUseCase(BiometricKind kind) {
  return _buildMobileUnlockUseCase(
    BiometricUnlockState(
      availability: BiometricAvailability(
        supported: true,
        enrolled: true,
        kind: kind,
      ),
      enabled: false,
    ),
    constrainToDesignSize: false,
  );
}

Widget buildMobileUnlockBiometricBackdropUseCase(BuildContext context) {
  return const _MobilePreviewFrame(child: MobileBiometricSignInView());
}

Widget buildMobileUnlockFingerprintUseCase(BuildContext context) {
  return _buildMobileUnlockUseCase(
    const BiometricUnlockState(
      availability: BiometricAvailability(
        supported: true,
        enrolled: true,
        kind: BiometricKind.fingerprint,
      ),
      enabled: true,
    ),
  );
}

Widget buildMobileUnlockTouchIdUseCase(BuildContext context) {
  return _buildMobileUnlockUseCase(
    const BiometricUnlockState(
      availability: BiometricAvailability(
        supported: true,
        enrolled: true,
        kind: BiometricKind.touchId,
      ),
      enabled: true,
    ),
  );
}

Widget buildMobileCreatePasscodeUseCase(BuildContext context) {
  return _MobilePreviewFrame(
    child: IgnorePointer(
      child: MobilePasscodeScreen(
        args: SetPasswordScreenArgs.create(mnemonic: _previewMnemonic),
      ),
    ),
  );
}

Widget buildMobileCustomiseAccountUseCase(BuildContext context) {
  return _MobilePreviewFrame(
    child: MobileCustomiseAccountScreen(
      args: const CustomiseAccountArgs(
        setupArgs: SetPasswordScreenArgs.importWallet(
          mnemonic: _previewMnemonic,
          birthdayHeight: 2500000,
        ),
      ),
      random: Random(1234),
      onFinish: (_, _) async {},
    ),
  );
}

Widget buildImportSecretPassphraseUseCase(BuildContext context) {
  return ColoredBox(
    color: context.colors.background.window,
    child: ProviderScope(
      overrides: [
        appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
      ],
      child: ImportOnboardingShell(
        activeStep: ImportOnboardingStep.secretPassphrase,
        showPasswordStep: false,
        child: ImportSecretPassphraseScreen(
          wordListOverride: _previewImportWordList,
          mnemonicValidatorOverride: _previewMnemonicValidator,
          useEnvironmentPrivacySignals: false,
        ),
      ),
    ),
  );
}

Widget buildImportSecretPassphrasePopulatedUseCase(BuildContext context) {
  return ColoredBox(
    color: context.colors.background.window,
    child: ProviderScope(
      overrides: [
        appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
      ],
      child: ImportOnboardingShell(
        activeStep: ImportOnboardingStep.secretPassphrase,
        showPasswordStep: false,
        child: ImportSecretPassphraseScreen(
          args: const ImportSecretPassphraseArgs(
            mnemonic: _previewMnemonic,
            bip39Passphrase: 'My BIP39 passphrase',
          ),
          wordListOverride: _previewImportWordList,
          mnemonicValidatorOverride: _previewMnemonicValidator,
          useEnvironmentPrivacySignals: false,
        ),
      ),
    ),
  );
}

Widget buildImportSecretPassphraseInvalidWordUseCase(BuildContext context) {
  return ColoredBox(
    color: context.colors.background.window,
    child: ProviderScope(
      overrides: [
        appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
      ],
      child: ImportOnboardingShell(
        activeStep: ImportOnboardingStep.secretPassphrase,
        showPasswordStep: false,
        child: ImportSecretPassphraseScreen(
          args: const ImportSecretPassphraseArgs(
            mnemonic: _previewInvalidImportMnemonic,
          ),
          wordListOverride: _previewImportWordList,
          mnemonicValidatorOverride: _previewMnemonicValidator,
          useEnvironmentPrivacySignals: false,
        ),
      ),
    ),
  );
}

Widget buildImportSecretPassphraseModalUseCase(BuildContext context) {
  return ColoredBox(
    color: context.colors.background.window,
    child: ProviderScope(
      overrides: [
        appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
      ],
      child: ImportOnboardingShell(
        activeStep: ImportOnboardingStep.secretPassphrase,
        showPasswordStep: false,
        child: ImportSecretPassphraseScreen(
          args: const ImportSecretPassphraseArgs(
            mnemonic: _previewMnemonic,
            bip39Passphrase: 'My BIP39 passphrase',
          ),
          wordListOverride: _previewImportWordList,
          mnemonicValidatorOverride: _previewMnemonicValidator,
          initialBip39PassphraseModalOpen: true,
          useEnvironmentPrivacySignals: false,
        ),
      ),
    ),
  );
}

Widget buildMobileImportPasteUseCase(BuildContext context) {
  return const _MobilePreviewFrame(child: _MobileImportHarness());
}

Widget buildMobileImportPasteErrorUseCase(BuildContext context) {
  return const _MobilePreviewFrame(
    child: _MobileImportHarness(initialPasteError: "Can't read the clipboard"),
  );
}

Widget buildMobileImportManualEmptyUseCase(BuildContext context) {
  return const _MobilePreviewFrame(
    child: IgnorePointer(
      child: MobileImportManualScreen(wordListOverride: _previewManualWordList),
    ),
  );
}

Widget buildMobileImportManualTypingUseCase(BuildContext context) {
  return const _MobilePreviewFrame(
    child: IgnorePointer(
      child: MobileImportManualScreen(
        wordListOverride: _previewManualWordList,
        initialTypedWord: 'Ag',
      ),
    ),
  );
}

Widget buildMobileImportManualErrorUseCase(BuildContext context) {
  return const _MobilePreviewFrame(
    child: IgnorePointer(
      child: MobileImportManualScreen(
        wordListOverride: _previewManualWordList,
        initialTypedWord: 'Secr\$',
        initialError: 'Invalid secret passphrase word.',
      ),
    ),
  );
}

Widget buildMobileImportManualDoneUseCase(BuildContext context) {
  return const _MobilePreviewFrame(
    child: IgnorePointer(
      child: MobileImportManualScreen(
        wordListOverride: _previewManualWordList,
        initialAcceptedWords: _previewManualAcceptedWords,
        initialTypedWord: 'Age',
      ),
    ),
  );
}

Widget buildMobileImportReviewUseCase(BuildContext context) {
  return buildMobileImportReview15UseCase(context);
}

Widget buildMobileImportReview12UseCase(BuildContext context) {
  return const _MobilePreviewFrame(
    child: _MobileImportHarness(
      initialLocation: '/import/review',
      initialReviewMnemonic: _previewImportReviewMnemonic12,
    ),
  );
}

Widget buildMobileImportReview15UseCase(BuildContext context) {
  return const _MobilePreviewFrame(
    child: _MobileImportHarness(
      initialLocation: '/import/review',
      initialReviewMnemonic: _previewImportReviewMnemonic15,
    ),
  );
}

Widget buildMobileImportReview18UseCase(BuildContext context) {
  return const _MobilePreviewFrame(
    child: _MobileImportHarness(
      initialLocation: '/import/review',
      initialReviewMnemonic: _previewImportReviewMnemonic18,
    ),
  );
}

Widget buildMobileImportReview24UseCase(BuildContext context) {
  return const _MobilePreviewFrame(
    child: _MobileImportHarness(
      initialLocation: '/import/review',
      initialReviewMnemonic: _previewImportReviewMnemonic,
    ),
  );
}

Widget buildMobileSecretPassphraseRevealedUseCase(BuildContext context) {
  return const _MobilePreviewFrame(
    child: IgnorePointer(
      child: MobileSecretPassphraseScreen(
        args: CreateSecretPassphraseArgs(mnemonic: _previewMnemonic),
        screenshotStream: Stream.empty(),
      ),
    ),
  );
}

Widget buildMobileSecretPassphraseLongWordsUseCase(BuildContext context) {
  return const _MobilePreviewFrame(
    child: IgnorePointer(
      child: MobileSecretPassphraseScreen(
        args: CreateSecretPassphraseArgs(mnemonic: _previewLongWordMnemonic),
        screenshotStream: Stream.empty(),
      ),
    ),
  );
}

Widget buildMobileSecretPassphraseProtectedUseCase(BuildContext context) {
  return const _MobileSecretPassphraseProtectedPreview();
}

Widget buildMobileSettingsViewingKeyRevealUseCase(
  BuildContext context, {
  ViewingKeyType? type = ViewingKeyType.full,
  ViewingKeyFormat format = ViewingKeyFormat.qr,
}) {
  return _MobilePreviewFrame(
    child: MobileViewingKeyRevealPreview(
      viewingKeys: AccountViewingKeys(ufvk: _previewUfvk, uivk: _previewUivk),
      account: _accountsDesignState.activeAccount!,
      initialType: type,
      initialFormat: format,
      balanceText: '143.1212 ZEC', // l10n-ignore: preview amount
    ),
  );
}

Widget buildMobileSecretPassphraseScreenshotWarningUseCase(
  BuildContext context,
) {
  return _MobilePreviewFrame(
    child: Stack(
      children: [
        const IgnorePointer(
          child: MobileSecretPassphraseScreen(
            args: CreateSecretPassphraseArgs(mnemonic: _previewMnemonic),
            screenshotStream: Stream.empty(),
          ),
        ),
        Positioned.fill(
          child: ColoredBox(
            color: AppTheme.of(context).colors.background.neutralScrim,
          ),
        ),
        const Align(
          alignment: Alignment.bottomCenter,
          child: IgnorePointer(
            child: MobileModalCard(child: MobileSeedScreenshotWarningSheet()),
          ),
        ),
      ],
    ),
  );
}

Widget buildMobileFaceIdOptInUseCase(BuildContext context) {
  return _buildMobileBiometricOptInUseCase(
    const BiometricUnlockState(
      availability: BiometricAvailability(
        supported: true,
        enrolled: true,
        kind: BiometricKind.face,
      ),
      enabled: false,
    ),
  );
}

Widget buildMobileFingerprintOptInUseCase(BuildContext context) {
  return _buildMobileBiometricOptInUseCase(
    const BiometricUnlockState(
      availability: BiometricAvailability(
        supported: true,
        enrolled: true,
        kind: BiometricKind.fingerprint,
      ),
      enabled: false,
    ),
  );
}

Widget buildMobileTouchIdOptInUseCase(BuildContext context) {
  return _buildMobileBiometricOptInUseCase(
    const BiometricUnlockState(
      availability: BiometricAvailability(
        supported: true,
        enrolled: true,
        kind: BiometricKind.touchId,
      ),
      enabled: false,
    ),
  );
}

Widget buildMobileForgotPasscodeSheetUseCase(
  BuildContext context, {
  int claimsInFlight = 0,
}) {
  return _buildMobileUnlockModalUseCase(
    context,
    const ForgotPasscodeSheet(),
    claimsInFlight: claimsInFlight,
  );
}

Widget buildMobileForgotPasscodeLastWarningUseCase(BuildContext context) {
  return _buildMobileUnlockModalUseCase(
    context,
    const ForgotPasscodeLastWarningSheet(),
  );
}

Widget buildMobileSeedScreenshotWarningSheetUseCase(BuildContext context) {
  return _buildMobileModalSnapshotUseCase(
    context,
    const MobileSeedScreenshotWarningSheet(),
  );
}

Widget buildAccountsManyUseCase(BuildContext context) {
  return _buildAccountsUseCase(_accountsManyState);
}

Widget buildAccountsOtherMenuUseCase(BuildContext context) {
  return _buildAccountsUseCase(
    _accountsDesignState,
    initialOpenMenuAccountUuid: 'preview-account-3',
  );
}

Widget buildAccountsCurrentMenuUseCase(BuildContext context) {
  return _buildAccountsUseCase(
    _accountsDesignState,
    initialOpenMenuAccountUuid: 'preview-account-1',
  );
}

Widget buildAccountsEditAccountUseCase(BuildContext context) {
  return _buildAccountsUseCase(
    _accountsDesignState,
    initialModalAccountUuid: 'preview-account-2',
    initialModal: AccountsScreenInitialModal.editAccount,
  );
}

Widget buildAccountsProfilePictureUseCase(BuildContext context) {
  return _buildAccountsUseCase(
    _accountsDesignState,
    initialModalAccountUuid: 'preview-account-2',
    initialModal: AccountsScreenInitialModal.profilePicture,
  );
}

Widget buildAccountsRemoveUseCase(BuildContext context) {
  return _buildAccountsUseCase(
    _accountsDesignState,
    initialModalAccountUuid: 'preview-account-2',
    initialModal: AccountsScreenInitialModal.removeAccount,
  );
}

Widget buildSettingsMainUseCase(BuildContext context) {
  return _buildSettingsMainUseCase(const NetworkPrivacyState.off());
}

/// Real mobile settings pinned to the top of the Account group.
Widget buildMobileSettingsMainUseCase(
  BuildContext context, {
  bool interactive = false,
}) {
  return ProviderScope(
    overrides: [
      optionalOrchardMigrationProvider.overrideWith((_) async => null),
      walletPirServerProvider.overrideWith(PreviewPirServers.new),
      postQuantumActiveProvider.overrideWithValue(false),
      hideBalanceOnUnlockProvider.overrideWith(
        () => _PreviewHideBalanceOnUnlockNotifier(false),
      ),
      appBootstrapProvider.overrideWithValue(
        _accountsBootstrap(_accountsDesignState, initialLocation: '/settings'),
      ),
      accountProvider.overrideWith(
        () => _PreviewAccountNotifier(_accountsDesignState),
      ),
      networkPrivacyProvider.overrideWith(
        () => _PreviewNetworkPrivacyNotifier(const NetworkPrivacyState.off()),
      ),
      biometricUnlockProvider.overrideWith(
        () => _PreviewBiometricUnlockNotifier(BiometricUnlockState.initial),
      ),
      // Settings builds its whole list, the swap history check included.
      swapRecoveryUsesServerProvider.overrideWith((_) async => false),
    ],
    child: _MobilePreviewFrame(
      constrainToDesignSize: false,
      child: IgnorePointer(
        ignoring: !interactive,
        child: const _MobileSettingsMainPreview(),
      ),
    ),
  );
}

class _MobileSettingsMainPreview extends StatelessWidget {
  const _MobileSettingsMainPreview();

  @override
  Widget build(BuildContext context) {
    return AppMobileShell(
      body: const MobileSettingsScreen(),
      tabBar: AppMobileTabBar(
        items: _mobileHomeTabItems,
        currentIndex: 3,
        onSelect: (_) {},
      ),
    );
  }
}

Widget buildSettingsSupportVizorUseCase(BuildContext context) {
  return _buildSettingsMainUseCase(
    const NetworkPrivacyState.off(),
    initialScrollOffset: 820,
  );
}

/// Real mobile settings and tab bar, pinned to the app footer for visual review.
/// The version still comes from VIZOR_RELEASE_VERSION, just as in a release.
Widget buildMobileSettingsFooterUseCase(BuildContext context) =>
    _buildMobileSettingsFooterUseCase();
Widget _buildMobileSettingsFooterUseCase({bool recoveryChanging = false}) {
  return ProviderScope(
    overrides: [
      optionalOrchardMigrationProvider.overrideWith((_) async => null),
      hideBalanceOnUnlockProvider.overrideWith(
        () => _PreviewHideBalanceOnUnlockNotifier(false),
      ),
      if (recoveryChanging) ...[
        enhancePirProvider.overrideWith(_PreviewEnhancePirEnabled.new),
        enhancePirTransitionProvider.overrideWith(
          _PreviewEnhancePirChanging.new,
        ),
      ],
      appBootstrapProvider.overrideWithValue(
        _accountsBootstrap(_accountsDesignState, initialLocation: '/settings'),
      ),
      accountProvider.overrideWith(
        () => _PreviewAccountNotifier(_accountsDesignState),
      ),
      networkPrivacyProvider.overrideWith(
        () => _PreviewNetworkPrivacyNotifier(const NetworkPrivacyState.off()),
      ),
      biometricUnlockProvider.overrideWith(
        () => _PreviewBiometricUnlockNotifier(BiometricUnlockState.initial),
      ),
      syncProvider.overrideWith(
        () => _PreviewSyncNotifier(_accountsDesignState.activeAccountUuid),
      ),
      // Previews read no wallet, so swap recovery watches nothing.
      swapRecoveryUsesServerProvider.overrideWith((_) async => false),
    ],
    child: const _MobilePreviewFrame(
      constrainToDesignSize: false,
      child: IgnorePointer(child: _MobileSettingsFooterPreview()),
    ),
  );
}

class _MobileSettingsFooterPreview extends StatefulWidget {
  const _MobileSettingsFooterPreview();

  @override
  State<_MobileSettingsFooterPreview> createState() =>
      _MobileSettingsFooterPreviewState();
}

class _MobileSettingsFooterPreviewState
    extends State<_MobileSettingsFooterPreview> {
  final _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AppMobileShell(
      body: NotificationListener<ScrollMetricsNotification>(
        onNotification: (_) {
          // ListView refines its extent as lazy children are laid out. Follow
          // those updates so the preview settles at the actual list end.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || !_controller.hasClients) return;
            final position = _controller.position;
            if (position.pixels != position.maxScrollExtent) {
              _controller.jumpTo(position.maxScrollExtent);
            }
          });
          return false;
        },
        child: PrimaryScrollController(
          controller: _controller,
          child: const MobileSettingsScreen(),
        ),
      ),
      tabBar: AppMobileTabBar(
        items: _mobileHomeTabItems,
        currentIndex: 3,
        onSelect: (_) {},
      ),
    );
  }
}

class _MobileSettingsExplorerPreview extends StatefulWidget {
  const _MobileSettingsExplorerPreview({
    this.rowKey = 'mobile_settings_explorer_row',
  });

  final String rowKey;

  @override
  State<_MobileSettingsExplorerPreview> createState() =>
      _MobileSettingsExplorerPreviewState();
}

class _MobileSettingsExplorerPreviewState
    extends State<_MobileSettingsExplorerPreview> {
  final _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _scrollExplorerRowIntoView() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Element? found;
      void visitor(Element element) {
        if (found != null) return;
        if (element.widget.key == ValueKey(widget.rowKey)) {
          found = element;
          return;
        }
        element.visitChildren(visitor);
      }

      context.visitChildElements(visitor);
      final rowContext = found;
      if (rowContext == null) {
        if (_controller.hasClients) {
          _controller.jumpTo(_controller.position.maxScrollExtent);
        }
        return;
      }
      Scrollable.ensureVisible(
        rowContext,
        alignment: widget.rowKey == 'mobile_settings_explorer_row' ? 0.4 : 0.15,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    return AppMobileShell(
      body: NotificationListener<ScrollMetricsNotification>(
        onNotification: (_) {
          _scrollExplorerRowIntoView();
          return false;
        },
        child: PrimaryScrollController(
          controller: _controller,
          child: const MobileSettingsScreen(),
        ),
      ),
      tabBar: AppMobileTabBar(
        items: _mobileHomeTabItems,
        currentIndex: 3,
        onSelect: (_) {},
      ),
    );
  }
}

Widget buildSettingsTorConnectingUseCase(BuildContext context) {
  return _buildSettingsMainUseCase(
    const NetworkPrivacyState(
      torEnabled: true,
      status: NetworkPrivacyConnectionStatus.connecting,
    ),
  );
}

Widget buildSettingsTorConnectedUseCase(BuildContext context) {
  return _buildSettingsMainUseCase(
    const NetworkPrivacyState(
      torEnabled: true,
      status: NetworkPrivacyConnectionStatus.connected,
    ),
  );
}

Widget buildSettingsTorSwitchingToDirectUseCase(BuildContext context) {
  return _buildSettingsMainUseCase(
    const NetworkPrivacyState(
      torEnabled: true,
      status: NetworkPrivacyConnectionStatus.connecting,
      targetTorEnabled: false,
    ),
  );
}

Widget buildSettingsTorUpdatesUnavailableUseCase(BuildContext context) {
  return _buildSettingsMainUseCase(
    const NetworkPrivacyState(
      torEnabled: true,
      status: NetworkPrivacyConnectionStatus.connected,
      softwareUpdatesAvailable: false,
    ),
  );
}

Widget buildSettingsTorFailedUseCase(BuildContext context) {
  return _buildSettingsMainUseCase(
    const NetworkPrivacyState(
      torEnabled: true,
      status: NetworkPrivacyConnectionStatus.failed,
      error: 'Preview Tor bootstrap failure',
    ),
  );
}

Widget _buildSettingsMainUseCase(
  NetworkPrivacyState networkPrivacyState, {
  double initialScrollOffset = 0,
  bool recoveryChanging = false,
  bool hideOnUnlock = false,
  bool bonsai = false,
  bool openPir = false,
  SyncState? syncState,
}) {
  return ProviderScope(
    overrides: [
      optionalOrchardMigrationProvider.overrideWith((_) async => null),
      ...PreviewPirServers().overrides(enabled: openPir ? true : null),
      if (bonsai) postQuantumActiveProvider.overrideWithValue(true),
      hideBalanceOnUnlockProvider.overrideWith(
        () => _PreviewHideBalanceOnUnlockNotifier(hideOnUnlock),
      ),
      if (recoveryChanging) ...[
        enhancePirProvider.overrideWith(_PreviewEnhancePirEnabled.new),
        enhancePirTransitionProvider.overrideWith(
          _PreviewEnhancePirChanging.new,
        ),
      ],
      appBootstrapProvider.overrideWithValue(
        _accountsBootstrap(_accountsDesignState, initialLocation: '/settings'),
      ),
      accountProvider.overrideWith(
        () => _PreviewAccountNotifier(_accountsDesignState),
      ),
      syncProvider.overrideWith(
        () => _PreviewSyncNotifier(
          _accountsDesignState.activeAccountUuid,
          initialState: syncState,
        ),
      ),
      networkPrivacyProvider.overrideWith(
        () => _PreviewNetworkPrivacyNotifier(networkPrivacyState),
      ),
    ],
    child: _SettingsHarness(
      initialScrollOffset: initialScrollOffset,
      openPir: openPir,
    ),
  );
}

Widget buildDesktopPirEndpointUseCase(BuildContext context) =>
    _buildSettingsMainUseCase(const NetworkPrivacyState.off(), openPir: true);

Widget buildMobilePirEndpointUseCase(BuildContext context) => ProviderScope(
  overrides: PreviewPirServers().overrides(),
  child: const _SettingsSubScreenHarness(
    path: WalletPirEndpointScreen.path,
    screen: WalletPirEndpointScreen(),
  ),
);

Widget buildSettingsEndpointUseCase(BuildContext context) {
  return _buildSettingsSubScreenUseCase(
    '/settings/endpoint',
    const SettingsEndpointScreen(),
  );
}

Widget buildSettingsExplorerUseCase(BuildContext context) {
  return _buildSettingsSubScreenUseCase(
    '/settings/explorer',
    const SettingsExplorerScreen(),
  );
}

Widget buildSettingsExplorerCustomUseCase(BuildContext context) {
  return _buildSettingsSubScreenUseCase(
    '/settings/explorer',
    const SettingsExplorerScreen(),
    explorerUrlTemplate: 'https://zcashblockexplorer.com/tx/{txid}',
  );
}

Widget buildSettingsExplorerPrivateUseCase(BuildContext context) {
  return _buildSettingsSubScreenUseCase(
    '/settings/explorer',
    const SettingsExplorerScreen(),
    explorerUrlTemplate: kZecBlockPrivateExplorerTemplate,
  );
}

Widget buildMobileExplorerUseCase(BuildContext context) {
  return _buildMobileExplorerUseCase();
}

Widget buildMobileExplorerPrivateUseCase(BuildContext context) {
  return _buildMobileExplorerUseCase(
    explorerUrlTemplate: kZecBlockPrivateExplorerTemplate,
  );
}

Widget buildMobileExplorerCustomUseCase(BuildContext context) {
  return _buildMobileExplorerUseCase(
    explorerUrlTemplate: 'https://zcashblockexplorer.com/tx/{txid}',
  );
}

Widget buildMobileSettingsExplorerUseCase(BuildContext context) =>
    _buildMobileSettingsTargetUseCase();

Widget buildMobileSettingsHideBalanceUseCase(BuildContext context) =>
    _buildMobileSettingsTargetUseCase(
      rowKey: 'mobile_settings_hide_on_unlock_row',
      hideOnUnlock: true,
    );

Widget buildSettingsHideBalanceUseCase(BuildContext context) =>
    _buildSettingsMainUseCase(
      const NetworkPrivacyState.off(),
      initialScrollOffset: 1050,
      hideOnUnlock: true,
    );

class _PreviewHideBalanceOnUnlockNotifier extends HideBalanceOnUnlockNotifier {
  _PreviewHideBalanceOnUnlockNotifier(this.enabled);
  final bool enabled;
  @override
  bool build() => enabled;
  @override
  Future<void> set(bool enabled) async => state = enabled;
}

Widget _buildMobileSettingsTargetUseCase({
  String rowKey = 'mobile_settings_explorer_row',
  bool hideOnUnlock = false,
}) {
  return ProviderScope(
    overrides: [
      optionalOrchardMigrationProvider.overrideWith((_) async => null),
      postQuantumActiveProvider.overrideWithValue(false),
      hideBalanceOnUnlockProvider.overrideWith(
        () => _PreviewHideBalanceOnUnlockNotifier(hideOnUnlock),
      ),
      appBootstrapProvider.overrideWithValue(
        _accountsBootstrap(_accountsDesignState, initialLocation: '/settings'),
      ),
      accountProvider.overrideWith(
        () => _PreviewAccountNotifier(_accountsDesignState),
      ),
      networkPrivacyProvider.overrideWith(
        () => _PreviewNetworkPrivacyNotifier(const NetworkPrivacyState.off()),
      ),
      biometricUnlockProvider.overrideWith(
        () => _PreviewBiometricUnlockNotifier(BiometricUnlockState.initial),
      ),
      swapRecoveryUsesServerProvider.overrideWith((_) async => false),
    ],
    child: _MobilePreviewFrame(
      constrainToDesignSize: false,
      child: IgnorePointer(
        child: _MobileSettingsExplorerPreview(rowKey: rowKey),
      ),
    ),
  );
}

Widget _buildMobileExplorerUseCase({String explorerUrlTemplate = ''}) {
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(
        _accountsBootstrap(
          _accountsDesignState,
          initialLocation: '/settings/explorer',
          explorerUrlTemplate: explorerUrlTemplate,
        ),
      ),
      accountProvider.overrideWith(
        () => _PreviewAccountNotifier(_accountsDesignState),
      ),
      syncProvider.overrideWith(
        () => _PreviewSyncNotifier(_accountsDesignState.activeAccountUuid),
      ),
    ],
    child: const _MobilePreviewFrame(
      child: IgnorePointer(child: MobileExplorerScreen()),
    ),
  );
}

Widget buildSettingsSecretPassphraseGateUseCase(BuildContext context) {
  return _buildSettingsSubScreenUseCase(
    '/settings/secret-passphrase',
    const SettingsSeedPhraseScreen(),
  );
}

SyncState _homeQuantumSafeState() =>
    _homeSyncedState(
      orchardBalance: BigInt.from(1245000000),
      recentTransactions: [for (var i = 3; i >= 1; i--) _homeTx(i)],
    ).copyWith(
      transparentBalance: BigInt.from(242000000),
      canShieldTransparentBalance: true,
      quantumSafeTotalBalance: BigInt.from(480000000),
      quantumSafeBalance: BigInt.from(425000000),
      hasQuantumSafeBalanceData: true,
    );

// Native reads are intentionally empty while the last completed display
// remains visible. These fixtures exercise the real routes, with no wallet I/O.
SyncState _bonsaiCachedPreviewState() => SyncState(
  accountUuid: _accountsDesignState.activeAccountUuid,
  hasCachedBalance: true,
  hasBalanceData: false,
  isSyncing: true,
  scannedHeight: 99,
  chainTipHeight: 100,
  displaySpendableBalance: BigInt.from(1245000000),
  displayIronwoodBalance: BigInt.from(1245000000),
  displayTotalBalance: BigInt.from(1245000000),
  displayShieldedBalance: BigInt.from(1245000000),
  displaySpendableFreshness: SpendableBalanceFreshness.lastCompletedSync,
  quantumSafeSnapshot: QuantumSafeBalanceSnapshot(
    total: BigInt.from(480000000),
    spendable: BigInt.from(425000000),
    tipHeight: 99,
  ),
);

Widget buildDesktopHomeBonsaiCachedUseCase(BuildContext context) =>
    _buildDesktopHomeUseCase(
      accountState: _accountsDesignState,
      syncState: _bonsaiCachedPreviewState(),
      migrationCta: const IronwoodHomeMigrationCtaState.hidden(),
      quantumSafe: true,
      zecUsdPrice: 70,
    );

Widget buildMobileHomeBonsaiCachedUseCase(BuildContext context) =>
    _buildMobileHomeUseCase(
      accountState: _accountsDesignState,
      syncState: _bonsaiCachedPreviewState(),
      quantumSafe: true,
      votingVisible: false,
      constrainToPreviewFrame: false,
    );

Widget buildDesktopVaultCachedMoveInUseCase(BuildContext context) =>
    _buildQuantumSafeUseCase(
      kQuantumSafeMoveInRoute,
      const QuantumVaultMoveInRoute(),
      mobile: false,
      syncState: _bonsaiCachedPreviewState(),
    );

Widget buildMobileVaultCachedMoveInUseCase(BuildContext context) =>
    _buildQuantumSafeUseCase(
      kQuantumSafeMoveInRoute,
      const QuantumSafeMoveInScreen(),
      mobile: true,
      syncState: _bonsaiCachedPreviewState(),
    );

Widget buildDesktopHomeQuantumSafeUseCase(BuildContext context) =>
    _buildDesktopHomeUseCase(
      accountState: _accountsDesignState,
      syncState: _homeQuantumSafeState(),
      migrationCta: const IronwoodHomeMigrationCtaState.hidden(),
      quantumSafe: true,
      zecUsdPrice: 70,
    );

Widget buildMobileHomeQuantumSafeUseCase(BuildContext context) =>
    _buildMobileHomeUseCase(
      accountState: _accountsDesignState,
      syncState: _homeQuantumSafeState(),
      quantumSafe: true,
      votingVisible: false,
      constrainToPreviewFrame: false,
    );

// Mixed states expose the loader, progress ring, and both transparent pool
// badges in the real Home layout without wallet or network access.
SyncState _homeRecentActivityDesignState() => _homeQuantumSafeState().copyWith(
  recentTransactions: [
    for (final (index, kind, pool) in [
      (3, 'receiving', 'shielded'),
      (1, 'sent', 'transparent'),
      (0, 'received', 'quantum_safe'),
    ])
      rust_sync.TransactionInfo(
        txidHex: 'preview-recent-design-$index',
        minedHeight: BigInt.from(kind == 'receiving' ? 0 : 1000),
        expiredUnmined: false,
        accountBalanceDelta: 0,
        fee: BigInt.zero,
        feeState: rust_sync.TransactionFeeState.notApplicable,
        detailsComplete: true,
        provisional: false,
        amountIncludesFee: false,
        blockTime: BigInt.from(1800000000 + index),
        isTransparent: pool != 'shielded',
        txKind: kind,
        displayAmount: BigInt.from(3110000000),
        displayPool: pool,
        activityPool: pool,
        createdTime: BigInt.from(1800000000 + index),
      ),
  ],
);

List<SwapActivityRowItem> _homeRecentActivityDesignSwaps() => [
  SwapActivityRowItem(
    intentId: 'preview-recent-design-swap',
    providerLabel: 'NEAR Intents',
    sellAmountText: '31.10 ZEC',
    receiveEstimateText: '100 USDC',
    status: SwapIntentStatus.processing,
    direction: SwapDirection.zecToExternal,
    activityTimestamp: DateTime.fromMillisecondsSinceEpoch(1800000002000),
  ),
];

Widget buildDesktopHomeRecentActivityDesignUseCase(BuildContext context) =>
    _buildDesktopHomeUseCase(
      accountState: _accountsDesignState,
      syncState: _homeRecentActivityDesignState(),
      swapRows: _homeRecentActivityDesignSwaps(),
      etaLabels: const {},
      migrationCta: const IronwoodHomeMigrationCtaState.hidden(),
      quantumSafe: true,
      zecUsdPrice: 70,
    );

Widget buildMobileHomeRecentActivityDesignUseCase(BuildContext context) =>
    _buildMobileHomeUseCase(
      accountState: _accountsDesignState,
      syncState: _homeRecentActivityDesignState(),
      swapRows: _homeRecentActivityDesignSwaps(),
      etaLabels: const {},
      quantumSafe: true,
      votingVisible: false,
      constrainToPreviewFrame: false,
    );

// Home visual fixtures keep upgrade and balance states independent of Rust.
Widget buildDesktopHomeNu7DesignUseCase(BuildContext context) =>
    _buildDesktopHomeUseCase(
      accountState: _accountsDesignState,
      syncState: _homeQuantumSafeState(),
      migrationCta: const IronwoodHomeMigrationCtaState.hidden(),
      zecUsdPrice: 70,
    );
Widget buildMobileHomeNu7DesignUseCase(BuildContext context) =>
    _buildMobileHomeUseCase(
      accountState: _accountsDesignState,
      syncState: _homeQuantumSafeState(),
      votingVisible: false,
      constrainToPreviewFrame: false,
    );
Widget buildDesktopHomePqEmptyDesignUseCase(BuildContext context) =>
    _buildDesktopHomeUseCase(
      accountState: _accountsDesignState,
      syncState: _homeQuantumSafeState().copyWith(
        quantumSafeTotalBalance: BigInt.zero,
        quantumSafeBalance: BigInt.zero,
        quantumSafeSnapshot: QuantumSafeBalanceSnapshot(
          total: BigInt.zero,
          spendable: BigInt.zero,
          tipHeight: 3428143,
        ),
      ),
      migrationCta: const IronwoodHomeMigrationCtaState.hidden(),
      quantumSafe: true,
      zecUsdPrice: 70,
    );
Widget buildMobileHomePqEmptyDesignUseCase(BuildContext context) =>
    _buildMobileHomeUseCase(
      accountState: _accountsDesignState,
      syncState: _homeQuantumSafeState().copyWith(
        quantumSafeTotalBalance: BigInt.zero,
        quantumSafeBalance: BigInt.zero,
        quantumSafeSnapshot: QuantumSafeBalanceSnapshot(
          total: BigInt.zero,
          spendable: BigInt.zero,
          tipHeight: 3428143,
        ),
      ),
      quantumSafe: true,
      votingVisible: false,
      constrainToPreviewFrame: false,
    );

Widget buildDesktopHomeSetupUseCase(BuildContext context) =>
    _buildDesktopSetupHomeUseCase();

Widget buildDesktopHomeSetupImportingUseCase(BuildContext context) =>
    _buildDesktopSetupHomeUseCase(importing: true);

Widget buildDesktopHomeCachedBalanceUseCase(BuildContext context) =>
    _buildDesktopHomeStartupUseCase(cached: true);

Widget buildDesktopHomeActivitySkeletonUseCase(BuildContext context) =>
    _buildHomeActivityComparison(mobile: false, loading: true);

Widget buildDesktopHomeFiveActivitiesUseCase(BuildContext context) =>
    _buildHomeActivityComparison(mobile: false, loading: false);

Widget buildMobileHomeActivitySkeletonUseCase(BuildContext context) =>
    _buildHomeActivityComparison(mobile: true, loading: true);

Widget buildMobileHomeFiveActivitiesUseCase(BuildContext context) =>
    _buildHomeActivityComparison(mobile: true, loading: false);

// Funds still confirming: the newest receipt has the first of its six
// confirmations, with NU7's 25-second blocks.
final _homeWaitingReceipt = _homeTx(5, minedHeight: 3_428_143);
final _homeReceivedWaits = <String, ReceivedSpendableWait>{
  _homeWaitingReceipt.txidHex: (
    wait: const AvailableIn.minutes(1, 3),
    confirmations: 1,
    requiredConfirmations: 6,
  ),
};

SyncState _homeReceivedWaitingState() => _homeSyncedState(
  orchardBalance: BigInt.from(120000000),
  recentTransactions: [
    _homeWaitingReceipt,
    for (var i = 4; i >= 1; i--) _homeTx(i),
  ],
).copyWith(hasRecentTransactionsData: true);

/// Home while the newest receipt cannot be spent yet: its row keeps the pool.
Widget buildMobileHomeReceivedWaitingUseCase(BuildContext context) =>
    _buildMobileHomeUseCase(
      accountState: _accountsDesignState,
      syncState: _homeReceivedWaitingState(),
      votingVisible: false,
      constrainToPreviewFrame: false,
      receivedSpendableWaits: _homeReceivedWaits,
    );

Widget buildDesktopHomeReceivedWaitingUseCase(BuildContext context) =>
    _buildDesktopHomeUseCase(
      accountState: _accountsDesignState,
      syncState: _homeReceivedWaitingState(),
      migrationCta: const IronwoodHomeMigrationCtaState.hidden(),
      zecUsdPrice: 70,
      receivedSpendableWaits: _homeReceivedWaits,
    );

/// Desktop Send with an amount that funds still confirming will cover.
Widget buildDesktopSendAmountWaitingUseCase(BuildContext context) =>
    _buildDesktopHomeUseCase(
      accountState: _accountsDesignState,
      syncState: _homeReceivedWaitingState(),
      migrationCta: const IronwoodHomeMigrationCtaState.hidden(),
      zecUsdPrice: 70,
      initialLocation: '/send',
      spendableWait: SpendableWait(
        availableNow: BigInt.from(120000000),
        changeWaiting: BigInt.zero,
        receivedWaiting: BigInt.from(130000000),
        receivedWait: const AvailableIn.minutes(1, 3),
      ),
      sendScreen: const SendScreen(
        prefill: SendPrefillArgs(
          id: 'preview-spendable-wait',
          source: 'preview',
          address: '',
          amountText: '2',
        ),
      ),
    );

/// Mobile receipt of a shielded receive with two of its six confirmations.
Widget buildMobileReceiptSpendableWaitUseCase(BuildContext context) {
  final tx = _ironwoodLabelAuditTx('received');
  final detail = rust_sync.TransactionDetail(
    transparentOmissions: const [],
    txidHex: tx.txidHex,
    txKind: tx.txKind,
    outputs: const [],
    detailsComplete: true,
    provisional: false,
    transparentRecipients: const [],
  );
  return _buildMobileZeroValueUseCase(
    MobileTransactionStatusScreen(
      args: MobileTransactionStatusArgs(
        txidHex: tx.txidHex,
        txKind: tx.txKind,
        initialTransaction: tx,
        initialDetail: detail,
      ),
      historyLoader: (_, _) async => [tx],
      detailLoader: (_, _) async => detail,
    ),
    receivedSpendableWaits: {
      tx.txidHex: (
        wait: const AvailableIn.minutes(1, 2),
        confirmations: 2,
        requiredConfirmations: 6,
      ),
    },
  );
}

/// Identical account, balance, banners and viewport; only Activity changes.
Widget _buildHomeActivityComparison({
  required bool mobile,
  required bool loading,
}) {
  final sync = _homeSyncedState(
    orchardBalance: BigInt.from(250000000),
    recentTransactions: loading
        ? const []
        : [for (var i = 1; i <= 5; i++) _homeTx(i)],
  ).copyWith(hasRecentTransactionsData: !loading);
  return mobile
      ? _buildMobileHomeUseCase(
          accountState: _accountsDesignState,
          syncState: sync,
          votingVisible: false,
          constrainToPreviewFrame: false,
        )
      : _buildDesktopHomeUseCase(
          accountState: _accountsDesignState,
          syncState: sync,
          migrationCta: const IronwoodHomeMigrationCtaState.hidden(),
          zecUsdPrice: 70,
        );
}

Widget buildDesktopHomeUnknownBalanceUseCase(BuildContext context) =>
    _buildDesktopHomeStartupUseCase();

Widget buildDesktopHomeInitialScanUseCase(BuildContext context) =>
    _buildDesktopHomeStartupUseCase(initialScan: true);

Widget buildDesktopHomeActivityErrorUseCase(BuildContext context) =>
    _buildDesktopHomeStartupUseCase(cached: true, historyError: true);

Widget buildDesktopHomeEmptyActivityUseCase(BuildContext context) =>
    _buildDesktopHomeStartupUseCase(cached: true, historyLoaded: true);

Widget _buildDesktopHomeStartupUseCase({
  bool cached = false,
  bool initialScan = false,
  bool historyError = false,
  bool historyLoaded = false,
}) {
  final balance = cached ? BigInt.from(250000000) : BigInt.zero;
  return _buildDesktopHomeUseCase(
    accountState: _accountsDesignState,
    syncState: SyncState(
      accountUuid: _accountsDesignState.activeAccountUuid,
      hasCachedBalance: cached,
      hasBalanceData: false,
      hasRecentTransactionsData: historyLoaded,
      hasRecentTransactionsError: historyError,
      isSyncing: true,
      percentage: cached || initialScan ? .32 : 0,
      remainingScanBlocks: cached || initialScan ? 100 : null,
      displaySpendableBalance: balance,
      displayOrchardBalance: balance,
      displayShieldedBalance: balance,
      displayTotalBalance: balance,
    ),
    migrationCta: const IronwoodHomeMigrationCtaState.hidden(),
    zecUsdPrice: 70,
  );
}

Widget buildDesktopZcashEducationIntroUseCase(BuildContext context) =>
    _buildDesktopSetupHomeUseCase(initialLocation: '/setup/education/intro');

Widget buildDesktopZcashEducationAddressTypesUseCase(BuildContext context) =>
    _buildDesktopSetupHomeUseCase(
      initialLocation: '/setup/education/address-types',
    );

Widget buildDesktopZcashEducationThingsToKnowUseCase(BuildContext context) =>
    _buildDesktopSetupHomeUseCase(
      initialLocation: '/setup/education/things-to-know',
    );

Widget _buildDesktopSetupHomeUseCase({
  bool importing = false,
  String initialLocation = '/home',
}) {
  final accounts = _setupPreviewState.copyWith(
    accounts: [
      for (final account in _setupPreviewState.accounts)
        account.copyWith(giftEducationPending: true),
    ],
  );
  return _buildDesktopHomeUseCase(
    accountState: accounts,
    syncState: SyncState(
      accountUuid: accounts.activeAccountUuid,
      hasAccountScopedData: !importing,
      remainingScanBlocks: importing ? 70 : null,
      percentage: importing ? .3 : 1,
      totalBalance: BigInt.zero,
    ),
    migrationCta: const IronwoodHomeMigrationCtaState.hidden(),
    initialLocation: initialLocation,
    setupPreview: true,
  );
}

Widget buildMobileSettingsSecretPassphraseGateUseCase(BuildContext context) =>
    _buildMobileBackupUseCase(context, reveal: false);

Widget buildMobileSettingsSecretPassphraseRevealUseCase(BuildContext context) =>
    _buildMobileBackupUseCase(context, reveal: true);

Widget buildMobileSettingsSecretPassphraseGateLargeTextUseCase(
  BuildContext context,
) => _buildMobileBackupUseCase(context, reveal: false, largeText: true);

Widget buildMobileSettingsSecretPassphraseRevealLargeTextUseCase(
  BuildContext context,
) => _buildMobileBackupUseCase(context, reveal: true, largeText: true);

Widget buildMobileBackupIntroUseCase(BuildContext context) =>
    _buildMobileBackupUseCase(
      context,
      reveal: false,
      pending: true,
      intro: true,
    );

Widget buildMobileBackupCompletionUseCase(BuildContext context) =>
    _buildMobileBackupUseCase(context, reveal: true, pending: true);

Widget buildMobileHomeBackupReminderUseCase(BuildContext context) =>
    _buildMobileHomeUseCase(
      votingVisible: false,
      accountState: _setupPreviewState,
      syncState: SyncState(
        accountUuid: _setupPreviewState.activeAccountUuid,
        hasAccountScopedData: true,
        percentage: 1,
        totalBalance: BigInt.zero,
      ),
      setupPreview: true,
    );

Widget buildMobileHomeBackupAndEducationUseCase(BuildContext context) =>
    _buildMobileDeferredSetupUseCase();

Widget buildMobileHomeEducationOnlyUseCase(BuildContext context) =>
    _buildMobileDeferredSetupUseCase(backupPending: false);

Widget buildMobileZcashEducationIntroUseCase(BuildContext context) =>
    _buildMobileDeferredSetupUseCase(initialLocation: '/setup/education/intro');

Widget buildMobileZcashEducationAddressTypesUseCase(BuildContext context) =>
    _buildMobileDeferredSetupUseCase(
      initialLocation: '/setup/education/address-types',
    );

Widget buildMobileZcashEducationThingsToKnowUseCase(BuildContext context) =>
    _buildMobileDeferredSetupUseCase(
      initialLocation: '/setup/education/things-to-know',
    );

Widget _buildMobileDeferredSetupUseCase({
  bool backupPending = true,
  String initialLocation = '/home',
}) {
  final accounts = _setupPreviewState.copyWith(
    accounts: [
      for (final account in _setupPreviewState.accounts)
        account.copyWith(
          setupPending: backupPending && !account.isHardware,
          giftEducationPending: !account.isHardware,
        ),
    ],
  );
  return _buildMobileHomeUseCase(
    votingVisible: false,
    initialLocation: initialLocation,
    accountState: accounts,
    syncState: SyncState(
      accountUuid: accounts.activeAccountUuid,
      hasAccountScopedData: true,
      percentage: 1,
    ),
    setupPreview: true,
  );
}

final _setupPreviewState = _accountsDesignState.copyWith(
  accounts: [
    for (final account in _accountsDesignState.accounts)
      account.copyWith(setupPending: !account.isHardware),
  ],
);

Widget _buildMobileBackupUseCase(
  BuildContext context, {
  required bool reveal,
  bool largeText = false,
  bool pending = false,
  bool intro = false,
}) {
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(
        _accountsBootstrap(_accountsDesignState),
      ),
      accountProvider.overrideWith(
        () => _PreviewSetupAccountNotifier(
          pending ? _setupPreviewState : _accountsDesignState,
        ),
      ),
      // The account header's balance under the name.
      syncProvider.overrideWith(() {
        final uuid = (pending ? _setupPreviewState : _accountsDesignState)
            .activeAccountUuid;
        return _PreviewSyncNotifier(
          uuid,
          initialState: SyncState(
            accountUuid: uuid,
            hasAccountScopedData: true,
            displayTotalBalance: BigInt.from(14312120000),
          ),
        );
      }),
      appSecurityProvider.overrideWith(_PreviewBackupSecurityNotifier.new),
      biometricUnlockProvider.overrideWith(
        () => _PreviewBiometricUnlockNotifier(
          const BiometricUnlockState(
            availability: BiometricAvailability(
              supported: true,
              enrolled: true,
              kind: BiometricKind.face,
            ),
            enabled: true,
          ),
          passcode: reveal ? '111111' : null,
        ),
      ),
    ],
    child: MediaQuery(
      data: MediaQuery.of(context).copyWith(
        textScaler: largeText ? TextScaler.linear(2) : TextScaler.noScaling,
      ),
      child: _MobilePreviewFrame(
        constrainToDesignSize: false,
        child: _MobileBackupHarness(
          intro: intro,
          key: ValueKey((reveal, largeText, pending, intro)),
        ),
      ),
    ),
  );
}

class _MobileBackupHarness extends StatefulWidget {
  const _MobileBackupHarness({this.intro = false, super.key});

  final bool intro;

  @override
  State<_MobileBackupHarness> createState() => _MobileBackupHarnessState();
}

class _MobileBackupHarnessState extends State<_MobileBackupHarness> {
  final _privacyController = SensitivePrivacyOverlayController();
  late final _router = GoRouter(
    initialLocation: widget.intro
        ? '/setup/backup'
        : '/settings/secret-passphrase',
    routes: [
      GoRoute(
        path: '/home',
        builder: (_, _) => const _PreviewRoutePlaceholder(label: '/home'),
      ),
      GoRoute(
        path: '/setup/backup',
        builder: (_, _) => MobileSeedPhraseScreen(
          showBackupIntro: true,
          screenshotStream: const Stream.empty(),
          privacyOverlayController: _privacyController,
          birthdayHeightLoader: (_) async => 3000000,
          birthdayBlockTimeLoader: (_) async =>
              DateTime(2026, 9, 1).millisecondsSinceEpoch ~/ 1000,
        ),
      ),
      GoRoute(
        path: '/settings',
        builder: (_, _) => const _PreviewRoutePlaceholder(label: '/settings'),
        routes: [
          GoRoute(
            path: 'secret-passphrase',
            builder: (_, _) => MobileSeedPhraseScreen(
              screenshotStream: const Stream.empty(),
              privacyOverlayController: _privacyController,
              birthdayHeightLoader: (_) async => 3000000,
              birthdayBlockTimeLoader: (_) async =>
                  DateTime(2026, 9, 1).millisecondsSinceEpoch ~/ 1000,
            ),
          ),
        ],
      ),
    ],
  );

  @override
  void dispose() {
    _router.dispose();
    _privacyController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Router.withConfig(config: _router);
}

class _PreviewSetupAccountNotifier extends _PreviewAccountNotifier {
  _PreviewSetupAccountNotifier(super.initialState);

  @override
  Future<void> markBackedUp(String uuid) async => _updateSetupMetadata(
    uuid,
    (account) =>
        account.copyWith(setupPending: false, clearBackupReminderSnooze: true),
  );

  @override
  Future<void> snoozeBackupReminder(String uuid, {DateTime? now}) async =>
      _updateSetupMetadata(uuid, (account) {
        final count = (account.backupReminderSnoozeCount + 1).clamp(1, 3);
        return account.copyWith(
          backupReminderSnoozeCount: count,
          backupReminderSnoozedUntilUtc: (now ?? DateTime.now()).toUtc().add(
            backupReminderDelayForCount(count),
          ),
        );
      });

  @override
  Future<void> markGiftEducationComplete(String uuid) async =>
      _updateSetupMetadata(
        uuid,
        (account) => account.copyWith(giftEducationPending: false),
      );

  void _updateSetupMetadata(
    String uuid,
    AccountInfo Function(AccountInfo) update,
  ) {
    final current = state.requireValue;
    state = AsyncData(
      current.copyWith(
        accounts: [
          for (final account in current.accounts)
            if (account.uuid == uuid) update(account) else account,
        ],
      ),
    );
  }

  @override
  Future<SoftwareWalletSecret?> getSoftwareWalletSecretForAccount(
    String uuid,
  ) async => const SoftwareWalletSecret(
    mnemonic: _previewMnemonic,
    bip39Passphrase: '123CAsd#41 recovery phrase 123CAsd#41',
  );
}

class _PreviewBackupSecurityNotifier extends AppSecurityNotifier {
  @override
  Future<bool> confirmPassword(String password) async => true;
}

Widget buildSettingsSecretPassphraseRevealUseCase(BuildContext context) {
  return _buildSettingsSubScreenUseCase(
    '/settings/secret-passphrase',
    const SettingsSeedPhraseRevealPreview(
      mnemonic: _previewImportReviewMnemonic,
      bip39Passphrase: '123CAsd#41 recovery phrase 123CAsd#41',
    ),
  );
}

Widget buildSettingsSecretPassphraseRevealWithoutBip39UseCase(
  BuildContext context,
) {
  return _buildSettingsSubScreenUseCase(
    '/settings/secret-passphrase',
    const SettingsSeedPhraseRevealPreview(
      mnemonic: _previewImportReviewMnemonic,
    ),
  );
}

Widget buildSettingsViewingKeyGateUseCase(BuildContext context) {
  return _buildSettingsSubScreenUseCase(
    '/settings/viewing-key',
    const SettingsViewingKeyScreen(),
  );
}

Widget buildSettingsViewingKeyRevealUseCase(
  BuildContext context, {
  ViewingKeyType? type = ViewingKeyType.full,
  ViewingKeyFormat format = ViewingKeyFormat.qr,
}) {
  return _buildSettingsSubScreenUseCase(
    '/settings/viewing-key',
    SettingsViewingKeyRevealPreview(
      viewingKeys: AccountViewingKeys(ufvk: _previewUfvk, uivk: _previewUivk),
      account: _accountsDesignState.activeAccount!,
      initialType: type,
      initialFormat: format,
    ),
  );
}

Widget buildSettingsChangePasswordGateUseCase(BuildContext context) {
  return _buildSettingsSubScreenUseCase(
    '/settings/change-password',
    const SettingsChangePasswordScreen(),
  );
}

Widget buildSettingsUninstallConfirmUseCase(BuildContext context) {
  return _buildSettingsSubScreenUseCase(
    '/settings/uninstall',
    const SettingsUninstallScreen(),
  );
}

/// Done stage demo: plays the badge motion (1000ms hold, then the helmet
/// fades out over 500ms) on entry. Re-select the use case to replay.
Widget buildSettingsUninstallDoneUseCase(BuildContext context) {
  return _buildSettingsSubScreenUseCase(
    '/settings/uninstall',
    const SettingsUninstallScreen(initialStage: SettingsUninstallStage.done),
  );
}

Widget buildSettingsWalletLinkConfirmAccessUseCase(BuildContext context) {
  return _buildSettingsSubScreenUseCase(
    '/settings/link-mobile',
    const WalletLinkDesktopScreen(),
  );
}

Widget buildSettingsWalletLinkInitialUseCase(BuildContext context) {
  return _buildSettingsWalletLinkUseCase(const WalletLinkState.initial());
}

Widget buildSettingsWalletLinkQrUseCase(BuildContext context) {
  return _buildSettingsWalletLinkUseCase(
    const WalletLinkState(
      phase: WalletLinkPhase.ready,
      qrPayload:
          'vizor://wallet-link/v1?id=7f28d351-2b4c-4cb8-ae15-93824cb4f8db&key=previewTransferKey123&endpoint=http%3A%2F%2Flocalhost%3A3000',
      remaining: Duration(seconds: 59),
      accountCount: 6,
      contactCount: 20,
    ),
  );
}

Widget buildSettingsWalletLinkSuccessUseCase(BuildContext context) {
  return _buildSettingsWalletLinkUseCase(
    const WalletLinkState(
      phase: WalletLinkPhase.linked,
      accountCount: 6,
      contactCount: 20,
      actualImportCounts: true,
    ),
  );
}

Widget buildSettingsWalletLinkExpiredUseCase(BuildContext context) {
  return _buildSettingsWalletLinkUseCase(
    const WalletLinkState(
      phase: WalletLinkPhase.expired,
      accountCount: 6,
      contactCount: 20,
    ),
  );
}

Widget _buildSettingsWalletLinkUseCase(WalletLinkState state) {
  return _buildSettingsSubScreenUseCase(
    '/settings/link-mobile',
    WalletLinkDesktopScreen(previewState: state),
  );
}

Widget _buildSettingsSubScreenUseCase(
  String path,
  Widget screen, {
  String explorerUrlTemplate = '',
}) {
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(
        _accountsBootstrap(
          _accountsDesignState,
          initialLocation: path,
          explorerUrlTemplate: explorerUrlTemplate,
        ),
      ),
      accountProvider.overrideWith(
        () => _PreviewAccountNotifier(_accountsDesignState),
      ),
      syncProvider.overrideWith(
        () => _PreviewSyncNotifier(_accountsDesignState.activeAccountUuid),
      ),
    ],
    child: _SettingsSubScreenHarness(path: path, screen: screen),
  );
}

Widget buildAboutUtilityUseCase(BuildContext context) {
  return _buildUtilityUseCase('/about', _accountsDesignState);
}

Widget buildTermsUtilityUseCase(BuildContext context) {
  return _buildUtilityUseCase('/terms', const AccountState());
}

Widget buildPrivacyUtilityUseCase(BuildContext context) {
  return _buildUtilityUseCase('/privacy', const AccountState());
}

Widget buildMobileAccountsUseCase(BuildContext context) {
  return _buildMobileAccountsUseCase(_accountsDesignState);
}

Widget buildMobileAccountsSoftwareMenuUseCase(BuildContext context) {
  return _buildMobileAccountsUseCase(
    _accountsDesignState,
    initialOpenMenuAccountUuid: 'preview-account-3',
  );
}

Widget buildMobileAccountsKeystoneMenuUseCase(BuildContext context) {
  return _buildMobileAccountsUseCase(
    _accountsDesignState,
    initialOpenMenuAccountUuid: 'preview-account-2',
  );
}

Widget buildMobileAccountsEditAccountUseCase(BuildContext context) {
  return _buildMobileAccountsUseCase(
    _accountsDesignState,
    initialSheetAccountUuid: 'preview-account-2',
    initialSheet: MobileAccountsInitialSheet.editAccount,
  );
}

Widget buildMobileAccountsRemoveAccountUseCase(BuildContext context) {
  return _buildMobileAccountsUseCase(
    _accountsDesignState,
    initialSheetAccountUuid: 'preview-account-2',
    initialSheet: MobileAccountsInitialSheet.removeAccount,
  );
}

Widget buildMobileAccountsUnbackedUpRemoveUseCase(
  BuildContext context, {
  bool captureSheet = false,
}) {
  final accounts = _accountsDesignState.copyWith(
    accounts: [
      for (final account in _accountsDesignState.accounts)
        account.uuid == 'preview-account-3'
            ? account.copyWith(setupPending: true)
            : account,
    ],
  );
  return _buildMobileAccountRemovalPreview(
    accounts,
    account: accounts.accounts[2],
    captureSheet: captureSheet,
  );
}

Widget buildMobileAccountsUnbackedUpResetUseCase(
  BuildContext context, {
  bool captureSheet = false,
}) {
  final account = _accountsDesignState.accounts.first.copyWith(
    setupPending: true,
  );
  return _buildMobileAccountRemovalPreview(
    AccountState(accounts: [account], activeAccountUuid: account.uuid),
    account: account,
    captureSheet: captureSheet,
  );
}

Widget buildMobileAccountsUnbackedUpRemoveCapture(BuildContext context) =>
    buildMobileAccountsUnbackedUpRemoveUseCase(context, captureSheet: true);

Widget buildMobileAccountsUnbackedUpResetCapture(BuildContext context) =>
    buildMobileAccountsUnbackedUpResetUseCase(context, captureSheet: true);

Widget _buildMobileAccountRemovalPreview(
  AccountState accounts, {
  required AccountInfo account,
  required bool captureSheet,
}) {
  if (!captureSheet) {
    return _buildMobileAccountsUseCase(
      accounts,
      initialSheetAccountUuid: account.uuid,
      initialSheet: MobileAccountsInitialSheet.removeAccount,
    );
  }
  // Root-navigator sheets paint outside the capture boundary. Compose the
  // production sheet inside the frame only for deterministic image capture.
  return _MobilePreviewFrame(
    child: MobileModalOverlay(
      background: _buildMobileAccountsUseCase(accounts),
      child: MobileAccountRemovalSheet(
        account: account,
        isLastAccount: accounts.accounts.length == 1,
        hasActiveMigration: false,
        unsharedGiftCardCount: 0,
      ),
    ),
  );
}

Widget buildMobileAccountsActiveMigrationRemoveAccountUseCase(
  BuildContext context,
) {
  return _buildMobileAccountsUseCase(
    _accountsDesignState,
    initialSheetAccountUuid: 'preview-account-2',
    initialSheet: MobileAccountsInitialSheet.removeAccount,
    migrationStatus: _previewMobileMigrationStatus(),
  );
}

Widget buildMobileAccountsManyUseCase(BuildContext context) {
  return _buildMobileAccountsUseCase(_accountsManyState);
}

/// Full adaptive shell with deterministic production Home data for captures.
Widget buildMobileAdaptiveHomeUseCase(
  BuildContext context, {
  bool closed = false,
  bool openAccountsSheet = false,
  bool locked = false,
  bool synced = false,
}) {
  final size = MediaQuery.sizeOf(context);
  final geometry = closed
      ? MobileNavigationGeometry(
          edge: MobileNavigationEdge.right,
          viewSize: size,
          safeRect: Rect.fromLTWH(0, 0, size.width - 84, size.height),
          occlusions: [Rect.fromLTWH(size.width - 84, 0, 84, 180)],
        )
      : null;
  final insets = closed
      ? const EdgeInsets.only(right: 84)
      : const EdgeInsets.only(top: 24, bottom: 24);
  return MediaQuery(
    data: MediaQuery.of(context).copyWith(padding: insets, viewPadding: insets),
    child: _buildMobileHomeUseCase(
      adaptive: true,
      sidebarLocked: locked,
      openAccountsSheet: openAccountsSheet,
      geometryService: _PreviewMobileGeometry(geometry),
      constrainToPreviewFrame: false,
      votingVisible: false,
      accountState: _accountsDesignState,
      syncState: _homeSyncedState().copyWith(
        isSyncing: !synced,
        isSyncComplete: synced,
        percentage: synced ? 1 : 0.04,
      ),
    ),
  );
}

Widget buildMobileAdaptiveHomeLockedUseCase(BuildContext context) =>
    buildMobileAdaptiveHomeUseCase(context, locked: true);

Widget buildMobileAdaptiveHomeLockedSyncedUseCase(BuildContext context) =>
    buildMobileAdaptiveHomeUseCase(context, locked: true, synced: true);

/// Capture-only guard; no signing, storage, or wallet operation is started.
class _PreviewLockedNavigationGuard extends ExternalActionGuardNotifier {
  @override
  ExternalActionGuardState build() => const ExternalActionGuardState(
    blockedActions: {ExternalAction.navigation},
  );
}

Widget buildMobileAdaptiveAccountsModalUseCase(BuildContext context) =>
    buildMobileAdaptiveHomeUseCase(context, openAccountsSheet: true);

Widget buildMobileAdaptiveHomeClosedUseCase(BuildContext context) =>
    buildMobileAdaptiveHomeUseCase(context, closed: true);

class _PreviewMobileGeometry extends NativeMobileNavigationGeometry {
  const _PreviewMobileGeometry(this.geometry);
  final MobileNavigationGeometry? geometry;
  @override
  bool get supportedHost => true;
  @override
  Future<MobileNavigationGeometry?> read() async => geometry;
  @override
  Stream<MobileNavigationGeometry?> get changes => const Stream.empty();
}

Widget buildMobileHomeDefaultUseCase(
  BuildContext context, {
  bool votingVisible = true,
}) {
  return _buildMobileHomeUseCase(
    accountState: _accountsDesignState,
    votingVisible: votingVisible,
    syncState: _homeSyncedState(
      orchardBalance: BigInt.from(14312000000),
      recentTransactions: [_homeTx(1), _homeTx(2)],
    ),
  );
}

/// Interactive visual fixture: production home, routing, snapshot and software
/// shield owner. Only balances and the transaction result are supplied samples.
Widget buildMobileShieldHomeFlowUseCase(BuildContext context) =>
    _buildMobileHomeUseCase(
      accountState: _accountsDesignState,
      votingVisible: false,
      shieldFlow: true,
      syncState:
          _homeSyncedState(
            orchardBalance: BigInt.from(1492000000),
            transparentBalance: BigInt.from(1412000000),
            canShieldTransparentBalance: true,
            recentTransactions: [_homeTx(1), _homeTx(2)],
          ).copyWith(
            shieldTransparentAmount: BigInt.from(1411990000),
            shieldTransparentFee: BigInt.from(10000),
          ),
    );

/// Interactive Keystone capture using production Home and shielding visuals.
Widget buildMobileKeystoneShieldHomeFlowUseCase(BuildContext context) =>
    _buildMobileHomeUseCase(
      accountState: _accountsDesignState.copyWith(
        accounts: [
          AccountInfo(
            uuid: _accountsDesignState.activeAccountUuid!,
            name: 'Keystone',
            order: 0,
            isHardware: true,
            hardwareSignerKind: HardwareSignerKind.keystone,
            profilePictureId: kDefaultProfilePictureId,
          ),
        ],
      ),
      votingVisible: false,
      shieldFlow: true,
      keystoneShieldPreview: true,
      syncState:
          _homeSyncedState(
            orchardBalance: BigInt.from(1492000000),
            transparentBalance: BigInt.from(1412000000),
            canShieldTransparentBalance: true,
            recentTransactions: [_homeTx(1), _homeTx(2)],
          ).copyWith(
            shieldTransparentAmount: BigInt.from(1411990000),
            shieldTransparentFee: BigInt.from(10000),
          ),
    );

Widget buildMobileLedgerShieldHomeFlowUseCase(BuildContext context) =>
    _buildMobileHomeUseCase(
      accountState: _accountsDesignState.copyWith(
        accounts: [
          AccountInfo(
            uuid: _accountsDesignState.activeAccountUuid!,
            name: 'Ledger',
            order: 0,
            isHardware: true,
            hardwareSignerKind: HardwareSignerKind.ledger,
            profilePictureId: kDefaultProfilePictureId,
          ),
        ],
      ),
      votingVisible: false,
      shieldFlow: true,
      ledgerShieldPreview: true,
      syncState:
          _homeSyncedState(
            orchardBalance: BigInt.from(1492000000),
            transparentBalance: BigInt.from(1412000000),
            canShieldTransparentBalance: true,
            recentTransactions: [_homeTx(1), _homeTx(2)],
          ).copyWith(
            shieldTransparentAmount: BigInt.from(1411990000),
            shieldTransparentFee: BigInt.from(10000),
          ),
    );

Widget buildMobileHomeGiftCardsUseCase(BuildContext context) {
  final transactions = _previewGiftCardActivityTransactions();
  return _buildMobileHomeUseCase(
    accountState: _accountsDesignState,
    syncState: _homeSyncedState(
      orchardBalance: BigInt.from(14312000000),
      recentTransactions: transactions,
    ),
    giftCardActivityIndex: _previewGiftCardActivityIndex(),
  );
}

Widget buildMobileActivityDefaultUseCase(BuildContext context) {
  final accountUuid = _accountsDesignState.activeAccountUuid;
  final redeemedGiftCard = _giftCardActivityTx(
    txidHex: 'preview-gift-card-redeemed',
    kind: 'received',
    seconds: 1800000011,
  );
  final createdGiftCard = _giftCardActivityTx(
    txidHex: 'preview-gift-card-created',
    kind: 'sent',
    seconds: 1800000010,
  );
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(
        _homeBootstrap(_accountsDesignState),
      ),
      accountProvider.overrideWith(
        () => _PreviewAccountNotifier(_accountsDesignState),
      ),
      syncProvider.overrideWith(
        () => _PreviewSyncNotifier(
          accountUuid,
          initialState: _homeSyncedState(
            orchardBalance: BigInt.from(14312000000),
            recentTransactions: [redeemedGiftCard, createdGiftCard],
          ),
        ),
      ),
      privacyModeProvider.overrideWith(_PreviewPrivacyModeNotifier.new),
      giftCardActivityIndexProvider.overrideWith(
        (ref, accountUuid) async => _previewGiftCardActivityIndex(),
      ),
      swapActivityRowItemsProvider.overrideWith((ref, accountUuid) async {
        return const [];
      }),
    ],
    child: _MobilePreviewFrame(
      child: MobileActivityScreen(
        historyLoader: (_) async => [
          redeemedGiftCard,
          createdGiftCard,
          _homeTx(3),
        ],
      ),
    ),
  );
}

// Memo-only payments carry zero value. These previews run them through the
// production activity mapper and receipt screens.
const _zeroValueMemo = 'Dinner is on me next time. See you on Friday!';
const _zeroValueRecipient =
    'u1memo8pw4k3dz0x9qf2l7vhn6jr5ya3ts4cme8uxq0gk7d2wz9lnf6h3';

rust_sync.TransactionInfo _zeroValueTx(String kind) {
  final seconds = BigInt.from(kind == 'sent' ? 1800000020 : 1800000021);
  return rust_sync.TransactionInfo(
    txidHex: 'preview-zero-value-$kind',
    minedHeight: BigInt.from(3000),
    expiredUnmined: false,
    accountBalanceDelta: kind == 'sent' ? -10000 : 0,
    fee: BigInt.from(10000),
    feeState: kind == 'sent'
        ? rust_sync.TransactionFeeState.known
        : rust_sync.TransactionFeeState.notApplicable,
    detailsComplete: true,
    provisional: false,
    amountIncludesFee: false,
    blockTime: seconds,
    isTransparent: false,
    txKind: kind,
    displayAmount: BigInt.zero,
    displayPool: 'shielded',
    activityPool: 'orchard',
    createdTime: seconds,
  );
}

List<rust_sync.TransactionInfo> _zeroValueActivity() => [
  _zeroValueTx('received'),
  _zeroValueTx('sent'),
  _homeTx(3),
];

rust_sync.TransactionDetail _zeroValueDetail(rust_sync.TransactionInfo tx) {
  final sent = tx.txKind == 'sent';
  return rust_sync.TransactionDetail(
    transparentOmissions: const [],
    txidHex: tx.txidHex,
    txKind: tx.txKind,
    primaryAddress: sent ? _zeroValueRecipient : null,
    sourcePool: sent ? null : 'shielded',
    memo: _zeroValueMemo,
    outputs: [
      rust_sync.TransactionDetailOutput(
        address: sent ? _zeroValueRecipient : null,
        amountZatoshi: BigInt.zero,
        pool: 'shielded',
        usesOrchardReceiver: true,
      ),
    ],
    detailsComplete: true,
    provisional: false,
    transparentRecipients: const [],
  );
}

// One transparent transaction as public and private queries record it. A
// public wallet stores the raw transaction, so it knows the sender and the
// recipient it paid; private queries know only the ordered transparent
// outputs, which name no recipient. A send this wallet built is recorded in
// either mode. Both receipts must share one shell.
const _transparentPairSender = 't1PV7nyJ3J6pZBh6sCrd5dSDd6uhXGVSpEX';
const _transparentPairOwn = 't1Z9N3oVYrYDpnbqDcXJpuLrGpcSLDgHXyo';
const _transparentPairOther = 't1Ku2KLyndDPsR32jwnrTMd3yvi9tfFP8ML';

/// Whether a pair entry is whole: a send private queries recovered without
/// its recorded recipient is not.
bool _transparentPairComplete(String kind, bool private, bool recordedSend) =>
    kind != 'sent' || !private || recordedSend;

rust_sync.TransactionInfo _transparentPairTx(
  String kind, {
  bool complete = true,
}) {
  final sent = kind == 'sent';
  final seconds = BigInt.from(1759852860);
  return rust_sync.TransactionInfo(
    txidHex: 'preview-transparent-pair-$kind',
    minedHeight: BigInt.from(3080000),
    expiredUnmined: false,
    accountBalanceDelta: sent ? -5500831 : 901410,
    fee: BigInt.from(sent ? 20000 : 0),
    feeState: sent
        ? rust_sync.TransactionFeeState.known
        : rust_sync.TransactionFeeState.notApplicable,
    detailsComplete: complete,
    provisional: false,
    amountIncludesFee: false,
    blockTime: seconds,
    isTransparent: true,
    txKind: kind,
    displayAmount: BigInt.from(sent ? 5480831 : 901410),
    displayPool: 'transparent',
    activityPool: 'transparent',
    createdTime: seconds,
  );
}

rust_sync.TransactionDetail _transparentPairDetail(
  rust_sync.TransactionInfo tx, {
  required bool private,
  bool recordedSend = false,
}) {
  final sent = tx.txKind == 'sent';
  final recorded = !private || !sent || recordedSend;
  return rust_sync.TransactionDetail(
    transparentOmissions: const [],
    txidHex: tx.txidHex,
    txKind: tx.txKind,
    primaryAddress: sent && recorded ? _transparentPairOther : null,
    sourceAddress: sent || private ? null : _transparentPairSender,
    sourcePool: sent ? null : (private ? 'unknown' : 'transparent'),
    outputs: [
      if (recorded)
        rust_sync.TransactionDetailOutput(
          address: sent ? _transparentPairOther : _transparentPairOwn,
          amountZatoshi: BigInt.from(sent ? 5480831 : 901410),
          pool: 'transparent',
          activityPool: 'transparent',
          usesOrchardReceiver: false,
        ),
    ],
    detailsComplete: tx.detailsComplete,
    provisional: false,
    transparentDetailsState: rust_sync.TransparentDetailsState.available,
    // A receive pays the account and returns the sender's change; a send pays
    // the recipient and returns the account's change.
    transparentRecipients: [
      rust_sync.TransparentRecipient(
        outputIndex: 0,
        address: sent ? _transparentPairOther : _transparentPairOwn,
        amountZatoshi: BigInt.from(sent ? 5480831 : 901410),
        isOwn: !sent,
      ),
      rust_sync.TransparentRecipient(
        outputIndex: 1,
        address: sent ? _transparentPairOwn : _transparentPairOther,
        amountZatoshi: BigInt.from(sent ? 901410 : 5480831),
        isOwn: sent,
      ),
    ],
  );
}

Widget buildDesktopTransparentReceiptUseCase({
  required String kind,
  required bool private,
  bool recordedSend = false,
}) {
  final tx = _transparentPairTx(
    kind,
    complete: _transparentPairComplete(kind, private, recordedSend),
  );
  return _buildDesktopHomeUseCase(
    accountState: _accountsDesignState,
    syncState: _homeSyncedState(
      orchardBalance: BigInt.from(14_323_000_000),
      recentTransactions: [tx],
    ),
    migrationCta: const IronwoodHomeMigrationCtaState.hidden(),
    privateQueries: private,
    receiptArgs: ActivityTransactionStatusArgs(
      txidHex: tx.txidHex,
      txKind: tx.txKind,
      initialTransaction: tx,
      initialDetail: _transparentPairDetail(
        tx,
        private: private,
        recordedSend: recordedSend,
      ),
    ),
  );
}

Widget buildMobileTransparentReceiptUseCase({
  required String kind,
  required bool private,
  bool recordedSend = false,
}) {
  final tx = _transparentPairTx(
    kind,
    complete: _transparentPairComplete(kind, private, recordedSend),
  );
  final detail = _transparentPairDetail(
    tx,
    private: private,
    recordedSend: recordedSend,
  );
  return ProviderScope(
    overrides: [
      enhancePirProvider.overrideWith(() => _PreviewPrivateQueries(private)),
      appBootstrapProvider.overrideWithValue(
        _homeBootstrap(_accountsDesignState),
      ),
      accountProvider.overrideWith(
        () => _PreviewAccountNotifier(_accountsDesignState),
      ),
      syncProvider.overrideWith(
        () => _PreviewSyncNotifier(
          _accountsDesignState.activeAccountUuid,
          initialState: _homeSyncedState(
            orchardBalance: BigInt.from(14312000000),
            recentTransactions: [tx],
          ),
        ),
      ),
      privacyModeProvider.overrideWith(_PreviewPrivacyModeNotifier.new),
      giftCardActivityIndexProvider.overrideWith(
        (ref, accountUuid) async => GiftCardActivityIndex.empty,
      ),
      swapActivityRowItemsProvider.overrideWith((ref, accountUuid) async {
        return const [];
      }),
      addressBookProvider.overrideWith(_GiftCardPreviewAddressBook.new),
      ownAccountAddressesProvider.overrideWith((ref) async => const {}),
    ],
    child: _MobilePreviewFrame(
      child: MobileTransactionStatusScreen(
        args: MobileTransactionStatusArgs(
          txidHex: tx.txidHex,
          txKind: kind,
          initialTransaction: tx,
          initialDetail: detail,
        ),
        historyLoader: (_, _) async => [tx],
        detailLoader: (_, _) async => detail,
      ),
    ),
  );
}

Widget buildMobileZeroValueActivityUseCase(BuildContext context) =>
    _buildMobileZeroValueUseCase(
      MobileActivityScreen(historyLoader: (_) async => _zeroValueActivity()),
    );

Widget buildMobileZeroValueReceiptUseCase(BuildContext context) =>
    _buildMobileZeroValueUseCase(_mobileZeroValueReceipt('received'));

Widget buildMobileZeroValueSendUseCase(BuildContext context) =>
    _buildMobileZeroValueUseCase(_mobileZeroValueReceipt('sent'));

// Ironwood label audit: raw pool values go through the production mapper and
// receipt, with no migration transaction or production wallet dependency.
rust_sync.TransactionInfo _ironwoodLabelAuditTx(String kind) {
  final sent = kind == 'sent';
  final seconds = BigInt.from(sent ? 1800000020 : 1800000021);
  return rust_sync.TransactionInfo(
    txidHex: 'preview-ironwood-label-audit-$kind',
    minedHeight: BigInt.from(3000),
    expiredUnmined: false,
    accountBalanceDelta: sent ? -10010000 : 10000000,
    fee: BigInt.from(sent ? 10000 : 0),
    feeState: sent
        ? rust_sync.TransactionFeeState.known
        : rust_sync.TransactionFeeState.notApplicable,
    detailsComplete: true,
    provisional: false,
    amountIncludesFee: false,
    blockTime: seconds,
    isTransparent: false,
    txKind: kind,
    displayAmount: BigInt.from(10000000),
    displayPool: 'ironwood',
    activityPool: 'ironwood',
    createdTime: seconds,
  );
}

List<rust_sync.TransactionInfo> _ironwoodLabelAuditTransactions() => [
  _ironwoodLabelAuditTx('received'),
  _ironwoodLabelAuditTx('sent'),
];

Widget buildDesktopIronwoodLabelAuditActivityUseCase(BuildContext context) =>
    _buildDesktopHomeUseCase(
      accountState: _accountsDesignState,
      syncState: _homeSyncedState(
        ironwoodBalance: BigInt.from(14_323_000_000),
        recentTransactions: _ironwoodLabelAuditTransactions(),
      ),
      migrationCta: const IronwoodHomeMigrationCtaState.hidden(),
    );

Widget buildMobileIronwoodLabelAuditActivityUseCase(BuildContext context) =>
    _buildMobileZeroValueUseCase(
      ColoredBox(
        color: context.colors.background.window,
        child: MobileActivityScreen(
          historyLoader: (_) async => _ironwoodLabelAuditTransactions(),
        ),
      ),
    );

Widget buildMobileIronwoodLabelAuditSentUseCase(BuildContext context) {
  final tx = _ironwoodLabelAuditTx('sent');
  final detail = rust_sync.TransactionDetail(
    transparentOmissions: const [],
    txidHex: tx.txidHex,
    txKind: tx.txKind,
    primaryAddress: _zeroValueRecipient,
    outputs: [
      rust_sync.TransactionDetailOutput(
        address: _zeroValueRecipient,
        amountZatoshi: tx.displayAmount,
        pool: 'ironwood',
        activityPool: 'ironwood',
        usesOrchardReceiver: false,
      ),
    ],
    detailsComplete: true,
    provisional: false,
    transparentRecipients: const [],
  );
  return _buildMobileZeroValueUseCase(
    MobileTransactionStatusScreen(
      args: MobileTransactionStatusArgs(
        txidHex: tx.txidHex,
        txKind: tx.txKind,
        initialTransaction: tx,
        initialDetail: detail,
      ),
      historyLoader: (_, _) async => _ironwoodLabelAuditTransactions(),
      detailLoader: (_, _) async => detail,
    ),
  );
}

Widget _mobileZeroValueReceipt(String kind) {
  final tx = _zeroValueTx(kind);
  final detail = _zeroValueDetail(tx);
  return MobileTransactionStatusScreen(
    args: MobileTransactionStatusArgs(
      txidHex: tx.txidHex,
      txKind: kind,
      initialTransaction: tx,
      initialDetail: detail,
    ),
    historyLoader: (_, _) async => _zeroValueActivity(),
    detailLoader: (_, _) async => detail,
  );
}

Widget _buildMobileZeroValueUseCase(
  Widget screen, {
  Map<String, ReceivedSpendableWait>? receivedSpendableWaits,
}) {
  return ProviderScope(
    overrides: [
      if (receivedSpendableWaits != null)
        activeReceivedSpendableWaitsProvider.overrideWithValue(
          receivedSpendableWaits,
        ),
      appBootstrapProvider.overrideWithValue(
        _homeBootstrap(_accountsDesignState),
      ),
      accountProvider.overrideWith(
        () => _PreviewAccountNotifier(_accountsDesignState),
      ),
      syncProvider.overrideWith(
        () => _PreviewSyncNotifier(
          _accountsDesignState.activeAccountUuid,
          initialState: _homeSyncedState(
            orchardBalance: BigInt.from(14312000000),
            recentTransactions: _zeroValueActivity(),
          ),
        ),
      ),
      privacyModeProvider.overrideWith(_PreviewPrivacyModeNotifier.new),
      giftCardActivityIndexProvider.overrideWith(
        (ref, accountUuid) async => GiftCardActivityIndex.empty,
      ),
      swapActivityRowItemsProvider.overrideWith((ref, accountUuid) async {
        return const [];
      }),
      addressBookProvider.overrideWith(_GiftCardPreviewAddressBook.new),
      ownAccountAddressesProvider.overrideWith((ref) async => const {}),
    ],
    child: _MobilePreviewFrame(child: screen),
  );
}

List<rust_sync.TransactionInfo> _previewGiftCardActivityTransactions() {
  return [
    _giftCardActivityTx(
      txidHex: 'preview-gift-card-redeemed',
      kind: 'received',
      seconds: 1800000011,
    ),
    _giftCardActivityTx(
      txidHex: 'preview-gift-card-created',
      kind: 'sent',
      seconds: 1800000010,
    ),
  ];
}

GiftCardActivityIndex _previewGiftCardActivityIndex() {
  return GiftCardActivityIndex(
    createdTxids: const {'preview-gift-card-created'},
    redeemedTxids: const {'preview-gift-card-redeemed'},
    createdMetadataByTxid: {
      'preview-gift-card-created': GiftCardActivityMetadata(
        claimFeeReserveZatoshi: BigInt.from(10000),
        kind: GiftCardActivityKind.created,
        amountZatoshi: BigInt.from(100000000),
        artworkId: 'ruby',
        message: 'Happy birthday!',
      ),
    },
    redeemedMetadataByTxid: {
      'preview-gift-card-redeemed': GiftCardActivityMetadata(
        kind: GiftCardActivityKind.redeemed,
        amountZatoshi: BigInt.from(100000000),
        artworkId: 'crystal',
        message: null,
      ),
    },
  );
}

Widget buildMobileHomeIronwoodMigrationRequiredUseCase(BuildContext context) {
  final accountUuid = _ironwoodMobileHomeAccountState.activeAccountUuid!;
  return _buildMobileHomeUseCase(
    accountState: _ironwoodMobileHomeAccountState,
    syncState: _homeSyncedState(
      orchardBalance: BigInt.from(14_292_000_000),
      recentTransactions: [_homeTx(1), _homeTx(2), _homeTx(3), _homeTx(4)],
    ),
    migrationCta: IronwoodHomeMigrationCtaState.start(
      network: 'main',
      accountUuid: accountUuid,
      status: _previewMigrationStatus(kIronwoodMigrationReadyPhase),
    ),
    marketData: const ZecMarketData(usdPrice: 8.397, change24hPct: 13.12),
    swapEnabled: false,
  );
}

Widget buildMobileHomeIronwoodMigrationInProgressUseCase(BuildContext context) {
  final accountUuid = _ironwoodMobileHomeAccountState.activeAccountUuid!;
  return _buildMobileHomeUseCase(
    accountState: _ironwoodMobileHomeAccountState,
    syncState: _homeSyncedState(
      orchardBalance: BigInt.from(10_000_000_000),
      ironwoodBalance: BigInt.from(4_001_000_000),
      recentTransactions: [_homeTx(1), _homeTx(2), _homeTx(3), _homeTx(4)],
    ),
    migrationCta: IronwoodHomeMigrationCtaState.resume(
      network: 'main',
      accountUuid: accountUuid,
      status: _previewMobileHomeMigrationStatus(),
    ),
    marketData: const ZecMarketData(usdPrice: 29.9955, change24hPct: 13.12),
    swapEnabled: false,
  );
}

Widget buildMobileHomeNoActivityUseCase(BuildContext context) {
  return _buildMobileHomeUseCase(
    accountState: _accountsDesignState,
    syncState: _homeSyncedState(orchardBalance: BigInt.from(14312000000)),
  );
}

Widget buildMobileHomeNoBalanceUseCase(BuildContext context) {
  return _buildMobileHomeUseCase(
    accountState: _accountsDesignState,
    syncState: _homeSyncedState(),
  );
}

class _HomeMissingKeystoneKeys extends BonsaiReceiveAddressNotifier {
  _HomeMissingKeystoneKeys(super.accountUuid);

  @override
  AsyncValue<String> build() =>
      const AsyncError(KeystoneBonsaiKeysNeeded(), StackTrace.empty);
}

Widget buildHomeKeystoneAddressSetupUseCase(BuildContext context) {
  final sync = _homeSyncedState(accountUuid: _homeKeystoneAccountUuid);
  return kAppFormFactor == AppFormFactor.mobile
      ? _buildMobileHomeUseCase(
          accountState: _homeKeystoneState,
          syncState: sync,
          quantumSafe: true,
        )
      : _buildDesktopHomeUseCase(
          accountState: _homeKeystoneState,
          syncState: sync,
          migrationCta: const IronwoodHomeMigrationCtaState.hidden(),
          quantumSafe: true,
          swapEnabled: true,
        );
}

Widget buildMobileHomeNoBalanceKeystoneUseCase(BuildContext context) {
  return _buildMobileHomeUseCase(
    accountState: _homeKeystoneState,
    syncState: _homeSyncedState(accountUuid: _homeKeystoneAccountUuid),
  );
}

Widget buildMobileHomeImportingUseCase(BuildContext context) {
  return _buildMobileHomeUseCase(
    accountState: _accountsDesignState,
    syncState: SyncState(
      accountUuid: _accountsDesignState.activeAccountUuid,
      isSyncing: true,
      percentage: 0.34,
      remainingScanBlocks: 66,
    ),
  );
}

Widget buildMobileHomeImportingResponsiveUseCase(BuildContext context) {
  return _buildMobileHomeUseCase(
    accountState: _accountsDesignState,
    syncState: SyncState(
      accountUuid: _accountsDesignState.activeAccountUuid,
      isSyncing: true,
      percentage: 0.34,
      remainingScanBlocks: 66,
    ),
    constrainToPreviewFrame: false,
  );
}

Widget buildMobileHomeAccountsModalUseCase(BuildContext context) {
  return _buildMobileHomeUseCase(
    accountState: _accountsDesignState,
    syncState: _homeSyncedState(orchardBalance: BigInt.from(14312000000)),
    openAccountsSheet: true,
  );
}

Widget buildDesktopHomeIronwoodMigrationRequiredUseCase(BuildContext context) {
  return _buildDesktopHomeUseCase(
    accountState: _accountsDesignState,
    syncState: _homeSyncedState(
      orchardBalance: BigInt.from(14_323_000_000),
      transparentBalance: BigInt.from(1_412_000_000),
      canShieldTransparentBalance: true,
      recentTransactions: [_homeTx(1), _homeTx(2), _homeTx(3)],
    ),
    migrationCta: IronwoodHomeMigrationCtaState.start(
      network: 'main',
      accountUuid: _accountsDesignState.activeAccountUuid!,
      status: _previewMigrationStatus(kIronwoodMigrationReadyPhase),
    ),
    zecUsdPrice: 1200.12 / 143.23,
  );
}

Widget buildDesktopHomeGiftCardsUseCase(BuildContext context) {
  return _buildDesktopHomeUseCase(
    accountState: _accountsDesignState,
    syncState: _homeSyncedState(
      orchardBalance: BigInt.from(14_323_000_000),
      recentTransactions: _previewGiftCardActivityTransactions(),
    ),
    migrationCta: const IronwoodHomeMigrationCtaState.hidden(),
    giftCardActivityIndex: _previewGiftCardActivityIndex(),
  );
}

// Deterministic Home/Activity row captures for every pending presentation.
Widget buildHomeActivityEtaUseCase(BuildContext context) =>
    _buildActivityEtaUseCase(home: true);

Widget buildActivitiesEtaUseCase(BuildContext context) =>
    _buildActivityEtaUseCase(home: false);

List<rust_sync.TransactionInfo> _etaTransactions() => [
  for (final (id, pool, kind) in [
    ('eta', 'ironwood', 'sent'),
    ('long', 'sapling', 'sent'),
    ('tex', 'transparent', 'sent'),
    ('gift-created', 'ironwood', 'sent'),
    ('gift-redeemed', 'ironwood', 'receiving'),
    ('connection', 'orchard', 'receiving'),
    ('unknown', 'orchard', 'receiving'),
  ])
    rust_sync.TransactionInfo(
      amountIncludesFee: false,
      detailsComplete: true,
      feeState: rust_sync.TransactionFeeState.known,
      provisional: false,
      txidHex: 'preview-$id',
      fundingParentTxid: id == 'tex' ? 'preview-parent' : null,
      fundingParentMinedHeight: id == 'tex' ? BigInt.zero : null,
      fundingParentExpired: id == 'tex' ? false : null,
      minedHeight: BigInt.zero,
      expiredUnmined: false,
      accountBalanceDelta: kind == 'sent' ? -125000000 : 125000000,
      fee: BigInt.from(10000),
      blockTime: BigInt.zero,
      isTransparent: false,
      txKind: kind,
      displayAmount: BigInt.from(125000000),
      displayPool: 'shielded',
      activityPool: pool,
      createdTime: BigInt.from(1800000000),
    ),
  _homeTx(3),
];

GiftCardActivityIndex _etaGiftIndex() => GiftCardActivityIndex(
  createdTxids: {'preview-gift-created'},
  redeemedTxids: {'preview-gift-redeemed'},
  createdMetadataByTxid: {
    'preview-gift-created': GiftCardActivityMetadata(
      kind: GiftCardActivityKind.created,
      amountZatoshi: BigInt.from(125000000),
      artworkId: null,
      message: null,
      claimFeeReserveZatoshi: BigInt.from(10000),
    ),
  },
  redeemedMetadataByTxid: {
    'preview-gift-redeemed': GiftCardActivityMetadata(
      kind: GiftCardActivityKind.redeemed,
      amountZatoshi: BigInt.from(125000000),
      artworkId: null,
      message: null,
      isClaimInFlight: true,
      stableId: 'gift-card:preview-card',
      claimTxids: ['preview-gift-redeemed', 'preview-gift-other'],
    ),
  },
);

Widget _buildActivityEtaUseCase({required bool home}) {
  final mobile = kAppFormFactor == AppFormFactor.mobile;
  final sync = _homeSyncedState(
    orchardBalance: BigInt.from(14312000000),
    recentTransactions: _etaTransactions(),
  );
  final previewChild = home ? null : _ActivityEtaPreviewRouter(mobile: mobile);
  // `preview-connection` has no estimate; the fallback override below shows
  // it as waiting for a connection.
  const etaLabels = {
    'preview-eta': ActivityEta.standard,
    'preview-long': ActivityEta.takingLonger,
    'funding:preview-tex': ActivityEta.funding,
    'preview-gift-created': ActivityEta.standard,
    'gift-card:preview-card': ActivityEta.standard,
  };
  return mobile
      ? _buildMobileHomeUseCase(
          accountState: _accountsDesignState,
          syncState: sync,
          votingVisible: false,
          swapEnabled: false,
          previewChild: previewChild,
          etaLabels: etaLabels,
          giftCardActivityIndex: _etaGiftIndex(),
        )
      : _buildDesktopHomeUseCase(
          accountState: _accountsDesignState,
          syncState: sync,
          migrationCta: const IronwoodHomeMigrationCtaState.hidden(),
          previewChild: previewChild,
          etaLabels: etaLabels,
          giftCardActivityIndex: _etaGiftIndex(),
        );
}

class _ActivityEtaPreviewRouter extends StatefulWidget {
  const _ActivityEtaPreviewRouter({required this.mobile});
  final bool mobile;
  @override
  State<_ActivityEtaPreviewRouter> createState() =>
      _ActivityEtaPreviewRouterState();
}

class _ActivityEtaPreviewRouterState extends State<_ActivityEtaPreviewRouter> {
  late final _router = GoRouter(
    initialLocation: '/activity',
    routes: [
      GoRoute(
        path: '/activity',
        builder: (_, _) => widget.mobile
            ? MobileActivityScreen(
                historyLoader: (_) async => _etaTransactions(),
              )
            : ActivityScreen(historyLoader: (_) async => _etaTransactions()),
      ),
      GoRoute(path: '/home', builder: (_, _) => const SizedBox.shrink()),
    ],
  );
  @override
  Widget build(BuildContext context) => Router.withConfig(config: _router);
  @override
  void dispose() {
    _router.dispose();
    super.dispose();
  }
}

Widget buildDesktopZeroValueActivityUseCase(BuildContext context) =>
    _buildDesktopZeroValueUseCase();

Widget buildDesktopZeroValueReceiptUseCase(BuildContext context) =>
    _buildDesktopZeroValueUseCase(receiptKind: 'received');

Widget buildDesktopZeroValueSendUseCase(BuildContext context) =>
    _buildDesktopZeroValueUseCase(receiptKind: 'sent');

Widget _buildDesktopZeroValueUseCase({String? receiptKind}) {
  final tx = receiptKind == null ? null : _zeroValueTx(receiptKind);
  return _buildDesktopHomeUseCase(
    accountState: _accountsDesignState,
    syncState: _homeSyncedState(
      orchardBalance: BigInt.from(14_323_000_000),
      recentTransactions: _zeroValueActivity(),
    ),
    migrationCta: const IronwoodHomeMigrationCtaState.hidden(),
    receiptArgs: tx == null
        ? null
        : ActivityTransactionStatusArgs(
            txidHex: tx.txidHex,
            txKind: tx.txKind,
            initialTransaction: tx,
            initialDetail: _zeroValueDetail(tx),
          ),
  );
}

Widget buildDesktopHomeIronwoodMigrationInProgressUseCase(
  BuildContext context,
) {
  final status = _previewMigrationStatus(
    kIronwoodMigrationBroadcastScheduledPhase,
    activeRunId: 'preview-run',
    parts: [
      rust_sync.MigrationPartStatus(
        partIndex: 0,
        valueZatoshi: BigInt.from(10_000_000_000),
        state: rust_sync.MigrationPartState.scheduled,
        confirmationCount: 0,
        confirmationTarget: 3,
      ),
    ],
  );
  return _buildDesktopHomeUseCase(
    accountState: _accountsDesignState,
    syncState: _homeSyncedState(
      orchardBalance: BigInt.from(10_221_000_000),
      ironwoodBalance: BigInt.from(4_011_000_000),
      transparentBalance: BigInt.from(1_412_000_000),
      canShieldTransparentBalance: true,
      recentTransactions: [_homeTx(1), _homeTx(2), _homeTx(3)],
    ),
    migrationCta: IronwoodHomeMigrationCtaState.resume(
      network: 'main',
      accountUuid: _accountsDesignState.activeAccountUuid!,
      status: status,
    ),
    zecUsdPrice: 1200.12 / 40.11,
  );
}

Widget buildDesktopHomeIronwoodMigrationUpgradeStoppedUseCase(
  BuildContext context,
) {
  final status = _previewMigrationStatus(
    kIronwoodMigrationStoppedByUpgradePhase,
  );
  return _buildDesktopHomeUseCase(
    accountState: _accountsDesignState,
    syncState: _homeSyncedState(
      orchardBalance: BigInt.from(340_000_000),
      ironwoodBalance: BigInt.from(210_000_000),
      recentTransactions: [_homeTx(1), _homeTx(2), _homeTx(3)],
    ),
    migrationCta: IronwoodHomeMigrationCtaState.stopped(
      network: 'main',
      accountUuid: _accountsDesignState.activeAccountUuid!,
      status: status,
    ),
    zecUsdPrice: 1200.12 / 40.11,
  );
}

Widget buildDesktopHomeSidebarCompactBalancesUseCase(BuildContext context) {
  final status = _previewMigrationStatus(
    kIronwoodMigrationBroadcastScheduledPhase,
    activeRunId: 'preview-sidebar-compact-balances',
  );
  return _buildDesktopHomeUseCase(
    accountState: _accountsDesignState,
    syncState: _homeSyncedState(
      orchardBalance: BigInt.from(1_234_567_890_000),
      ironwoodBalance: BigInt.from(5_240_000_000),
    ),
    migrationCta: IronwoodHomeMigrationCtaState.resume(
      network: 'main',
      accountUuid: _accountsDesignState.activeAccountUuid!,
      status: status,
    ),
  );
}

Widget buildDesktopHomeSidebarSyncNetworkErrorUseCase(BuildContext context) {
  return _buildDesktopHomeUseCase(
    accountState: _accountsDesignState,
    syncState: SyncState(
      accountUuid: _accountsDesignState.activeAccountUuid,
      hasAccountScopedData: true,
      failure: const SyncFailure(
        kind: SyncFailureKind.network,
        rawMessage: 'network failed',
      ),
    ),
    migrationCta: const IronwoodHomeMigrationCtaState.hidden(),
  );
}

Widget buildDesktopHomeCheckingUseCase(BuildContext context) {
  return _buildDesktopHomeUseCase(
    accountState: _accountsDesignState,
    syncState: _homeCheckingSyncState(),
    migrationCta: const IronwoodHomeMigrationCtaState.hidden(),
    networkPrivacyState: const NetworkPrivacyState.off(),
    zecUsdPrice: 70,
  );
}

Widget buildMobileHomeCheckingUseCase(BuildContext context) {
  return _buildMobileHomeUseCase(
    accountState: _accountsDesignState,
    syncState: _homeCheckingSyncState(),
    networkPrivacyState: const NetworkPrivacyState.off(),
    constrainToPreviewFrame: false,
  );
}

SyncState _homeCheckingSyncState() =>
    _homeSyncedState(
      orchardBalance: BigInt.from(14_312_000_000),
      recentTransactions: [_homeTx(1), _homeTx(2)],
    ).copyWith(
      isSyncing: true,
      isSyncComplete: false,
      phase: 'scan',
      remainingScanBlocks: 250,
      pendingScanStartHeight: 3_427_894,
      lastSyncStartedAt: DateTime.utc(2026, 10, 12),
      checking: const SyncCheckingProgress(
        cycle: 1,
        percentage: 0.75,
        displayTargetPercentage: 0.75,
      ),
    );

const _previewTorConnecting = NetworkPrivacyState(
  torEnabled: true,
  status: NetworkPrivacyConnectionStatus.connecting,
);

const _previewTorFailed = NetworkPrivacyState(
  torEnabled: true,
  status: NetworkPrivacyConnectionStatus.failed,
  error: 'Preview Tor bootstrap failure',
);

/// A sync that has started but has not heard from Rust yet: the preflight
/// window the status row spends on "Connecting to Tor…" while the first
/// lightwalletd connection over Tor is still being made.
SyncState _homeTorConnectingSyncState() => _homeSyncedState(
  orchardBalance: BigInt.from(14_223_000_000),
  recentTransactions: [_homeTx(1), _homeTx(2)],
).copyWith(isSyncing: true, phase: kSyncPhasePreflight, percentage: 0.01);

SyncState _homeTorFailedSyncState() =>
    _homeSyncedState(
      orchardBalance: BigInt.from(14_223_000_000),
      recentTransactions: [_homeTx(1), _homeTx(2)],
    ).copyWith(
      failure: classifySyncFailure(
        'network: network privacy blocked lightwalletd: Tor connection failed',
      ),
    );

Widget buildDesktopHomeTorConnectingUseCase(BuildContext context) {
  return _buildDesktopHomeUseCase(
    accountState: _accountsDesignState,
    syncState: _homeTorConnectingSyncState(),
    migrationCta: const IronwoodHomeMigrationCtaState.hidden(),
    networkPrivacyState: _previewTorConnecting,
  );
}

Widget buildDesktopHomeTorFailedUseCase(BuildContext context) {
  return _buildDesktopHomeUseCase(
    accountState: _accountsDesignState,
    syncState: _homeTorFailedSyncState(),
    migrationCta: const IronwoodHomeMigrationCtaState.hidden(),
    networkPrivacyState: _previewTorFailed,
  );
}

Widget buildMobileHomeTorConnectingUseCase(BuildContext context) {
  return _buildMobileHomeUseCase(
    accountState: _accountsDesignState,
    syncState: _homeTorConnectingSyncState(),
    networkPrivacyState: _previewTorConnecting,
  );
}

Widget buildMobileHomeTorFailedUseCase(BuildContext context) {
  return _buildMobileHomeUseCase(
    accountState: _accountsDesignState,
    syncState: _homeTorFailedSyncState(),
    networkPrivacyState: _previewTorFailed,
  );
}

Widget buildIronwoodMigrationIntroUseCase(BuildContext context) {
  return _buildIronwoodMigrationUseCase(
    initialLocation: '/migration/intro',
    step: IronwoodMigrationFlowStep.intro,
    data: _ironwoodMigrationFlowData(zatoshi: BigInt.from(14_223_000_000)),
  );
}

Widget buildIronwoodMigrationHowItWorksUseCase(BuildContext context) {
  return _buildIronwoodMigrationUseCase(
    initialLocation: '/migration/how-it-works',
    step: IronwoodMigrationFlowStep.howItWorks,
    data: _ironwoodMigrationFlowData(zatoshi: BigInt.from(14_232_000_000)),
  );
}

Widget buildIronwoodMigrationWhatToExpectUseCase(BuildContext context) {
  return _buildIronwoodMigrationUseCase(
    initialLocation: '/migration/what-to-expect',
    step: IronwoodMigrationFlowStep.whatToExpect,
    data: _ironwoodMigrationFlowData(zatoshi: BigInt.from(14_232_000_000)),
  );
}

Widget buildIronwoodMigrationOptionsUseCase(BuildContext context) {
  return _buildIronwoodMigrationUseCase(
    initialLocation: '/migration/options',
    step: IronwoodMigrationFlowStep.options,
    data: _ironwoodMigrationFlowData(zatoshi: BigInt.from(14_224_000_000)),
  );
}

Widget buildIronwoodMigrationPrivateReviewUseCase(BuildContext context) {
  return _buildIronwoodMigrationUseCase(
    initialLocation: '/migration/private/review',
    step: IronwoodMigrationFlowStep.review,
    data: _ironwoodMigrationFlowData(zatoshi: BigInt.from(14_224_000_000)),
  );
}

Widget buildIronwoodMigrationUpgradeStoppedUseCase(BuildContext context) {
  return _buildIronwoodMigrationUseCase(
    initialLocation: '/migration/private/status',
    step: IronwoodMigrationFlowStep.review,
    data: _ironwoodMigrationFlowData(zatoshi: BigInt.from(10_000_000_000)),
    previewStatus: _previewPostPrepareStatus(
      phase: kIronwoodMigrationStoppedByUpgradePhase,
      parts: _previewPostPrepareParts(completedNoteCount: 1),
    ),
  );
}

Widget buildIronwoodMigrationImmediateReviewUseCase(BuildContext context) {
  return _buildIronwoodMigrationUseCase(
    initialLocation: '/migration/immediate/review',
    step: IronwoodMigrationFlowStep.immediateReview,
    data: _ironwoodMigrationFlowData(zatoshi: BigInt.from(14_224_000_000)),
    previewImmediatePlan: _previewMobileImmediateMigrationPlan(),
  );
}

Widget buildIronwoodMigrationImmediateKeystoneRequestUseCase(
  BuildContext context,
) {
  return _buildIronwoodMigrationUseCase(
    initialLocation: '/migration/immediate/keystone/sign',
    step: IronwoodMigrationFlowStep.immediateReview,
    data: _ironwoodMigrationFlowData(zatoshi: BigInt.from(14_224_000_000)),
    previewImmediatePlan: _previewMobileImmediateMigrationPlan(),
  );
}

Widget buildIronwoodMigrationImmediateKeystoneScannerUseCase(
  BuildContext context,
) {
  return _buildIronwoodMigrationUseCase(
    initialLocation: '/migration/immediate/keystone/sign',
    step: IronwoodMigrationFlowStep.immediateReview,
    data: _ironwoodMigrationFlowData(zatoshi: BigInt.from(14_224_000_000)),
    previewImmediatePlan: _previewMobileImmediateMigrationPlan(),
    previewImmediateKeystoneScanner: true,
  );
}

Widget buildIronwoodMigrationPrivateKeystoneRequestUseCase(
  BuildContext context,
) {
  return _buildIronwoodMigrationUseCase(
    initialLocation: '/migration/private/keystone/sign',
    step: IronwoodMigrationFlowStep.review,
    data: _ironwoodMigrationFlowData(zatoshi: BigInt.from(14_224_000_000)),
    isHardware: true,
  );
}

Widget buildIronwoodMigrationAnalyzingUseCase(BuildContext context) {
  return _buildIronwoodMigrationUseCase(
    initialLocation: '/migration/private/review',
    step: IronwoodMigrationFlowStep.review,
    data: _ironwoodMigrationFlowData(zatoshi: BigInt.from(14_224_000_000)),
    reviewPreviewStage: IronwoodMigrationReviewPreviewStage.analyzing,
  );
}

Widget buildIronwoodMigrationShuffleReviewUseCase(BuildContext context) {
  return _buildIronwoodMigrationUseCase(
    initialLocation: '/migration/private/review',
    step: IronwoodMigrationFlowStep.review,
    data: _ironwoodMigrationFlowData(zatoshi: BigInt.from(14_224_000_000)),
    reviewPreviewStage: IronwoodMigrationReviewPreviewStage.review,
  );
}

Widget buildIronwoodMigrationPrivateStatusWaitingUseCase(BuildContext context) {
  return _buildIronwoodMigrationUseCase(
    initialLocation: '/migration/private/status',
    step: IronwoodMigrationFlowStep.review,
    data: _ironwoodMigrationFlowData(zatoshi: BigInt.from(14_224_000_000)),
    previewStatus: _previewPrivateMigrationStatus(),
  );
}

Widget buildIronwoodMigrationPrivateStatusMigratingUseCase(
  BuildContext context,
) {
  return _buildIronwoodMigrationUseCase(
    initialLocation: '/migration/private/status',
    step: IronwoodMigrationFlowStep.review,
    data: _ironwoodMigrationFlowData(zatoshi: BigInt.from(14_223_000_000)),
    previewStatus: _previewPrivateMigrationTransferStatus(),
  );
}

Widget buildIronwoodMigrationPrivateStatusNeedsInputUseCase(
  BuildContext context,
) {
  return _buildIronwoodMigrationUseCase(
    initialLocation: '/migration/private/status',
    step: IronwoodMigrationFlowStep.review,
    data: _ironwoodMigrationFlowData(zatoshi: BigInt.from(14_223_000_000)),
    previewStatus: _previewPrivateMigrationNeedsInputStatus(),
    isHardware: true,
  );
}

Widget buildIronwoodMigrationPostPrepareWaitingUseCase(BuildContext context) {
  return _buildIronwoodMigrationUseCase(
    initialLocation: '/migration/private/status',
    step: IronwoodMigrationFlowStep.review,
    data: _ironwoodMigrationFlowData(zatoshi: BigInt.from(10_000_000_000)),
    previewStatus: _previewPostPrepareWaitingStatus(),
  );
}

Widget buildIronwoodMigrationScheduleUseCase(BuildContext context) {
  return _buildIronwoodMigrationUseCase(
    initialLocation: '/migration/private/schedule',
    step: IronwoodMigrationFlowStep.review,
    data: _ironwoodMigrationFlowData(zatoshi: BigInt.from(10_000_000_000)),
    previewStatus: _previewMigrationScheduleStatus(),
  );
}

Widget buildIronwoodMigrationPreparationScheduleUseCase(BuildContext context) {
  return _buildIronwoodMigrationUseCase(
    initialLocation: '/migration/private/preparation-schedule',
    step: IronwoodMigrationFlowStep.review,
    data: _ironwoodMigrationFlowData(zatoshi: BigInt.from(10_000_000_000)),
    previewStatus: _previewPrivateMigrationStatus(),
  );
}

Widget buildIronwoodMigrationPreparationScheduleLargeTextUseCase(
  BuildContext context,
) {
  return MediaQuery(
    data: MediaQuery.of(
      context,
    ).copyWith(textScaler: const TextScaler.linear(1.5)),
    child: buildIronwoodMigrationPreparationScheduleUseCase(context),
  );
}

Widget buildIronwoodMigrationManageScheduleUseCase(BuildContext context) {
  return _buildIronwoodMigrationUseCase(
    initialLocation: '/migration/private/schedule',
    step: IronwoodMigrationFlowStep.review,
    data: _ironwoodMigrationFlowData(zatoshi: BigInt.from(10_000_000_000)),
    previewStatus: _previewMigrationScheduleStatus(),
    schedulePreviewOverlay: IronwoodMigrationSchedulePreviewOverlay.manage,
    schedulePreviewCanStop: true,
  );
}

Widget buildIronwoodMigrationImmediateConfirmationUseCase(
  BuildContext context,
) {
  return _buildIronwoodMigrationUseCase(
    initialLocation: '/migration/private/schedule',
    step: IronwoodMigrationFlowStep.review,
    data: _ironwoodMigrationFlowData(zatoshi: BigInt.from(10_000_000_000)),
    previewStatus: _previewMigrationScheduleStatus(),
    schedulePreviewOverlay:
        IronwoodMigrationSchedulePreviewOverlay.immediateConfirmation,
    schedulePreviewImmediatePlan: _previewMobileImmediateMigrationPlan(),
    schedulePreviewCanStop: true,
  );
}

Widget buildIronwoodMigrationStopConfirmationUseCase(BuildContext context) {
  return _buildIronwoodMigrationUseCase(
    initialLocation: '/migration/private/schedule',
    step: IronwoodMigrationFlowStep.review,
    data: _ironwoodMigrationFlowData(zatoshi: BigInt.from(10_000_000_000)),
    previewStatus: _previewMigrationScheduleStatus(),
    schedulePreviewOverlay:
        IronwoodMigrationSchedulePreviewOverlay.stopConfirmation,
    schedulePreviewCanStop: true,
  );
}

Widget buildIronwoodMigrationCompleteUseCase(BuildContext context) {
  return _buildIronwoodMigrationUseCase(
    initialLocation: '/migration/private/status',
    step: IronwoodMigrationFlowStep.review,
    data: _ironwoodMigrationFlowData(zatoshi: BigInt.from(10_000_000_000)),
    previewStatus: _previewPostPrepareStatus(
      phase: kIronwoodMigrationCompletePhase,
      parts: _previewPostPrepareParts(completedNoteCount: 3),
    ),
  );
}

Widget buildIronwoodMigrationPostPrepareSigningUseCase(BuildContext context) {
  return _buildIronwoodMigrationUseCase(
    initialLocation: '/migration/private/status',
    step: IronwoodMigrationFlowStep.review,
    data: _ironwoodMigrationFlowData(zatoshi: BigInt.from(10_000_000_000)),
    previewStatus: _previewPostPrepareSigningStatus(),
    isHardware: true,
  );
}

Widget buildIronwoodMigrationPostPrepareProgressedUseCase(
  BuildContext context,
) {
  return _buildIronwoodMigrationUseCase(
    initialLocation: '/migration/private/status',
    step: IronwoodMigrationFlowStep.review,
    data: _ironwoodMigrationFlowData(zatoshi: BigInt.from(10_000_000_000)),
    previewStatus: _previewPostPrepareProgressedStatus(),
  );
}

Widget buildIronwoodMigrationPostPrepareActiveUseCase(BuildContext context) {
  return _buildIronwoodMigrationUseCase(
    initialLocation: '/migration/private/status',
    step: IronwoodMigrationFlowStep.review,
    data: _ironwoodMigrationFlowData(zatoshi: BigInt.from(10_000_000_000)),
    previewStatus: _previewPostPrepareActiveStatus(),
  );
}

Widget buildMobileIronwoodMigrationIntroUseCase(BuildContext context) {
  return _buildMobileIronwoodMigrationUseCase(
    step: MobileIronwoodMigrationStep.intro,
  );
}

Widget buildMobileIronwoodMigrationHowItWorksUseCase(BuildContext context) {
  return _buildMobileIronwoodMigrationUseCase(
    step: MobileIronwoodMigrationStep.howItWorks,
  );
}

Widget buildMobileIronwoodMigrationOptionsUseCase(BuildContext context) {
  return _buildMobileIronwoodMigrationUseCase(
    step: MobileIronwoodMigrationStep.options,
  );
}

Widget buildMobileIronwoodMigrationAndroidOptionsUseCase(BuildContext context) {
  return _buildMobileIronwoodMigrationUseCase(
    step: MobileIronwoodMigrationStep.options,
    privateMigrationSupported: false,
  );
}

Widget buildMobileIronwoodMigrationFastReviewUseCase(BuildContext context) {
  return _buildMobileIronwoodMigrationUseCase(
    step: MobileIronwoodMigrationStep.fastReview,
    previewImmediatePlan: _previewMobileImmediateMigrationPlan(),
  );
}

Widget buildMobileIronwoodMigrationNotificationsPromptUseCase(
  BuildContext context,
) {
  return _buildMobileIronwoodMigrationPreviewSurfaceUseCase(
    MobileIronwoodMigrationPreviewSurface.notificationsPrompt,
  );
}

Widget buildMobileIronwoodMigrationNotificationsConfirmationUseCase(
  BuildContext context,
) {
  return _buildMobileIronwoodMigrationPreviewSurfaceUseCase(
    MobileIronwoodMigrationPreviewSurface.notificationsConfirmation,
  );
}

Widget buildMobileIronwoodMigrationStartLoadingUseCase(BuildContext context) {
  return _buildMobileIronwoodMigrationPreviewSurfaceUseCase(
    MobileIronwoodMigrationPreviewSurface.migrationStartLoading,
  );
}

Widget buildMobileIronwoodMigrationStartKeystoneReadyUseCase(
  BuildContext context,
) {
  return _buildMobileIronwoodMigrationPreviewSurfaceUseCase(
    MobileIronwoodMigrationPreviewSurface.migrationStartKeystoneReady,
  );
}

Widget buildMobileIronwoodMigrationPreparationActiveUseCase(
  BuildContext context,
) {
  return _buildMobileIronwoodMigrationPreviewSurfaceUseCase(
    MobileIronwoodMigrationPreviewSurface.preparationActive,
  );
}

Widget buildMobileIronwoodMigrationPreparationPausedUseCase(
  BuildContext context,
) {
  return _buildMobileIronwoodMigrationPreviewSurfaceUseCase(
    MobileIronwoodMigrationPreviewSurface.preparationPaused,
  );
}

Widget buildMobileIronwoodMigrationPreparationPausedKeystoneUseCase(
  BuildContext context,
) {
  return _buildMobileIronwoodMigrationPreviewSurfaceUseCase(
    MobileIronwoodMigrationPreviewSurface.preparationPausedKeystone,
  );
}

Widget buildMobileIronwoodMigrationPreparationSyncingUseCase(
  BuildContext context,
) {
  return _buildMobileIronwoodMigrationPreviewSurfaceUseCase(
    MobileIronwoodMigrationPreviewSurface.preparationSyncing,
  );
}

Widget buildMobileIronwoodMigrationSyncingUseCase(BuildContext context) {
  return _buildMobileIronwoodMigrationPreviewSurfaceUseCase(
    MobileIronwoodMigrationPreviewSurface.syncing,
  );
}

Widget buildMobileIronwoodMigrationPreparationCompleteUseCase(
  BuildContext context,
) {
  return _buildMobileIronwoodMigrationPreviewSurfaceUseCase(
    MobileIronwoodMigrationPreviewSurface.preparationCompleteModal,
  );
}

Widget buildMobileIronwoodMigrationPreparationCompleteCaptureUseCase(
  BuildContext context,
) {
  return MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: true),
    child: _buildMobileIronwoodMigrationPreviewSurfaceUseCase(
      MobileIronwoodMigrationPreviewSurface.preparationCompleteModal,
    ),
  );
}

Widget buildMobileIronwoodMigrationWaitingNotificationsOnUseCase(
  BuildContext context,
) {
  return _buildMobileIronwoodMigrationPreviewSurfaceUseCase(
    MobileIronwoodMigrationPreviewSurface.migrationWaitingNotificationsOn,
  );
}

Widget buildMobileIronwoodMigrationWaitingNotificationsOffUseCase(
  BuildContext context,
) {
  return _buildMobileIronwoodMigrationPreviewSurfaceUseCase(
    MobileIronwoodMigrationPreviewSurface.migrationWaitingNotificationsOff,
  );
}

Widget buildMobileIronwoodMigrationNeedsInputUseCase(BuildContext context) {
  return MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: false),
    child: _buildMobileIronwoodMigrationPreviewSurfaceUseCase(
      MobileIronwoodMigrationPreviewSurface.migrationNeedsInput,
    ),
  );
}

Widget buildMobileIronwoodMigrationKeystoneSignAllUseCase(
  BuildContext context,
) {
  return _buildMobileIronwoodMigrationPreviewSurfaceUseCase(
    MobileIronwoodMigrationPreviewSurface.migrationKeystoneSignAll,
  );
}

Widget buildMobileIronwoodMigrationBroadcastingUseCase(BuildContext context) {
  return _buildMobileIronwoodMigrationPreviewSurfaceUseCase(
    MobileIronwoodMigrationPreviewSurface.migrationBroadcasting,
  );
}

Widget buildMobileIronwoodMigrationScheduleUseCase(BuildContext context) {
  return _buildMobileIronwoodMigrationScheduleUseCase(preparation: false);
}

Widget buildMobileIronwoodMigrationSchedulePendingUseCase(
  BuildContext context,
) {
  return _buildMobileIronwoodMigrationScheduleUseCase(
    preparation: false,
    status: _previewMigrationSchedulePendingStatus(),
  );
}

Widget buildMobileIronwoodMigrationPreparationScheduleUseCase(
  BuildContext context,
) {
  return _buildMobileIronwoodMigrationScheduleUseCase(preparation: true);
}

Widget _buildMobileIronwoodMigrationScheduleUseCase({
  required bool preparation,
  rust_sync.MigrationStatus? status,
}) {
  final accountState = _ironwoodMigrationAccountState();
  final resolvedStatus =
      status ??
      (preparation
          ? _previewPrivateMigrationStatus()
          : _previewMigrationScheduleStatus());
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(_homeBootstrap(accountState)),
      accountProvider.overrideWith(() => _PreviewAccountNotifier(accountState)),
      syncProvider.overrideWith(
        () => _PreviewSyncNotifier(
          accountState.activeAccountUuid,
          initialState: SyncState(
            accountUuid: accountState.activeAccountUuid,
            hasAccountScopedData: true,
            scannedHeight: 3_000_000,
            chainTipHeight: 3_000_000,
          ),
        ),
      ),
    ],
    child: _MobilePreviewFrame(
      child: _MobileMigrationScheduleHarness(
        preparation: preparation,
        status: resolvedStatus,
      ),
    ),
  );
}

Widget buildMobileIronwoodMigrationCompleteUseCase(BuildContext context) {
  return _buildMobileIronwoodMigrationPreviewSurfaceUseCase(
    MobileIronwoodMigrationPreviewSurface.migrationComplete,
  );
}

Widget buildMobileIronwoodMigrationHomeAttentionUseCase(BuildContext context) {
  return _buildMobileIronwoodMigrationPreviewSurfaceUseCase(
    MobileIronwoodMigrationPreviewSurface.homeAttention,
  );
}

Widget buildMobileIronwoodMigrationHomeAttentionModalUseCase(
  BuildContext context,
) {
  return _buildMobileIronwoodMigrationPreviewSurfaceUseCase(
    MobileIronwoodMigrationPreviewSurface.homeAttentionModal,
  );
}

Widget buildMobileIronwoodMigrationUpgradeStoppedUseCase(BuildContext context) {
  return _buildMobileIronwoodMigrationPreviewSurfaceUseCase(
    MobileIronwoodMigrationPreviewSurface.migrationUpgradeStopped,
  );
}

Widget buildMobileIronwoodMigrationHomeUpgradeStoppedUseCase(
  BuildContext context,
) {
  return _buildMobileIronwoodMigrationPreviewSurfaceUseCase(
    MobileIronwoodMigrationPreviewSurface.homeAttentionUpgradeStopped,
  );
}

Widget buildMobileIronwoodMigrationHomeUpgradeStoppedModalUseCase(
  BuildContext context,
) {
  return _buildMobileIronwoodMigrationPreviewSurfaceUseCase(
    MobileIronwoodMigrationPreviewSurface.homeAttentionUpgradeStoppedModal,
  );
}

Widget buildMobileIronwoodMigrationKeystoneHelpUseCase(BuildContext context) {
  return _buildMobileIronwoodMigrationPreviewSurfaceUseCase(
    MobileIronwoodMigrationPreviewSurface.keystoneScanHelp,
  );
}

Widget buildMobileIronwoodMigrationKeystoneLoadingUseCase(
  BuildContext context,
) {
  return _buildMobileIronwoodMigrationKeystoneSigningUseCase(
    MobileIronwoodKeystoneSigningViewState.loading,
  );
}

Widget buildMobileIronwoodMigrationKeystoneReadyUseCase(BuildContext context) {
  return _buildMobileIronwoodMigrationKeystoneSigningUseCase(
    MobileIronwoodKeystoneSigningViewState.ready,
  );
}

/// A request that fits one Keystone round: no round badge, only the
/// transaction count.
Widget buildMobileIronwoodMigrationKeystoneReadySingleRoundUseCase(
  BuildContext context,
) {
  return _buildMobileIronwoodMigrationKeystoneSigningUseCase(
    MobileIronwoodKeystoneSigningViewState.ready,
    multiRound: false,
  );
}

Widget buildMobileIronwoodMigrationKeystoneScannerUseCase(
  BuildContext context,
) {
  return _buildMobileIronwoodMigrationKeystoneSigningUseCase(
    MobileIronwoodKeystoneSigningViewState.scanner,
  );
}

Widget _buildMobileIronwoodMigrationKeystoneSigningUseCase(
  MobileIronwoodKeystoneSigningViewState state, {
  bool multiRound = true,
}) {
  // Production only knows the round split and message count once the request
  // is encoded, so the loading state carries neither.
  final loading = state == MobileIronwoodKeystoneSigningViewState.loading;
  return SizedBox(
    width: 393,
    height: 852,
    child: MediaQuery(
      data: const MediaQueryData(
        size: Size(393, 852),
        viewPadding: EdgeInsets.only(top: 55),
      ),
      child: MobileIronwoodKeystoneSigningView(
        state: state,
        round: MobileIronwoodKeystoneSigningRound.denominationSplit,
        // A multi-round request: the badge and the per-round transaction count
        // are the states that need previewing.
        signingRoundLabel: loading || !multiRound ? null : 'Round 1 of 2',
        signingMessageCountLabel: loading
            ? null
            : multiRound
            ? 'Signs 26 of 51 transactions'
            : 'Signs 51 transactions',
        // Mid-scan so the viewfinder-width progress bar and its numeric
        // readout are visible in the scanner preview.
        scanProgress: state == MobileIronwoodKeystoneSigningViewState.scanner
            ? 0.42
            : null,
        qrParts: keystonePreviewUrParts(),
        qrBuilder: (size) => KeystonePcztQrStage(
          phase: KeystonePcztQrStagePhase.ready,
          urParts: keystonePreviewUrParts(),
          error: null,
          size: size,
        ),
        camera: const _KeystoneMigrationCameraPreview(),
        onNext: () {},
        onCancel: () {},
        onToggleFlashlight: () {},
        onShowRequestQr: () {},
        onShowScanHelp: () {},
      ),
    ),
  );
}

class _KeystoneMigrationCameraPreview extends StatelessWidget {
  const _KeystoneMigrationCameraPreview();

  @override
  Widget build(BuildContext context) {
    return const ColoredBox(color: Color(0xFF111111));
  }
}

Widget _buildMobileIronwoodMigrationUseCase({
  required MobileIronwoodMigrationStep step,
  rust_sync.OrchardMigrationImmediatePlan? previewImmediatePlan,
  MobileIronwoodMigrationPreviewSurface? previewSurface,
  bool? privateMigrationSupported,
}) {
  final zatoshi = switch (step) {
    MobileIronwoodMigrationStep.intro => BigInt.from(14_223_000_000),
    MobileIronwoodMigrationStep.howItWorks ||
    MobileIronwoodMigrationStep.options => BigInt.from(14_223_000_000),
    MobileIronwoodMigrationStep.fastReview => BigInt.from(14_224_000_000),
    MobileIronwoodMigrationStep.notifications ||
    MobileIronwoodMigrationStep.preparing ||
    MobileIronwoodMigrationStep.migrating => BigInt.from(14_220_000_000),
  };
  final accountName = switch (step) {
    MobileIronwoodMigrationStep.preparing ||
    MobileIronwoodMigrationStep.migrating => 'Account1',
    _ => 'Username',
  };
  return ProviderScope(
    child: _MobilePreviewFrame(
      // The back scope asks the router whether it can pop.
      child: _PreviewRouterHarness(
        child: MobileIronwoodMigrationFlowScreen(
          step: step,
          previewData: _ironwoodMigrationFlowData(
            zatoshi: zatoshi,
            accountName: accountName,
          ),
          previewPrivatePlan: _previewMobilePrivateMigrationPlan(),
          previewImmediatePlan: previewImmediatePlan,
          previewSurface: previewSurface,
          privateMigrationSupported: privateMigrationSupported,
        ),
      ),
    ),
  );
}

Widget _buildMobileIronwoodMigrationPreviewSurfaceUseCase(
  MobileIronwoodMigrationPreviewSurface surface,
) {
  return _buildMobileIronwoodMigrationUseCase(
    step: MobileIronwoodMigrationStep.migrating,
    previewSurface: surface,
  );
}

Widget _buildAccountsUseCase(
  AccountState accountState, {
  String? initialOpenMenuAccountUuid,
  String? initialModalAccountUuid,
  AccountsScreenInitialModal? initialModal,
}) {
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(_accountsBootstrap(accountState)),
      accountProvider.overrideWith(() => _PreviewAccountNotifier(accountState)),
      syncProvider.overrideWith(
        () => _PreviewSyncNotifier(accountState.activeAccountUuid),
      ),
      paymentLinkUnsharedFundedCountProvider.overrideWith((ref, _) async => 0),
    ],
    child: _AccountsHarness(
      initialOpenMenuAccountUuid: initialOpenMenuAccountUuid,
      initialModalAccountUuid: initialModalAccountUuid,
      initialModal: initialModal,
    ),
  );
}

Widget _buildUtilityUseCase(String initialLocation, AccountState accountState) {
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(
        _utilityBootstrap(initialLocation, accountState),
      ),
      accountProvider.overrideWith(() => _PreviewAccountNotifier(accountState)),
      syncProvider.overrideWith(
        () => _PreviewSyncNotifier(accountState.activeAccountUuid),
      ),
    ],
    child: _UtilityHarness(initialLocation: initialLocation),
  );
}

Widget buildMobileHomeVotingHiddenUseCase(BuildContext context) =>
    buildMobileHomeDefaultUseCase(context, votingVisible: false);

Widget _buildMobileHomeUseCase({
  List<SwapActivityRowItem> swapRows = const [],
  bool adaptive = false,
  bool sidebarLocked = false,
  NativeMobileNavigationGeometry? geometryService,
  String initialLocation = '/home',
  Widget? previewChild,
  Map<String, ActivityEta>? etaLabels,
  bool setupPreview = false,
  bool inheritWalletState = false,
  bool shieldFlow = false,
  bool keystoneShieldPreview = false,
  bool ledgerShieldPreview = false,
  bool votingVisible = true,
  required AccountState accountState,
  required SyncState syncState,
  bool openAccountsSheet = false,
  IronwoodHomeMigrationCtaState migrationCta =
      const IronwoodHomeMigrationCtaState.hidden(),
  ZecMarketData marketData = const ZecMarketData(
    usdPrice: 70,
    change24hPct: 13.12,
  ),
  bool swapEnabled = true,
  bool constrainToPreviewFrame = true,
  GiftCardActivityIndex giftCardActivityIndex = GiftCardActivityIndex.empty,
  NetworkPrivacyState? networkPrivacyState,
  Map<String, ReceivedSpendableWait>? receivedSpendableWaits,
  bool quantumSafe = false,
  List<Override> overrides = const [],
}) {
  final harness = _MobileHomeHarness(
    adaptive: adaptive,
    initialLocation: initialLocation,
    openAccountsSheet: openAccountsSheet,
    shieldFlow: shieldFlow,
    keystoneShieldPreview: keystoneShieldPreview,
    ledgerShieldPreview: ledgerShieldPreview,
  );
  return ProviderScope(
    overrides: [
      ...overrides,
      if (quantumSafe && accountState.activeAccount?.isKeystone == true) ...[
        bonsaiHardwareEnabledProvider.overrideWithValue(true),
        bonsaiReceiveAddressProvider.overrideWith2(
          _HomeMissingKeystoneKeys.new,
        ),
      ],
      postQuantumActiveProvider.overrideWithValue(quantumSafe),
      if (receivedSpendableWaits != null)
        activeReceivedSpendableWaitsProvider.overrideWithValue(
          receivedSpendableWaits,
        ),
      if (sidebarLocked)
        externalActionGuardProvider.overrideWith(
          _PreviewLockedNavigationGuard.new,
        ),
      if (adaptive) syncDisplayWholePercentageProvider.overrideWithValue(4),
      if (geometryService != null || shieldFlow)
        mobileNavigationGeometryServiceProvider.overrideWithValue(
          geometryService ?? _PreviewMobileGeometry(null),
        ),
      if (etaLabels != null) ...[
        activityEtaLabelsProvider.overrideWithValue(etaLabels),
        activityPendingFallbackLabelProvider.overrideWithValue(
          ActivityPendingFallback.waitingForConnection,
        ),
        swapActivityRecordsProvider.overrideWith((ref, account) async => []),
      ],
      votingHomeEntryVisibleProvider.overrideWithValue(votingVisible),
      votingHomeRefreshActionProvider.overrideWithValue(() async {}),
      if (networkPrivacyState != null)
        networkPrivacyProvider.overrideWith(
          () => _PreviewNetworkPrivacyNotifier(networkPrivacyState),
        ),
      appBootstrapProvider.overrideWithValue(_homeBootstrap(accountState)),
      if (!inheritWalletState)
        accountProvider.overrideWith(
          () => setupPreview
              ? _PreviewSetupAccountNotifier(accountState)
              : _PreviewAccountNotifier(accountState),
        ),
      if (setupPreview && !inheritWalletState) ...[
        appSecurityProvider.overrideWith(_PreviewBackupSecurityNotifier.new),
        biometricUnlockProvider.overrideWith(
          () => _PreviewBiometricUnlockNotifier(
            const BiometricUnlockState(
              availability: BiometricAvailability.unavailable,
              enabled: false,
            ),
          ),
        ),
      ],
      receiveAddressServiceProvider.overrideWithValue(
        const _PreviewReceiveAddressService(),
      ),
      if (!inheritWalletState)
        syncProvider.overrideWith(
          () => shieldFlow
              ? _PreviewShieldSyncNotifier(
                  accountState.activeAccountUuid,
                  initialState: syncState,
                )
              : _PreviewSyncNotifier(
                  accountState.activeAccountUuid,
                  initialState: syncState,
                ),
        ),
      if (shieldFlow)
        softwareTransparentShieldRunnerProvider.overrideWith((providerRef) {
          Timer? timer;
          providerRef.onDispose(() => timer?.cancel());
          return ({
            required ref,
            required accountUuid,
            logContext = 'preview',
          }) async {
            final ready = Completer<void>();
            timer = Timer(const Duration(milliseconds: 4400), ready.complete);
            await ready.future;
            final amount = BigInt.from(1411990000);
            (ref.read(syncProvider.notifier) as _PreviewShieldSyncNotifier)
                .finishShielding(amount);
            return rust_sync.ShieldTransparentResult(
              txids: 'visual-preview',
              status: 'broadcasted',
              broadcastedCount: 1,
              totalCount: 1,
              feeZatoshi: BigInt.from(10000),
              shieldedZatoshi: amount,
            );
          };
        }),
      privacyModeProvider.overrideWith(_PreviewPrivacyModeNotifier.new),
      zecMarketDataSourceProvider.overrideWithValue(
        _PreviewZecMarketDataSource(marketData),
      ),
      zecHomeUsdUnitPriceProvider.overrideWithValue(marketData.usdPrice),
      zecPriceChange24hPctProvider.overrideWithValue(marketData.change24hPct),
      swapFeatureEnabledProvider.overrideWithValue(swapEnabled),
      swapActivityRowItemsProvider.overrideWith((ref, accountUuid) async {
        return swapRows;
      }),
      if (!inheritWalletState)
        giftCardActivityIndexProvider.overrideWith(
          (ref, accountUuid) async => giftCardActivityIndex,
        ),
      ironwoodHomeMigrationCtaProvider.overrideWith((ref) async {
        return migrationCta;
      }),
      ironwoodHomeMigrationPresentationProvider.overrideWithValue(migrationCta),
    ],
    child: shieldFlow
        ? _ShieldMotionPreview(child: harness)
        : _MobilePreviewFrame(
            constrainToDesignSize: constrainToPreviewFrame,
            preserveWindowPadding: adaptive,
            child: previewChild ?? harness,
          ),
  );
}

class _ShieldMotionPreview extends StatelessWidget {
  const _ShieldMotionPreview({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: false),
    child: child,
  );
}

Widget buildDesktopVotingPollsUseCase(BuildContext context) =>
    _buildDesktopHomeUseCase(
      accountState: _accountsDesignState,
      syncState: _homeSyncedState(orchardBalance: BigInt.zero),
      migrationCta: const IronwoodHomeMigrationCtaState.hidden(),
      swapEnabled: true,
      previewChild: buildVotingPollsPreviewScope(
        child: const _PreviewRouterHarness(
          path: '/voting',
          child: VotingPollsScreen(),
        ),
      ),
    );

/// Home, or [child] in its place, with a synced software account. With
/// [saplingOnly] that is all it holds.
Widget buildHomeCaptureScope({
  Widget? child,
  bool leavesOrchard = false,
  BigInt? saplingOnly,
  List<Override> overrides = const [],
}) {
  final sync = _homeSyncedState(
    saplingBalance: saplingOnly,
    orchardBalance: leavesOrchard ? BigInt.from(14_323_000_000) : null,
    ironwoodBalance: leavesOrchard || saplingOnly != null
        ? null
        : BigInt.from(1_250_000_000),
    recentTransactions: [_homeTx(1), _homeTx(2), _homeTx(3)],
  );
  final migrationCta = leavesOrchard
      ? IronwoodHomeMigrationCtaState.start(
          network: 'main',
          accountUuid: _accountsDesignState.activeAccountUuid!,
          status: _previewMigrationStatus(kIronwoodMigrationReadyPhase),
        )
      : const IronwoodHomeMigrationCtaState.hidden();
  return kAppFormFactor == AppFormFactor.mobile
      ? _buildMobileHomeUseCase(
          accountState: _accountsDesignState,
          syncState: sync,
          migrationCta: migrationCta,
          votingVisible: false,
          previewChild: child,
          overrides: overrides,
        )
      : _buildDesktopHomeUseCase(
          accountState: _accountsDesignState,
          syncState: sync,
          migrationCta: migrationCta,
          swapEnabled: true,
          previewChild: child,
          overrides: overrides,
        );
}

/// Deterministic account/providers for full-screen signing captures.
Widget buildKeystoneSigningCaptureScope({required Widget child}) =>
    _buildDesktopHomeUseCase(
      previewChild: child,
      accountState: _accountsDesignState,
      syncState: _homeSyncedState(orchardBalance: BigInt.from(250000000)),
      migrationCta: const IronwoodHomeMigrationCtaState.hidden(),
    );

Widget _buildDesktopHomeUseCase({
  List<SwapActivityRowItem> swapRows = const [],
  Widget? previewChild,
  Map<String, ActivityEta>? etaLabels,
  required AccountState accountState,
  required SyncState syncState,
  required IronwoodHomeMigrationCtaState migrationCta,
  double zecUsdPrice = 1.20012,
  GiftCardActivityIndex giftCardActivityIndex = GiftCardActivityIndex.empty,
  NetworkPrivacyState? networkPrivacyState,
  ActivityTransactionStatusArgs? receiptArgs,
  bool? privateQueries,
  String initialLocation = '/home',
  bool setupPreview = false,
  Map<String, ReceivedSpendableWait>? receivedSpendableWaits,
  SpendableWait? spendableWait,
  Widget? sendScreen,
  bool quantumSafe = false,
  bool? swapEnabled,
  List<Override> overrides = const [],
}) {
  return ProviderScope(
    overrides: [
      ...overrides,
      if (quantumSafe && accountState.activeAccount?.isKeystone == true) ...[
        bonsaiHardwareEnabledProvider.overrideWithValue(true),
        bonsaiReceiveAddressProvider.overrideWith2(
          _HomeMissingKeystoneKeys.new,
        ),
      ],
      postQuantumActiveProvider.overrideWithValue(quantumSafe),
      if (receivedSpendableWaits != null)
        activeReceivedSpendableWaitsProvider.overrideWithValue(
          receivedSpendableWaits,
        ),
      if (spendableWait != null)
        spendableWaitProvider.overrideWith((ref, accountUuid) => spendableWait),
      if (sendScreen != null)
        zecLiveUsdUnitPriceProvider.overrideWithValue(zecUsdPrice),
      if (privateQueries != null)
        enhancePirProvider.overrideWith(
          () => _PreviewPrivateQueries(privateQueries),
        ),
      if (etaLabels != null) ...[
        activityEtaLabelsProvider.overrideWithValue(etaLabels),
        activityPendingFallbackLabelProvider.overrideWithValue(
          ActivityPendingFallback.waitingForConnection,
        ),
        swapActivityRecordsProvider.overrideWith((ref, account) async => []),
      ],
      if (receiptArgs != null) ...[
        addressBookProvider.overrideWith(_GiftCardPreviewAddressBook.new),
        ownAccountAddressesProvider.overrideWith((ref) async => const {}),
      ],
      if (networkPrivacyState != null)
        networkPrivacyProvider.overrideWith(
          () => _PreviewNetworkPrivacyNotifier(networkPrivacyState),
        ),
      appBootstrapProvider.overrideWithValue(_homeBootstrap(accountState)),
      accountProvider.overrideWith(
        () => setupPreview
            ? _PreviewSetupAccountNotifier(accountState)
            : _PreviewAccountNotifier(accountState),
      ),
      if (setupPreview)
        appSecurityProvider.overrideWith(_PreviewBackupSecurityNotifier.new),
      syncProvider.overrideWith(
        () => _PreviewSyncNotifier(
          accountState.activeAccountUuid,
          initialState: syncState,
        ),
      ),
      privacyModeProvider.overrideWith(_PreviewPrivacyModeNotifier.new),
      zecMarketDataSourceProvider.overrideWithValue(
        _PreviewZecMarketDataSource(
          ZecMarketData(usdPrice: zecUsdPrice, change24hPct: 13.12),
        ),
      ),
      zecHomeUsdUnitPriceProvider.overrideWithValue(zecUsdPrice),
      zecPriceChange24hPctProvider.overrideWithValue(13.12),
      swapFeatureEnabledProvider.overrideWithValue(
        swapEnabled ?? swapRows.isNotEmpty,
      ),
      swapActivityRowItemsProvider.overrideWith((ref, accountUuid) async {
        return swapRows;
      }),
      giftCardActivityIndexProvider.overrideWith(
        (ref, accountUuid) async => giftCardActivityIndex,
      ),
      ironwoodHomeMigrationCtaProvider.overrideWith((ref) async {
        return migrationCta;
      }),
      ironwoodHomeMigrationPresentationProvider.overrideWithValue(migrationCta),
      ironwoodHomeBalancePresentationProvider.overrideWithValue(
        migrationCta.mode == IronwoodHomeMigrationCtaMode.resume
            ? IronwoodHomeBalancePresentationMode.ironwoodOnly
            : IronwoodHomeBalancePresentationMode.allShielded,
      ),
      ironwoodMigrationCoordinatorProvider.overrideWith(
        () => _PreviewMigrationCoordinator(
          accountUuid: accountState.activeAccountUuid,
          status: migrationCta.status?.activeRunId == null
              ? null
              : migrationCta.status,
        ),
      ),
    ],
    child:
        previewChild ??
        _DesktopHomeHarness(
          receiptArgs: receiptArgs,
          initialLocation: initialLocation,
          sendScreen: sendScreen,
        ),
  );
}

Widget _buildIronwoodMigrationUseCase({
  required String initialLocation,
  required IronwoodMigrationFlowStep step,
  required IronwoodMigrationFlowData data,
  rust_sync.MigrationStatus? previewStatus,
  IronwoodMigrationReviewPreviewStage reviewPreviewStage =
      IronwoodMigrationReviewPreviewStage.review,
  bool isHardware = false,
  rust_sync.OrchardMigrationImmediatePlan? previewImmediatePlan,
  bool previewImmediateKeystoneScanner = false,
  IronwoodMigrationSchedulePreviewOverlay? schedulePreviewOverlay,
  rust_sync.OrchardMigrationImmediatePlan? schedulePreviewImmediatePlan,
  bool schedulePreviewCanStop = false,
}) {
  final accountState = _ironwoodMigrationAccountState(isHardware: isHardware);
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(_homeBootstrap(accountState)),
      accountProvider.overrideWith(() => _PreviewAccountNotifier(accountState)),
      syncProvider.overrideWith(
        () => _PreviewSyncNotifier(
          accountState.activeAccountUuid,
          initialState: SyncState(
            accountUuid: accountState.activeAccountUuid,
            hasAccountScopedData: true,
            isSyncing: true,
            percentage: 0.34,
            remainingScanBlocks: 66,
            displayTargetPercentage: 0.34,
            scannedHeight: 3_000_000,
            chainTipHeight: 3_000_000,
            orchardBalance: data.amountZatoshi,
            spendableBalance: data.amountZatoshi,
            totalBalance: data.amountZatoshi,
          ),
        ),
      ),
      privacyModeProvider.overrideWith(_PreviewPrivacyModeNotifier.new),
      swapFeatureEnabledProvider.overrideWithValue(true),
      ironwoodMigrationAnalyzingMinimumDurationProvider.overrideWithValue(
        Duration.zero,
      ),
      ironwoodMigrationCoordinatorProvider.overrideWith(
        () => _PreviewMigrationCoordinator(
          accountUuid: accountState.activeAccountUuid,
          status: previewStatus,
        ),
      ),
    ],
    child: _IronwoodMigrationHarness(
      initialLocation: initialLocation,
      initialStep: step,
      data: data,
      previewStatus: previewStatus,
      reviewPreviewStage: reviewPreviewStage,
      previewImmediatePlan: previewImmediatePlan,
      previewImmediateKeystoneScanner: previewImmediateKeystoneScanner,
      schedulePreviewOverlay: schedulePreviewOverlay,
      schedulePreviewImmediatePlan: schedulePreviewImmediatePlan,
      schedulePreviewCanStop: schedulePreviewCanStop,
    ),
  );
}

Widget _buildMobileAccountsUseCase(
  AccountState accountState, {
  String? initialSheetAccountUuid,
  MobileAccountsInitialSheet? initialSheet,
  String? initialOpenMenuAccountUuid,
  rust_sync.MigrationStatus? migrationStatus,
}) {
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(_accountsBootstrap(accountState)),
      appSecurityProvider.overrideWith(_PreviewBackupSecurityNotifier.new),
      accountProvider.overrideWith(() => _PreviewAccountNotifier(accountState)),
      biometricUnlockProvider.overrideWith(
        () => _PreviewBiometricUnlockNotifier(BiometricUnlockState.initial),
      ),
      receiveAddressServiceProvider.overrideWithValue(
        const _PreviewReceiveAddressService(),
      ),
      syncProvider.overrideWith(
        () => _PreviewSyncNotifier(accountState.activeAccountUuid),
      ),
      ironwoodMigrationCoordinatorProvider.overrideWith(
        () => _PreviewMigrationCoordinator(
          accountUuid: initialSheetAccountUuid,
          status: migrationStatus,
        ),
      ),
      paymentLinkUnsharedFundedCountProvider.overrideWith((ref, _) async => 0),
    ],
    child: Center(
      child: SizedBox(
        width: 393,
        height: 852,
        child: _MobileAccountsHarness(
          initialSheetAccountUuid: initialSheetAccountUuid,
          initialSheet: initialSheet,
          initialOpenMenuAccountUuid: initialOpenMenuAccountUuid,
        ),
      ),
    ),
  );
}

class _MobileImportHarness extends StatefulWidget {
  const _MobileImportHarness({
    this.initialLocation = '/import',
    this.initialPasteError,
    this.initialReviewMnemonic = _previewImportReviewMnemonic,
  });

  final String initialLocation;
  final String? initialPasteError;
  final String initialReviewMnemonic;

  @override
  State<_MobileImportHarness> createState() => _MobileImportHarnessState();
}

class _MobileImportHarnessState extends State<_MobileImportHarness> {
  late final GoRouter _router;
  late final SensitivePrivacyOverlayController _reviewPrivacyController =
      SensitivePrivacyOverlayController();

  @override
  void initState() {
    super.initState();
    _router = GoRouter(
      initialLocation: widget.initialLocation,
      routes: [
        GoRoute(
          path: '/import',
          builder: (_, _) => MobileImportScreen(
            initialPreviewError: widget.initialPasteError,
            initialPreviewErrorDuration: _previewErrorToastDuration,
          ),
        ),
        GoRoute(
          path: '/import/manual',
          builder: (_, _) => const MobileImportManualScreen(
            wordListOverride: _previewManualWordList,
          ),
        ),
        GoRoute(
          path: '/import/review',
          builder: (_, state) {
            final extra = mobileOnboardingPayload(state.extra);
            final args = extra is ImportSecretPassphraseArgs
                ? extra
                : ImportSecretPassphraseArgs(
                    mnemonic: widget.initialReviewMnemonic,
                  );
            return MobileImportReviewScreen(
              args: args,
              screenshotStream: const Stream.empty(),
              privacyOverlayController: _reviewPrivacyController,
            );
          },
        ),
        GoRoute(
          path: '/import/birthday',
          builder: (_, _) =>
              const _PreviewRoutePlaceholder(label: '/import/birthday'),
        ),
      ],
    );
  }

  @override
  void dispose() {
    _router.dispose();
    _reviewPrivacyController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Router.withConfig(config: _router);
  }
}

class _NoOpLayoutNotifier extends AppLayoutNotifier {
  @override
  AppLayoutState build() => const AppLayoutState(AppLayoutMode.large);

  @override
  Future<void> setMode(AppLayoutMode mode) async {
    // Intentional no-op: `AppLayoutNotifier.setMode` would reshape the
    // native window via `window_manager`, which is disruptive in a
    // Widgetbook preview where the window belongs to the dev tool.
  }
}

class _AccountsHarness extends StatefulWidget {
  const _AccountsHarness({
    this.initialOpenMenuAccountUuid,
    this.initialModalAccountUuid,
    this.initialModal,
  });

  final String? initialOpenMenuAccountUuid;
  final String? initialModalAccountUuid;
  final AccountsScreenInitialModal? initialModal;

  @override
  State<_AccountsHarness> createState() => _AccountsHarnessState();
}

class _AccountsHarnessState extends State<_AccountsHarness> {
  late final GoRouter _router;

  @override
  void initState() {
    super.initState();
    _router = GoRouter(
      initialLocation: '/accounts',
      routes: [
        GoRoute(
          path: '/accounts',
          builder: (_, _) => AccountsScreen(
            initialOpenMenuAccountUuid: widget.initialOpenMenuAccountUuid,
            initialModalAccountUuid: widget.initialModalAccountUuid,
            initialModal: widget.initialModal,
          ),
        ),
        GoRoute(
          path: '/add-account',
          builder: (_, _) =>
              const _PreviewRoutePlaceholder(label: '/add-account'),
        ),
        GoRoute(
          path: '/home',
          builder: (_, _) => const _PreviewRoutePlaceholder(label: '/home'),
        ),
        GoRoute(
          path: '/send',
          builder: (_, _) => const _PreviewRoutePlaceholder(label: '/send'),
        ),
        GoRoute(
          path: '/receive',
          builder: (_, _) => const _PreviewRoutePlaceholder(label: '/receive'),
        ),
        GoRoute(
          path: '/activity',
          builder: (_, _) => const _PreviewRoutePlaceholder(label: '/activity'),
        ),
        GoRoute(
          path: '/settings',
          builder: (_, _) => const _PreviewRoutePlaceholder(label: '/settings'),
        ),
        GoRoute(
          path: '/settings/secret-passphrase',
          builder: (_, state) => _PreviewRoutePlaceholder(
            label:
                '/settings/secret-passphrase '
                '(${state.extra as String? ?? 'active account'})',
          ),
        ),
        GoRoute(
          path: '/about',
          builder: (_, _) => const _PreviewRoutePlaceholder(label: '/about'),
        ),
        GoRoute(
          path: '/welcome',
          builder: (_, _) => const _PreviewRoutePlaceholder(label: '/welcome'),
        ),
        GoRoute(
          path: '/unlock',
          builder: (_, _) => const _PreviewRoutePlaceholder(label: '/unlock'),
        ),
        GoRoute(
          path: '/migration/intro',
          builder: (_, _) =>
              const _PreviewRoutePlaceholder(label: '/migration/intro'),
        ),
        GoRoute(
          path: '/migration/private/status',
          builder: (_, _) => const _PreviewRoutePlaceholder(
            label: '/migration/private/status',
          ),
        ),
      ],
    );
  }

  @override
  void dispose() {
    _router.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Mirror the app-level `_DesktopOpaqueWindowBackground` underlay so
    // transparent shells (backdrop screens) don't show Widgetbook chrome.
    return ColoredBox(
      color: context.colors.macosUtility.window,
      child: Router.withConfig(config: _router),
    );
  }
}

class _SettingsSubScreenHarness extends StatefulWidget {
  const _SettingsSubScreenHarness({required this.path, required this.screen});

  final String path;
  final Widget screen;

  @override
  State<_SettingsSubScreenHarness> createState() =>
      _SettingsSubScreenHarnessState();
}

class _SettingsSubScreenHarnessState extends State<_SettingsSubScreenHarness> {
  late final GoRouter _router;

  @override
  void initState() {
    super.initState();
    _router = GoRouter(
      initialLocation: widget.path,
      routes: [
        GoRoute(path: widget.path, builder: (_, _) => widget.screen),
        for (final path in [
          '/settings',
          '/home',
          '/welcome',
          '/unlock',
          '/swap',
          '/activity',
          '/accounts',
        ])
          GoRoute(
            path: path,
            builder: (_, _) => _PreviewRoutePlaceholder(label: path),
          ),
      ],
    );
  }

  @override
  void dispose() {
    _router.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Mirror the app-level `_DesktopOpaqueWindowBackground` underlay so
    // transparent shells (backdrop screens) don't show Widgetbook chrome.
    return ColoredBox(
      color: context.colors.macosUtility.window,
      child: Router.withConfig(config: _router),
    );
  }
}

class _SettingsHarness extends StatefulWidget {
  const _SettingsHarness({this.initialScrollOffset = 0, this.openPir = false});
  final bool openPir;

  final double initialScrollOffset;

  @override
  State<_SettingsHarness> createState() => _SettingsHarnessState();
}

class _SettingsHarnessState extends State<_SettingsHarness> {
  late final GoRouter _router;
  late final ScrollController _scrollController;

  @override
  void initState() {
    super.initState();
    _scrollController = ScrollController(
      initialScrollOffset: widget.initialScrollOffset,
    );
    _router = GoRouter(
      initialLocation: '/settings',
      routes: [
        GoRoute(
          path: WalletPirEndpointScreen.path,
          builder: (_, _) => const WalletPirEndpointScreen(),
        ),
        GoRoute(
          path: '/settings',
          builder: (_, _) =>
              SettingsScreen(scrollController: _scrollController),
        ),
        GoRoute(
          path: '/settings/link-mobile',
          builder: (_, _) => const WalletLinkDesktopScreen(
            previewState: WalletLinkState.initial(),
          ),
        ),
        for (final path in const [
          '/settings/secret-passphrase',
          '/settings/change-password',
          '/settings/endpoint',
          '/settings/explorer',
          '/settings/uninstall',
          '/address-book',
          '/about',
          '/privacy',
          '/terms',
          '/home',
          '/send',
          '/receive',
          '/activity',
          '/accounts',
          '/welcome',
          '/unlock',
        ])
          GoRoute(
            path: path,
            builder: (_, _) => _PreviewRoutePlaceholder(label: path),
          ),
      ],
    );
    if (widget.openPir) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _router.push(WalletPirEndpointScreen.path);
      });
    }
  }

  @override
  void dispose() {
    _router.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Mirror the app-level `_DesktopOpaqueWindowBackground` underlay so
    // transparent shells (backdrop screens) don't show Widgetbook chrome.
    return ColoredBox(
      color: context.colors.macosUtility.window,
      child: Router.withConfig(config: _router),
    );
  }
}

class _UtilityHarness extends StatefulWidget {
  const _UtilityHarness({required this.initialLocation});

  final String initialLocation;

  @override
  State<_UtilityHarness> createState() => _UtilityHarnessState();
}

class _UtilityHarnessState extends State<_UtilityHarness> {
  late final GoRouter _router;

  @override
  void initState() {
    super.initState();
    _router = GoRouter(
      initialLocation: widget.initialLocation,
      routes: [
        GoRoute(path: '/about', builder: (_, _) => const AboutScreen()),
        GoRoute(path: '/terms', builder: (_, _) => const TermsScreen()),
        GoRoute(
          path: '/privacy',
          builder: (_, _) => const PrivacyPolicyScreen(),
        ),
        GoRoute(
          path: '/home',
          builder: (_, _) => const _PreviewRoutePlaceholder(label: '/home'),
        ),
        GoRoute(
          path: '/send',
          builder: (_, _) => const _PreviewRoutePlaceholder(label: '/send'),
        ),
        GoRoute(
          path: '/receive',
          builder: (_, _) => const _PreviewRoutePlaceholder(label: '/receive'),
        ),
        GoRoute(
          path: '/activity',
          builder: (_, _) => const _PreviewRoutePlaceholder(label: '/activity'),
        ),
        GoRoute(
          path: '/settings',
          builder: (_, _) => const _PreviewRoutePlaceholder(label: '/settings'),
        ),
        GoRoute(
          path: '/welcome',
          builder: (_, _) => const _PreviewRoutePlaceholder(label: '/welcome'),
        ),
      ],
    );
  }

  @override
  void dispose() {
    _router.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Router.withConfig(config: _router);
  }
}

class _MobileAccountsHarness extends StatefulWidget {
  const _MobileAccountsHarness({
    this.initialSheetAccountUuid,
    this.initialSheet,
    this.initialOpenMenuAccountUuid,
  });

  final String? initialSheetAccountUuid;
  final MobileAccountsInitialSheet? initialSheet;
  final String? initialOpenMenuAccountUuid;

  @override
  State<_MobileAccountsHarness> createState() => _MobileAccountsHarnessState();
}

class _MobileAccountsHarnessState extends State<_MobileAccountsHarness> {
  late final GoRouter _router;

  @override
  void initState() {
    super.initState();
    _router = GoRouter(
      initialLocation: '/accounts',
      routes: [
        GoRoute(
          path: '/welcome',
          builder: (_, _) => const _PreviewRoutePlaceholder(label: '/welcome'),
        ),
        GoRoute(
          path: '/accounts',
          builder: (_, _) => MobileAccountsScreen(
            initialSheetAccountUuid: widget.initialSheetAccountUuid,
            initialSheet: widget.initialSheet,
            initialOpenMenuAccountUuid: widget.initialOpenMenuAccountUuid,
          ),
        ),
        GoRoute(
          path: '/accounts/confirm-removal',
          builder: (_, state) => MobileAccountRemovalPasscodeScreen(
            isLastAccount: state.extra == true,
          ),
        ),
        GoRoute(
          path: '/add-account',
          builder: (_, _) =>
              const _PreviewRoutePlaceholder(label: '/add-account'),
        ),
        GoRoute(
          path: '/send',
          builder: (_, _) => const _PreviewRoutePlaceholder(label: '/send'),
        ),
        GoRoute(
          path: '/settings/seed-phrase',
          builder: (_, state) => _PreviewRoutePlaceholder(
            label:
                '/settings/seed-phrase '
                '(${state.extra as String? ?? 'active account'})',
          ),
        ),
        GoRoute(
          path: '/settings/viewing-key',
          builder: (_, state) => _PreviewRoutePlaceholder(
            label:
                '/settings/viewing-key '
                '(${state.extra as String? ?? 'active account'})',
          ),
        ),
      ],
    );
  }

  @override
  void dispose() {
    _router.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Router.withConfig(config: _router);
  }
}

class _MobileHomeHarness extends StatefulWidget {
  const _MobileHomeHarness({
    this.adaptive = false,
    this.initialLocation = '/home',
    required this.openAccountsSheet,
    this.shieldFlow = false,
    this.keystoneShieldPreview = false,
    this.ledgerShieldPreview = false,
  });

  final String initialLocation;
  final bool openAccountsSheet;
  final bool adaptive;
  final bool shieldFlow;
  final bool keystoneShieldPreview;
  final bool ledgerShieldPreview;

  @override
  State<_MobileHomeHarness> createState() => _MobileHomeHarnessState();
}

class _MobileHomeHarnessState extends State<_MobileHomeHarness> {
  late final GoRouter _router;
  final _privacyController = SensitivePrivacyOverlayController();

  Widget _shieldPreview(BuildContext context, GoRouterState state) {
    void submitted() =>
        (ProviderScope.containerOf(
                  context,
                  listen: false,
                ).read(syncProvider.notifier)
                as _PreviewShieldSyncNotifier)
            .finishShielding(BigInt.from(1411990000));
    void close() => context.pop();
    final backdrop = state.extra as MobileShieldBackdrop?;
    return widget.ledgerShieldPreview
        ? LedgerShieldMotionPreview(
            backdrop: backdrop,
            onSubmitted: submitted,
            onClose: close,
          )
        : KeystoneShieldMotionPreview(
            backdrop: backdrop,
            onSubmitted: submitted,
            onClose: close,
          );
  }

  RouteBase _shieldPreviewRoute(RouteBase route) {
    if (route is ShellRoute) {
      return ShellRoute(
        navigatorKey: route.navigatorKey,
        parentNavigatorKey: route.parentNavigatorKey,
        observers: route.observers,
        builder: route.builder,
        pageBuilder: route.pageBuilder,
        restorationScopeId: route.restorationScopeId,
        routes: route.routes.map(_shieldPreviewRoute).toList(),
      );
    }
    if (route is GoRoute &&
        ((widget.keystoneShieldPreview &&
                route.path == '/home/keystone-shield') ||
            (widget.ledgerShieldPreview &&
                route.path == '/home/ledger-shield'))) {
      return GoRoute(
        path: route.path,
        pageBuilder: (context, state) => MobileShieldPage(
          key: state.pageKey,
          child: _shieldPreview(context, state),
        ),
      );
    }
    return route;
  }

  @override
  void initState() {
    super.initState();
    if (widget.shieldFlow) {
      _router = GoRouter(
        initialLocation: widget.initialLocation,
        routes: buildMobileRoutes(
          entryRoutes: const [],
        ).map(_shieldPreviewRoute).toList(),
      );
      return;
    }
    final routes = [
      for (final entry in {
        '/setup/education/intro': GiftEducationPage.intro,
        '/setup/education/address-types': GiftEducationPage.addressTypes,
        '/setup/education/things-to-know': GiftEducationPage.thingsToKnow,
      }.entries)
        GoRoute(
          path: entry.key,
          builder: (_, state) => MobileGiftEducationScreen(
            page: entry.value,
            accountUuid: state.extra as String?,
          ),
        ),
      GoRoute(
        path: '/setup/backup',
        builder: (_, state) => MobileSeedPhraseScreen(
          accountUuid: state.extra as String?,
          showBackupIntro: true,
          screenshotStream: const Stream.empty(),
          privacyOverlayController: _privacyController,
          birthdayHeightLoader: (_) async => 3000000,
          birthdayBlockTimeLoader: (_) async =>
              DateTime(2026, 9, 1).millisecondsSinceEpoch ~/ 1000,
        ),
      ),
      GoRoute(
        path: '/home',
        builder: (context, _) => AppMobileShell(
          body: _MobileHomeBody(openAccountsSheet: widget.openAccountsSheet),
          tabBar: AppMobileTabBar(
            axis:
                MobileNavigationScope.maybeOf(context)?.mode ==
                    MobileNavigationMode.systemSideTabs
                ? Axis.vertical
                : Axis.horizontal,
            items: _mobileHomeTabItems,
            currentIndex: 0,
            onSelect: (_) {},
          ),
        ),
      ),
      GoRoute(
        path: '/send',
        builder: (_, _) => const _PreviewRoutePlaceholder(label: '/send'),
      ),
      GoRoute(
        path: '/receive',
        builder: (_, _) => const _PreviewRoutePlaceholder(label: '/receive'),
      ),
      GoRoute(
        path: '/swap',
        builder: (_, _) => const _PreviewRoutePlaceholder(label: '/swap'),
      ),
      GoRoute(
        path: '/activity',
        builder: (_, _) => const _PreviewRoutePlaceholder(label: '/activity'),
      ),
      GoRoute(
        path: '/activity/tx/:txid',
        builder: (_, state) => _PreviewRoutePlaceholder(
          label: '/activity/tx/${state.pathParameters['txid']}',
        ),
      ),
      GoRoute(
        path: '/settings',
        builder: (_, _) => const _PreviewRoutePlaceholder(label: '/settings'),
      ),
      GoRoute(
        path: '/accounts',
        builder: (_, _) => const _PreviewRoutePlaceholder(label: '/accounts'),
      ),
      GoRoute(
        path: '/add-account',
        builder: (_, _) =>
            const _PreviewRoutePlaceholder(label: '/add-account'),
      ),
    ];
    _router = GoRouter(
      initialLocation: widget.initialLocation,
      routes: widget.adaptive
          ? [
              ShellRoute(
                pageBuilder: (context, state, child) => NoTransitionPage(
                  key: state.pageKey,
                  child: MobileAdaptiveFrame(
                    router: GoRouter.of(context),
                    child: child,
                  ),
                ),
                routes: routes,
              ),
            ]
          : routes,
    );
  }

  @override
  void dispose() {
    _router.dispose();
    _privacyController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Router.withConfig(config: _router);
  }
}

class _DesktopHomeHarness extends StatefulWidget {
  const _DesktopHomeHarness({
    this.receiptArgs,
    this.initialLocation = '/home',
    this.sendScreen,
  });

  /// Opens the production receipt for these args instead of the home screen.
  final ActivityTransactionStatusArgs? receiptArgs;
  final String initialLocation;

  /// The production Send screen for `/send`, in place of its placeholder.
  final Widget? sendScreen;

  @override
  State<_DesktopHomeHarness> createState() => _DesktopHomeHarnessState();
}

class _DesktopHomeHarnessState extends State<_DesktopHomeHarness> {
  late final GoRouter _router;
  final _privacy = SensitivePrivacyOverlayController(initiallySafe: true);

  @override
  void initState() {
    super.initState();
    final receiptArgs = widget.receiptArgs;
    _router = GoRouter(
      initialLocation: receiptArgs == null
          ? widget.initialLocation
          : '/activity/tx/${receiptArgs.txidHex}',
      routes: [
        GoRoute(path: '/home', builder: (_, _) => const HomeScreen()),
        GoRoute(
          path: '/setup/backup',
          builder: (_, state) => SettingsSeedPhraseScreen(
            showBackupIntro: true,
            accountUuid: state.extra as String?,
            privacyOverlayController: _privacy,
          ),
        ),
        for (final entry in {
          'intro': DesktopGiftEducationPage.intro,
          'address-types': DesktopGiftEducationPage.addressTypes,
          'things-to-know': DesktopGiftEducationPage.thingsToKnow,
        }.entries)
          GoRoute(
            path: '/setup/education/${entry.key}',
            builder: (_, state) => DesktopGiftEducationScreen(
              page: entry.value,
              accountUuid: state.extra as String?,
            ),
          ),
        GoRoute(
          path: '/send',
          builder: (_, _) =>
              widget.sendScreen ??
              const _PreviewRoutePlaceholder(label: '/send'),
        ),
        GoRoute(
          path: '/receive',
          builder: (_, _) => const _PreviewRoutePlaceholder(label: '/receive'),
        ),
        GoRoute(
          path: '/pay',
          builder: (_, _) => const _PreviewRoutePlaceholder(label: '/pay'),
        ),
        GoRoute(
          path: '/activity',
          builder: (_, _) => const _PreviewRoutePlaceholder(label: '/activity'),
        ),
        GoRoute(
          path: '/activity/tx/:txid',
          builder: (_, state) => receiptArgs == null
              ? _PreviewRoutePlaceholder(
                  label: '/activity/tx/${state.pathParameters['txid']}',
                )
              : ActivityTransactionStatusScreen(
                  args: receiptArgs,
                  historyLoader: (_, _) async => [
                    ?receiptArgs.initialTransaction,
                  ],
                  detailLoader: (_, _) async => receiptArgs.initialDetail,
                ),
        ),
        GoRoute(
          path: '/settings',
          builder: (_, _) => const _PreviewRoutePlaceholder(label: '/settings'),
        ),
        GoRoute(
          path: '/settings/endpoint',
          builder: (_, _) =>
              const _PreviewRoutePlaceholder(label: '/settings/endpoint'),
        ),
        GoRoute(
          path: '/settings/explorer',
          builder: (_, _) =>
              const _PreviewRoutePlaceholder(label: '/settings/explorer'),
        ),
        GoRoute(
          path: '/migration',
          builder: (_, _) =>
              const _PreviewRoutePlaceholder(label: '/migration'),
        ),
      ],
    );
  }

  @override
  void dispose() {
    _router.dispose();
    _privacy.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: context.colors.macosUtility.window,
      child: Router.withConfig(config: _router),
    );
  }
}

class _MobileHomeBody extends StatefulWidget {
  const _MobileHomeBody({required this.openAccountsSheet});

  final bool openAccountsSheet;

  @override
  State<_MobileHomeBody> createState() => _MobileHomeBodyState();
}

class _MobileHomeBodyState extends State<_MobileHomeBody> {
  var _opened = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_opened || !widget.openAccountsSheet) return;
    _opened = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) showMobileAccountsSheet(context);
    });
  }

  @override
  Widget build(BuildContext context) {
    return const MobileHomeScreen();
  }
}

class _IronwoodMigrationHarness extends StatefulWidget {
  const _IronwoodMigrationHarness({
    required this.initialLocation,
    required this.initialStep,
    required this.data,
    this.previewStatus,
    this.reviewPreviewStage = IronwoodMigrationReviewPreviewStage.review,
    this.previewImmediatePlan,
    this.previewImmediateKeystoneScanner = false,
    this.schedulePreviewOverlay,
    this.schedulePreviewImmediatePlan,
    this.schedulePreviewCanStop = false,
  });

  final String initialLocation;
  final IronwoodMigrationFlowStep initialStep;
  final IronwoodMigrationFlowData data;
  final rust_sync.MigrationStatus? previewStatus;
  final IronwoodMigrationReviewPreviewStage reviewPreviewStage;
  final rust_sync.OrchardMigrationImmediatePlan? previewImmediatePlan;
  final bool previewImmediateKeystoneScanner;
  final IronwoodMigrationSchedulePreviewOverlay? schedulePreviewOverlay;
  final rust_sync.OrchardMigrationImmediatePlan? schedulePreviewImmediatePlan;
  final bool schedulePreviewCanStop;

  @override
  State<_IronwoodMigrationHarness> createState() =>
      _IronwoodMigrationHarnessState();
}

class _IronwoodMigrationHarnessState extends State<_IronwoodMigrationHarness> {
  late final GoRouter _router;

  @override
  void initState() {
    super.initState();
    _router = GoRouter(
      initialLocation: widget.initialLocation,
      routes: [
        GoRoute(path: '/migration', redirect: (_, _) => '/migration/intro'),
        GoRoute(
          path: '/migration/intro',
          builder: (_, _) => IronwoodMigrationFlowScreen(
            step: IronwoodMigrationFlowStep.intro,
            previewData: widget.initialStep == IronwoodMigrationFlowStep.intro
                ? widget.data
                : _ironwoodMigrationFlowData(
                    zatoshi: BigInt.from(14_223_000_000),
                  ),
            onOpenReleaseNotesOverride: () {},
          ),
        ),
        GoRoute(
          path: '/migration/how-it-works',
          builder: (_, _) => IronwoodMigrationFlowScreen(
            step: IronwoodMigrationFlowStep.howItWorks,
            previewData:
                widget.initialStep == IronwoodMigrationFlowStep.howItWorks
                ? widget.data
                : _ironwoodMigrationFlowData(
                    zatoshi: BigInt.from(14_232_000_000),
                  ),
            previewPrivatePlan: _previewPrivateMigrationPlan(),
            onOpenReleaseNotesOverride: () {},
          ),
        ),
        GoRoute(
          path: '/migration/what-to-expect',
          builder: (_, _) => IronwoodMigrationFlowScreen(
            step: IronwoodMigrationFlowStep.whatToExpect,
            previewData:
                widget.initialStep == IronwoodMigrationFlowStep.whatToExpect
                ? widget.data
                : _ironwoodMigrationFlowData(
                    zatoshi: BigInt.from(14_232_000_000),
                  ),
            onOpenReleaseNotesOverride: () {},
          ),
        ),
        GoRoute(
          path: '/migration/options',
          builder: (_, _) => IronwoodMigrationFlowScreen(
            step: IronwoodMigrationFlowStep.options,
            previewData: widget.initialStep == IronwoodMigrationFlowStep.options
                ? widget.data
                : _ironwoodMigrationFlowData(
                    zatoshi: BigInt.from(14_224_000_000),
                  ),
            previewPrivatePlan: _previewPrivateMigrationPlan(),
            onOpenReleaseNotesOverride: () {},
          ),
        ),
        GoRoute(
          path: '/migration/review',
          redirect: (_, _) => '/migration/private/review',
        ),
        GoRoute(
          path: '/migration/private/review',
          builder: (_, _) => IronwoodMigrationFlowScreen(
            step: IronwoodMigrationFlowStep.review,
            previewData: widget.initialStep == IronwoodMigrationFlowStep.review
                ? widget.data
                : _ironwoodMigrationFlowData(
                    zatoshi: BigInt.from(14_224_000_000),
                  ),
            previewPrivatePlan: _previewPrivateMigrationPlan(),
            previewReviewStage: widget.reviewPreviewStage,
            onOpenReleaseNotesOverride: () {},
          ),
        ),
        GoRoute(
          path: '/migration/private/status',
          builder: (_, _) => IronwoodMigrationPrivateStatusScreen(
            previewStatus:
                widget.previewStatus ?? _previewPrivateMigrationStatus(),
          ),
        ),
        GoRoute(
          path: '/migration/private/schedule',
          builder: (_, _) => IronwoodMigrationScheduleScreen(
            previewStatus:
                widget.previewStatus ?? _previewPrivateMigrationStatus(),
            previewOverlay: widget.schedulePreviewOverlay,
            previewImmediatePlan: widget.schedulePreviewImmediatePlan,
            previewCanStop: widget.schedulePreviewCanStop,
          ),
        ),
        GoRoute(
          path: '/migration/private/preparation-schedule',
          builder: (_, _) => IronwoodMigrationPreparationScheduleScreen(
            previewStatus:
                widget.previewStatus ?? _previewPrivateMigrationStatus(),
            previewOverlay: widget.schedulePreviewOverlay,
            previewImmediatePlan: widget.schedulePreviewImmediatePlan,
            previewCanStop: widget.schedulePreviewCanStop,
          ),
        ),
        GoRoute(
          path: '/migration/immediate/review',
          builder: (_, _) => IronwoodMigrationFlowScreen(
            step: IronwoodMigrationFlowStep.immediateReview,
            previewData:
                widget.initialStep == IronwoodMigrationFlowStep.immediateReview
                ? widget.data
                : _ironwoodMigrationFlowData(
                    zatoshi: BigInt.from(14_224_000_000),
                  ),
            previewImmediatePlan:
                widget.previewImmediatePlan ??
                _previewMobileImmediateMigrationPlan(),
            onOpenReleaseNotesOverride: () {},
          ),
        ),
        GoRoute(
          path: '/migration/immediate/keystone/sign',
          builder: (_, _) {
            final plan =
                widget.previewImmediatePlan ??
                _previewMobileImmediateMigrationPlan();
            return IronwoodMigrationKeystoneImmediateSignScreen(
              approvedPlan: plan,
              previewRequest: rust_sync.KeystoneMigrationSigningRequest(
                requestId: 'preview-immediate',
                messages: [
                  rust_sync.KeystoneMigrationMessage(
                    id: 'preview-immediate-transaction',
                    redactedPczt: Uint8List.fromList(const [1, 2, 3]),
                    expectedSignatureCount: 0,
                  ),
                ],
                signingBatchLimit: 1,
              ),
              previewUrParts: keystonePreviewUrParts(),
              previewStartScanning: widget.previewImmediateKeystoneScanner,
            );
          },
        ),
        GoRoute(
          path: '/migration/private/keystone/sign',
          builder: (_, _) => IronwoodMigrationKeystoneCombinedSignScreen(
            approvedSchedule: const [],
            previewRequest: rust_sync.KeystoneMigrationSigningRequest(
              requestId: 'preview-private',
              messages: [
                rust_sync.KeystoneMigrationMessage(
                  id: 'preview-private-split-1',
                  redactedPczt: Uint8List.fromList(const [1, 2, 3]),
                  expectedSignatureCount: 0,
                ),
                rust_sync.KeystoneMigrationMessage(
                  id: 'preview-private-split-2',
                  redactedPczt: Uint8List.fromList(const [4, 5, 6]),
                  expectedSignatureCount: 0,
                ),
              ],
              signingBatchLimit: 1,
            ),
            previewUrParts: keystonePreviewUrParts(),
          ),
        ),
        GoRoute(
          path: '/home',
          builder: (_, _) => const _PreviewRoutePlaceholder(label: '/home'),
        ),
        GoRoute(
          path: '/activity',
          builder: (_, _) => const _PreviewRoutePlaceholder(label: '/activity'),
        ),
        GoRoute(
          path: '/settings',
          builder: (_, _) => const _PreviewRoutePlaceholder(label: '/settings'),
        ),
      ],
    );
  }

  @override
  void dispose() {
    _router.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: context.colors.macosUtility.window,
      child: Router.withConfig(config: _router),
    );
  }
}

class _WelcomeHarness extends StatefulWidget {
  const _WelcomeHarness({
    this.showNetworkSettingsInitially = false,
    this.showBackButton = false,
    this.animateBackground = true,
  });

  final bool showNetworkSettingsInitially;
  final bool showBackButton;
  final bool animateBackground;

  @override
  State<_WelcomeHarness> createState() => _WelcomeHarnessState();
}

class _WelcomeHarnessState extends State<_WelcomeHarness> {
  late final GoRouter _router;

  @override
  void initState() {
    super.initState();
    _router = GoRouter(
      initialLocation: widget.showBackButton ? '/add-account' : '/welcome',
      routes: [
        GoRoute(
          path: '/welcome',
          builder: (_, _) => WelcomeScreen(
            showNetworkSettingsInitially: widget.showNetworkSettingsInitially,
            animateBackground: widget.animateBackground,
          ),
        ),
        GoRoute(
          path: '/add-account',
          builder: (_, _) => WelcomeScreen(
            showBackButton: true,
            animateBackground: widget.animateBackground,
          ),
        ),
        GoRoute(
          path: '/home',
          builder: (_, _) => const _PreviewRoutePlaceholder(label: '/home'),
        ),
        GoRoute(
          path: '/gift',
          builder: (_, _) => const _PreviewRoutePlaceholder(label: '/gift'),
        ),
        // Stub destinations so buttons in the preview don't throw when
        // tapped. They render nothing meaningful — the point is just to
        // satisfy the router.
        GoRoute(
          path: '/onboarding/intro',
          builder: (_, _) =>
              const _PreviewRoutePlaceholder(label: '/onboarding/intro'),
        ),
        GoRoute(
          path: '/import/method',
          builder: (_, state) {
            final adding = state.uri.queryParameters['from'] == 'add-account';
            return DesktopImportMethodSelectionScreen(
              cancelRoute: adding ? '/add-account' : '/welcome',
              hardwareRoute: adding
                  ? '/import/hardware?from=add-account'
                  : '/import/hardware',
              secretPassphraseRoute: adding
                  ? '/import?entry=import-method&from=add-account'
                  : '/import?entry=import-method',
            );
          },
        ),
        GoRoute(
          path: '/import/hardware',
          builder: (_, state) => DesktopHardwareSelectionScreen(
            deviceBackRoute: state.uri.toString(),
            backRoute: state.uri.queryParameters['from'] == 'add-account'
                ? '/import/method?from=add-account'
                : '/import/method',
          ),
        ),
        GoRoute(
          path: '/import',
          builder: (_, _) => const _PreviewRoutePlaceholder(label: '/import'),
        ),
        for (final path in [
          '/onboarding/keystone',
          '/onboarding/ledger',
          '/onboarding/vault/intro',
        ])
          GoRoute(
            path: path,
            builder: (_, _) => _PreviewRoutePlaceholder(label: path),
          ),
      ],
    );
  }

  @override
  void dispose() {
    _router.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Mirror the app-level `_DesktopOpaqueWindowBackground` underlay so
    // transparent shells (backdrop screens) don't show Widgetbook chrome.
    return ColoredBox(
      color: context.colors.macosUtility.window,
      child: Router.withConfig(config: _router),
    );
  }
}

class _CustomiseAccountHarness extends StatefulWidget {
  const _CustomiseAccountHarness();

  @override
  State<_CustomiseAccountHarness> createState() =>
      _CustomiseAccountHarnessState();
}

class _CustomiseAccountHarnessState extends State<_CustomiseAccountHarness> {
  late final GoRouter _router;

  @override
  void initState() {
    super.initState();
    _router = GoRouter(
      initialLocation: '/import/customise-account',
      routes: [
        GoRoute(
          path: '/import/customise-account',
          builder: (_, _) => ImportOnboardingShell(
            activeStep: ImportOnboardingStep.customiseAccount,
            showPasswordStep: true,
            child: CustomiseAccountScreen(
              args: CustomiseAccountArgs(
                setupArgs: const SetPasswordScreenArgs.importWallet(
                  mnemonic: _previewMnemonic,
                  birthdayHeight: 2500000,
                ),
              ),
              random: Random(1234),
              continueToSecurity: true,
              onFinish: (_, _) async {},
            ),
          ),
        ),
        GoRoute(
          path: '/import/set-password',
          builder: (_, _) =>
              const _PreviewRoutePlaceholder(label: '/import/set-password'),
        ),
        GoRoute(
          path: '/import/birthday',
          builder: (_, _) =>
              const _PreviewRoutePlaceholder(label: '/import/birthday'),
        ),
      ],
    );
  }

  @override
  void dispose() {
    _router.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: context.colors.macosUtility.window,
      child: Router.withConfig(config: _router),
    );
  }
}

class _UnlockHarness extends StatefulWidget {
  @override
  State<_UnlockHarness> createState() => _UnlockHarnessState();
}

class _UnlockHarnessState extends State<_UnlockHarness> {
  late final GoRouter _router;

  @override
  void initState() {
    super.initState();
    _router = GoRouter(
      initialLocation: '/unlock',
      routes: [
        GoRoute(
          path: '/unlock',
          // Preview-only: keep navigation inert inside Widgetbook.
          builder: (_, _) => const IgnorePointer(child: UnlockScreen()),
        ),
        GoRoute(
          path: '/home',
          builder: (_, _) => const _PreviewRoutePlaceholder(label: '/home'),
        ),
        GoRoute(
          path: '/lost-password',
          builder: (_, _) =>
              const _PreviewRoutePlaceholder(label: '/lost-password'),
        ),
      ],
    );
  }

  @override
  void dispose() {
    _router.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Mirror the app-level `_DesktopOpaqueWindowBackground` underlay so
    // transparent shells (backdrop screens) don't show Widgetbook chrome.
    return ColoredBox(
      color: context.colors.macosUtility.window,
      child: Router.withConfig(config: _router),
    );
  }
}

Widget _buildMobileUnlockUseCase(
  BiometricUnlockState biometricState, {
  bool constrainToDesignSize = true,
}) {
  return ProviderScope(
    overrides: [
      biometricUnlockProvider.overrideWith(
        () => _PreviewBiometricUnlockNotifier(biometricState),
      ),
    ],
    child: _MobilePreviewFrame(
      constrainToDesignSize: constrainToDesignSize,
      child: IgnorePointer(
        child: MobileUnlockScreen(autoPromptBiometric: false),
      ),
    ),
  );
}

Widget _buildMobileBiometricOptInUseCase(BiometricUnlockState biometricState) {
  return ProviderScope(
    overrides: [
      biometricUnlockProvider.overrideWith(
        () => _PreviewBiometricUnlockNotifier(biometricState),
      ),
    ],
    child: const _MobilePreviewFrame(
      child: IgnorePointer(child: MobileBiometricsScreen()),
    ),
  );
}

Widget _buildMobileUnlockModalUseCase(
  BuildContext context,
  Widget sheet, {
  int claimsInFlight = 0,
}) {
  return ProviderScope(
    overrides: [
      paymentLinkClaimsInFlightProvider.overrideWith(
        (ref) async => claimsInFlight,
      ),
      biometricUnlockProvider.overrideWith(
        () => _PreviewBiometricUnlockNotifier(
          const BiometricUnlockState(
            availability: BiometricAvailability(
              supported: true,
              enrolled: true,
              kind: BiometricKind.face,
            ),
            enabled: true,
          ),
        ),
      ),
    ],
    child: _MobilePreviewFrame(
      child: Stack(
        children: [
          const IgnorePointer(
            child: MobileUnlockScreen(autoPromptBiometric: false),
          ),
          Positioned.fill(
            child: ColoredBox(
              color: AppTheme.of(context).colors.background.neutralScrim,
            ),
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: IgnorePointer(
              child: MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  padding: EdgeInsets.zero,
                  viewPadding: EdgeInsets.zero,
                ),
                child: MobileModalCard(child: sheet),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

Widget _buildMobileModalSnapshotUseCase(BuildContext context, Widget sheet) {
  return Center(
    child: SizedBox.fromSize(
      size: const Size(393, 435),
      child: ClipRect(
        child: ColoredBox(
          color: AppTheme.of(context).colors.background.neutralScrim,
          child: Align(
            alignment: Alignment.bottomCenter,
            child: MediaQuery(
              data: MediaQuery.of(context).copyWith(
                size: const Size(393, 435),
                padding: EdgeInsets.zero,
                viewPadding: EdgeInsets.zero,
              ),
              child: MobileModalCard(child: sheet),
            ),
          ),
        ),
      ),
    ),
  );
}

class _MobileSecretPassphraseProtectedPreview extends StatefulWidget {
  const _MobileSecretPassphraseProtectedPreview();

  @override
  State<_MobileSecretPassphraseProtectedPreview> createState() =>
      _MobileSecretPassphraseProtectedPreviewState();
}

class _MobileSecretPassphraseProtectedPreviewState
    extends State<_MobileSecretPassphraseProtectedPreview> {
  late final SensitivePrivacyOverlayController _privacyController =
      SensitivePrivacyOverlayController(initiallySafe: false);

  @override
  void dispose() {
    _privacyController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _MobilePreviewFrame(
      child: IgnorePointer(
        child: MobileSecretPassphraseScreen(
          args: const CreateSecretPassphraseArgs(mnemonic: _previewMnemonic),
          screenshotStream: const Stream.empty(),
          privacyOverlayController: _privacyController,
        ),
      ),
    );
  }
}

class _MobilePreviewFrame extends StatelessWidget {
  const _MobilePreviewFrame({
    required this.child,
    this.constrainToDesignSize = true,
    this.preserveWindowPadding = false,
  });

  final Widget child;
  final bool constrainToDesignSize;
  final bool preserveWindowPadding;

  static const size = Size(393, 852);
  static const safeAreaPadding = EdgeInsets.only(top: 55, bottom: 24);

  @override
  Widget build(BuildContext context) {
    final mediaQuery = MediaQuery.of(context);
    final capture = FigmaCompareViewport.contains(context);
    final preserveInsets = capture || preserveWindowPadding;
    final frameSize = capture || !constrainToDesignSize
        ? mediaQuery.size
        : size;
    final frame = ClipRect(
      child: MediaQuery(
        data: mediaQuery.copyWith(
          size: frameSize,
          padding: preserveInsets ? mediaQuery.padding : safeAreaPadding,
          viewPadding: preserveInsets
              ? mediaQuery.viewPadding
              : safeAreaPadding,
        ),
        child: MobileOnboardingProgressScope(
          setupMode: OnboardingSetupMode.createPasscode,
          child: child,
        ),
      ),
    );
    if (capture || !constrainToDesignSize) return frame;
    return Center(
      child: SizedBox.fromSize(size: size, child: frame),
    );
  }
}

class _PreviewBiometricUnlockNotifier extends BiometricUnlockNotifier {
  _PreviewBiometricUnlockNotifier(this.initialState, {this.passcode});

  final BiometricUnlockState initialState;
  final String? passcode;

  @override
  Future<BiometricUnlockState> build() async => initialState;

  @override
  Future<String?> readPasscode({required String reason}) async => passcode;

  @override
  Future<void> disable() async {
    state = AsyncData(initialState.copyWith(enabled: false));
  }
}

/// The schedule screens reach for `GoRouter` to resolve their back
/// destination, so they need a router even in a static preview. Without one the
/// whole screen renders as an error box instead of the schedule.
class _MobileMigrationScheduleHarness extends StatefulWidget {
  const _MobileMigrationScheduleHarness({
    required this.preparation,
    required this.status,
  });

  final bool preparation;
  final rust_sync.MigrationStatus status;

  @override
  State<_MobileMigrationScheduleHarness> createState() =>
      _MobileMigrationScheduleHarnessState();
}

class _MobileMigrationScheduleHarnessState
    extends State<_MobileMigrationScheduleHarness> {
  late final GoRouter _router;

  @override
  void initState() {
    super.initState();
    _router = GoRouter(
      initialLocation: widget.preparation
          ? '/migration/private/preparation-schedule'
          : '/migration/private/schedule',
      routes: [
        GoRoute(
          path: '/migration/private/schedule',
          builder: (_, _) => MobileIronwoodMigrationScheduleScreen(
            previewStatus: widget.status,
          ),
        ),
        GoRoute(
          path: '/migration/private/preparation-schedule',
          builder: (_, _) => MobileIronwoodMigrationPreparationScheduleScreen(
            previewStatus: widget.status,
          ),
        ),
        // Stub destination so back / Return in the preview resolve instead of
        // throwing if a reviewer taps them.
        GoRoute(
          path: '/migration/private/status',
          builder: (_, _) => const _PreviewRoutePlaceholder(
            label: '/migration/private/status',
          ),
        ),
      ],
    );
  }

  @override
  void dispose() {
    _router.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Router.withConfig(config: _router);
}

/// Hosts [child] as the only route, so screens that read the router build;
/// any navigation lands on a placeholder naming the destination.
class _PreviewRouterHarness extends StatefulWidget {
  const _PreviewRouterHarness({required this.child, this.path = '/preview'});

  final String path;

  final Widget child;

  @override
  State<_PreviewRouterHarness> createState() => _PreviewRouterHarnessState();
}

class _PreviewRouterHarnessState extends State<_PreviewRouterHarness> {
  late final GoRouter _router = GoRouter(
    initialLocation: widget.path,
    routes: [GoRoute(path: widget.path, builder: (_, _) => widget.child)],
    errorBuilder: (_, state) =>
        _PreviewRoutePlaceholder(label: state.uri.toString()),
  );

  @override
  void dispose() {
    _router.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Router.withConfig(config: _router);
}

class _PreviewRoutePlaceholder extends StatelessWidget {
  const _PreviewRoutePlaceholder({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Center(child: Text('Navigated to $label'));
  }
}

final _accountsDesignState = AccountState(
  accounts: const [
    AccountInfo(
      uuid: 'preview-account-1',
      name: 'Account Name',
      order: 0,
      isSeedAnchor: true,
      profilePictureId: kDefaultProfilePictureId,
    ),
    AccountInfo(
      uuid: 'preview-account-2',
      name: 'Account Name',
      order: 1,
      isHardware: true,
      profilePictureId: 'pfp-01',
    ),
    AccountInfo(
      uuid: 'preview-account-3',
      name: 'Account Name',
      order: 2,
      profilePictureId: 'pfp-02',
    ),
    AccountInfo(
      uuid: 'preview-account-4',
      name: 'Account Name',
      order: 3,
      profilePictureId: 'pfp-01',
    ),
  ],
  activeAccountUuid: 'preview-account-1',
  activeAddress: 'u1widgetbookaccountsaddress',
);

final _ironwoodMobileHomeAccountState = _accountsDesignState.copyWith(
  accounts: [
    for (final account in _accountsDesignState.accounts)
      account.uuid == _accountsDesignState.activeAccountUuid
          ? account.copyWith(name: 'Wallet 1')
          : account,
  ],
);

final _accountsManyState = AccountState(
  accounts: [
    const AccountInfo(
      uuid: 'preview-account-1',
      name: 'Primary Vault',
      order: 0,
      isSeedAnchor: true,
      profilePictureId: kDefaultProfilePictureId,
    ),
    for (var index = 2; index <= 20; index += 1)
      AccountInfo(
        uuid: 'preview-account-$index',
        name: index == 2 ? 'Keystone Vault' : 'Account $index',
        order: index - 1,
        isHardware: index == 2,
        profilePictureId: index.isEven ? 'pfp-02' : 'pfp-01',
      ),
  ],
  activeAccountUuid: 'preview-account-1',
  activeAddress: 'u1widgetbookaccountsaddress',
);

AccountState _ironwoodMigrationAccountState({bool isHardware = false}) {
  return AccountState(
    accounts: [
      for (final account in _accountsDesignState.accounts)
        account.uuid == _accountsDesignState.activeAccountUuid
            ? AccountInfo(
                uuid: account.uuid,
                name: 'Username',
                order: account.order,
                isHardware: isHardware,
                isSeedAnchor: account.isSeedAnchor,
                profilePictureId: account.profilePictureId,
              )
            : account,
    ],
    activeAccountUuid: _accountsDesignState.activeAccountUuid,
    activeAddress: _accountsDesignState.activeAddress,
  );
}

const _homeKeystoneAccountUuid = 'preview-keystone-account';

final _homeKeystoneState = AccountState(
  accounts: const [
    AccountInfo(
      uuid: _homeKeystoneAccountUuid,
      name: 'Keystone Vault',
      order: 0,
      isHardware: true,
      profilePictureId: 'pfp-02',
    ),
  ],
  activeAccountUuid: _homeKeystoneAccountUuid,
  activeAddress: 'u1widgetbookkeystoneaddress',
);

const _mobileHomeTabItems = [
  AppMobileTabItem(iconName: AppIcons.home, label: 'Home'),
  AppMobileTabItem(iconName: AppIcons.swapArrows, label: 'Swap'),
  AppMobileTabItem(iconName: AppIcons.history, label: 'Activity'),
  AppMobileTabItem(iconName: AppIcons.cog, label: 'Settings'),
];

AppBootstrapState _accountsBootstrap(
  AccountState accountState, {
  String initialLocation = '/accounts',
  String explorerUrlTemplate = '',
}) {
  return AppBootstrapState(
    initialLocation: initialLocation,
    initialAccountState: accountState,
    initialSyncSnapshot: AppSyncSnapshot.empty,
    network: 'main',
    rpcEndpointConfig: defaultRpcEndpointConfig('main'),
    explorerUrlTemplate: explorerUrlTemplate,
    themeMode: ThemeMode.system,
    privacyModeEnabled: false,
    isPasswordConfigured: true,
    isUnlocked: true,
    passwordRotationRecoveryFailed: false,
  );
}

AppBootstrapState _utilityBootstrap(
  String initialLocation,
  AccountState accountState,
) {
  final hasWallet = accountState.accounts.isNotEmpty;
  return AppBootstrapState(
    initialLocation: initialLocation,
    initialAccountState: accountState,
    initialSyncSnapshot: AppSyncSnapshot.empty,
    network: 'main',
    rpcEndpointConfig: defaultRpcEndpointConfig('main'),
    themeMode: ThemeMode.system,
    privacyModeEnabled: false,
    isPasswordConfigured: hasWallet,
    isUnlocked: hasWallet,
    passwordRotationRecoveryFailed: false,
  );
}

AppBootstrapState _homeBootstrap(AccountState accountState) {
  return AppBootstrapState(
    initialLocation: '/home',
    initialAccountState: accountState,
    initialSyncSnapshot: AppSyncSnapshot.empty,
    network: 'main',
    rpcEndpointConfig: defaultRpcEndpointConfig('main'),
    themeMode: ThemeMode.system,
    privacyModeEnabled: false,
    isPasswordConfigured: true,
    isUnlocked: true,
    passwordRotationRecoveryFailed: false,
  );
}

SyncState _homeSyncedState({
  String? accountUuid,
  BigInt? saplingBalance,
  BigInt? orchardBalance,
  BigInt? ironwoodBalance,
  BigInt? transparentBalance,
  bool canShieldTransparentBalance = false,
  List<rust_sync.TransactionInfo> recentTransactions = const [],
}) {
  final resolvedOrchardBalance = orchardBalance ?? BigInt.zero;
  final resolvedIronwoodBalance = ironwoodBalance ?? BigInt.zero;
  final resolvedTransparentBalance = transparentBalance ?? BigInt.zero;
  return SyncState(
    accountUuid: accountUuid ?? _accountsDesignState.activeAccountUuid,
    hasAccountScopedData: true,
    isSyncComplete: true,
    percentage: 1,
    scannedHeight: 3_428_143,
    chainTipHeight: 3_428_143,
    saplingBalance: saplingBalance,
    orchardBalance: resolvedOrchardBalance,
    ironwoodBalance: resolvedIronwoodBalance,
    transparentBalance: resolvedTransparentBalance,
    canShieldTransparentBalance: canShieldTransparentBalance,
    spendableBalance: resolvedOrchardBalance + resolvedIronwoodBalance,
    totalBalance:
        resolvedOrchardBalance +
        resolvedIronwoodBalance +
        resolvedTransparentBalance,
    recentTransactions: recentTransactions,
  );
}

rust_sync.TransactionInfo _homeTx(int index, {int? minedHeight}) {
  final seconds = BigInt.from(1800000000 + index);
  return rust_sync.TransactionInfo(
    txidHex: 'preview-home-tx-$index',
    minedHeight: BigInt.from(minedHeight ?? 1000 + index),
    expiredUnmined: false,
    accountBalanceDelta: 0,
    fee: BigInt.zero,
    feeState: rust_sync.TransactionFeeState.notApplicable,
    detailsComplete: true,
    provisional: false,
    amountIncludesFee: false,
    blockTime: seconds,
    isTransparent: false,
    txKind: 'received',
    displayAmount: BigInt.from(index) * BigInt.from(100000000),
    displayPool: 'shielded',
    activityPool: 'orchard',
    createdTime: seconds,
  );
}

rust_sync.TransactionInfo _giftCardActivityTx({
  required String txidHex,
  required String kind,
  required int seconds,
}) {
  final timestamp = BigInt.from(seconds);
  return rust_sync.TransactionInfo(
    txidHex: txidHex,
    minedHeight: BigInt.from(2000),
    expiredUnmined: false,
    accountBalanceDelta: 0,
    fee: BigInt.zero,
    feeState: rust_sync.TransactionFeeState.notApplicable,
    detailsComplete: true,
    provisional: false,
    amountIncludesFee: false,
    blockTime: timestamp,
    isTransparent: false,
    txKind: kind,
    displayAmount: BigInt.from(3_110_000_000),
    displayPool: 'shielded',
    createdTime: timestamp,
  );
}

rust_sync.MigrationStatus _previewMigrationStatus(
  String phase, {
  String? activeRunId,
  List<rust_sync.MigrationPartStatus> parts = const [],
}) {
  return rust_sync.MigrationStatus(
    phase: phase,
    activeRunId: activeRunId,
    targetValuesZatoshi: frb.Uint64List(0),
    preparedNoteCount: 0,
    denominationConfirmationCount: 0,
    denominationConfirmationTarget: 0,
    denominationSplitCompletedCount: 0,
    denominationSplitTotalCount: 0,
    pendingTxCount: 0,
    broadcastedTxCount: 0,
    confirmedTxCount: 0,
    totalCount: 0,
    signedChildPcztCount: 0,
    pendingSplitStageCount: 0,
    canAbandon: false,
    signingBatchLimit: 0,
    scheduleMeanDelayBlocks: 144,
    scheduleMaxDelayBlocks: 576,
    scheduledBroadcasts: const [],
    parts: parts,
  );
}

IronwoodMigrationFlowData _ironwoodMigrationFlowData({
  required BigInt zatoshi,
  String accountName = 'Username',
}) {
  return IronwoodMigrationFlowData(
    amountZatoshi: zatoshi,
    accountName: accountName,
    profilePictureId: kDefaultProfilePictureId,
  );
}

rust_sync.OrchardMigrationPrivatePlan _previewPrivateMigrationPlan() {
  return rust_sync.OrchardMigrationPrivatePlan(
    targetValuesZatoshi: frb.Uint64List.fromList([
      8_000_000_000,
      4_000_000_000,
      1_000_000_000,
      500_000_000,
      500_000_000,
      220_000_000,
    ]),
    totalInputZatoshi: BigInt.from(14_224_000_000),
    totalMigratableZatoshi: BigInt.from(14_220_000_000),
    orchardChangeZatoshi: BigInt.from(100_000),
    denominationSplitFeeZatoshi: BigInt.from(600_000),
    migrationFeeZatoshi: BigInt.from(600_000),
    estimatedTotalFeeZatoshi: BigInt.from(1_200_000),
    plannedBatchCount: 6,
    denominationSplitStageCount: 2,
    denominationSplitLayerCount: 2,
    signingBatchLimit: 35,
    scheduleMeanDelayBlocks: 144,
    scheduleMaxDelayBlocks: 576,
    proofReadinessDelayBlocks: 146,
    scheduledTransfers: [
      rust_sync.MigrationScheduledTransfer(
        partIndex: 1,
        valueZatoshi: BigInt.from(4_000_000_000),
        blockOffset: 144,
        blocksPerReferenceBlock: 1,
      ),
      rust_sync.MigrationScheduledTransfer(
        partIndex: 3,
        valueZatoshi: BigInt.from(500_000_000),
        blockOffset: 288,
        blocksPerReferenceBlock: 1,
      ),
      rust_sync.MigrationScheduledTransfer(
        partIndex: 0,
        valueZatoshi: BigInt.from(8_000_000_000),
        blockOffset: 432,
        blocksPerReferenceBlock: 1,
      ),
      rust_sync.MigrationScheduledTransfer(
        partIndex: 5,
        valueZatoshi: BigInt.from(220_000_000),
        blockOffset: 576,
        blocksPerReferenceBlock: 1,
      ),
      rust_sync.MigrationScheduledTransfer(
        partIndex: 4,
        valueZatoshi: BigInt.from(500_000_000),
        blockOffset: 720,
        blocksPerReferenceBlock: 1,
      ),
      rust_sync.MigrationScheduledTransfer(
        partIndex: 2,
        valueZatoshi: BigInt.from(1_000_000_000),
        blockOffset: 864,
        blocksPerReferenceBlock: 1,
      ),
    ],
  );
}

rust_sync.OrchardMigrationImmediatePlan _previewMobileImmediateMigrationPlan() {
  return rust_sync.OrchardMigrationImmediatePlan(
    totalInputZatoshi: BigInt.from(14_223_060_000),
    feeZatoshi: BigInt.from(60_000),
    migratedZatoshi: BigInt.from(14_223_000_000),
    inputNoteCount: 12,
  );
}

rust_sync.OrchardMigrationPrivatePlan _previewMobilePrivateMigrationPlan() {
  return rust_sync.OrchardMigrationPrivatePlan(
    targetValuesZatoshi: frb.Uint64List.fromList([
      4_000_000_000,
      500_000_000,
      8_000_000_000,
      100_000_000,
      500_000_000,
      1_000_000_000,
    ]),
    totalInputZatoshi: BigInt.from(14_223_000_000),
    totalMigratableZatoshi: BigInt.from(14_220_000_000),
    orchardChangeZatoshi: BigInt.zero,
    denominationSplitFeeZatoshi: BigInt.from(150_000),
    migrationFeeZatoshi: BigInt.from(150_000),
    estimatedTotalFeeZatoshi: BigInt.from(300_000),
    plannedBatchCount: 6,
    denominationSplitStageCount: 1,
    denominationSplitLayerCount: 1,
    signingBatchLimit: 35,
    scheduleMeanDelayBlocks: 144,
    scheduleMaxDelayBlocks: 960,
    proofReadinessDelayBlocks: 146,
    scheduledTransfers: [
      rust_sync.MigrationScheduledTransfer(
        partIndex: 0,
        valueZatoshi: BigInt.from(4_000_000_000),
        blockOffset: 12,
        blocksPerReferenceBlock: 1,
      ),
      rust_sync.MigrationScheduledTransfer(
        partIndex: 1,
        valueZatoshi: BigInt.from(500_000_000),
        blockOffset: 960,
        blocksPerReferenceBlock: 1,
      ),
      rust_sync.MigrationScheduledTransfer(
        partIndex: 2,
        valueZatoshi: BigInt.from(8_000_000_000),
        blockOffset: 960,
        blocksPerReferenceBlock: 1,
      ),
      rust_sync.MigrationScheduledTransfer(
        partIndex: 3,
        valueZatoshi: BigInt.from(100_000_000),
        blockOffset: 960,
        blocksPerReferenceBlock: 1,
      ),
      rust_sync.MigrationScheduledTransfer(
        partIndex: 4,
        valueZatoshi: BigInt.from(500_000_000),
        blockOffset: 960,
        blocksPerReferenceBlock: 1,
      ),
      rust_sync.MigrationScheduledTransfer(
        partIndex: 5,
        valueZatoshi: BigInt.from(1_000_000_000),
        blockOffset: 960,
        blocksPerReferenceBlock: 1,
      ),
    ],
  );
}

rust_sync.MigrationStatus _previewMobileMigrationStatus() {
  final completion = DateTime(2026, 7, 20, 10);
  const values = [
    4_000_000_000,
    500_000_000,
    8_000_000_000,
    100_000_000,
    500_000_000,
    1_000_000_000,
  ];
  const statuses = [
    'confirmed',
    'needs_input',
    'broadcasted',
    'scheduled',
    'scheduled',
    'scheduled',
  ];
  return rust_sync.MigrationStatus(
    phase: kIronwoodMigrationWaitingConfirmationsPhase,
    activeRunId: 'preview-mobile-run',
    targetValuesZatoshi: frb.Uint64List.fromList(values),
    preparedNoteCount: 6,
    denominationConfirmationCount: 3,
    denominationConfirmationTarget: 3,
    denominationSplitCompletedCount: 1,
    denominationSplitTotalCount: 1,
    pendingTxCount: 4,
    broadcastedTxCount: 2,
    confirmedTxCount: 1,
    totalCount: 6,
    signedChildPcztCount: 0,
    pendingSplitStageCount: 0,
    canAbandon: false,
    signingBatchLimit: 35,
    scheduleMeanDelayBlocks: 144,
    scheduleMaxDelayBlocks: 576,
    scheduledBroadcasts: [
      for (var i = 0; i < values.length; i++)
        rust_sync.MigrationScheduledBroadcast(
          txidHex: 'preview-mobile-tx-$i',
          valueZatoshi: BigInt.from(values[i]),
          scheduledAtMs: completion.millisecondsSinceEpoch,
          scheduledHeight: 3_000_000 + 960,
          status: statuses[i],
        ),
    ],
    parts: const [],
  );
}

rust_sync.MigrationStatus _previewMobileHomeMigrationStatus() {
  final scheduledAt = DateTime(2026, 7, 20, 10).millisecondsSinceEpoch;
  const values = [
    4_001_000_000,
    2_000_000_000,
    2_000_000_000,
    2_000_000_000,
    2_000_000_000,
    2_000_000_000,
  ];
  return rust_sync.MigrationStatus(
    phase: kIronwoodMigrationWaitingConfirmationsPhase,
    activeRunId: 'preview-mobile-home-run',
    targetValuesZatoshi: frb.Uint64List.fromList(values),
    preparedNoteCount: values.length,
    denominationConfirmationCount: 3,
    denominationConfirmationTarget: 3,
    denominationSplitCompletedCount: 1,
    denominationSplitTotalCount: 1,
    pendingTxCount: 5,
    broadcastedTxCount: 1,
    confirmedTxCount: 1,
    totalCount: values.length,
    signedChildPcztCount: 0,
    pendingSplitStageCount: 0,
    canAbandon: false,
    signingBatchLimit: 35,
    scheduleMeanDelayBlocks: 144,
    scheduleMaxDelayBlocks: 960,
    scheduledBroadcasts: [
      for (var i = 0; i < values.length; i++)
        rust_sync.MigrationScheduledBroadcast(
          txidHex: 'preview-mobile-home-tx-$i',
          valueZatoshi: BigInt.from(values[i]),
          scheduledAtMs: scheduledAt,
          scheduledHeight: 3_000_960,
          status: i == 0 ? 'confirmed' : 'scheduled',
        ),
    ],
    parts: const [],
  );
}

rust_sync.MigrationPreparationOutputStatus _previewPreparationOutput(
  int valueZatoshi,
  rust_sync.MigrationPreparationOutputKind kind, {
  int? nextRound,
}) => rust_sync.MigrationPreparationOutputStatus(
  valueZatoshi: BigInt.from(valueZatoshi),
  kind: kind,
  nextRound: nextRound,
);

rust_sync.MigrationPreparationTransactionStatus _previewPreparationTransaction({
  required int stageIndex,
  required int valueZatoshi,
  required int round,
  required int plannedHeight,
  required int projectedHeight,
  required rust_sync.MigrationPreparationTransactionState state,
  required List<rust_sync.MigrationPreparationOutputStatus> outputs,
  int? scheduledHeight,
  int? minedHeight,
  int confirmationCount = 0,
}) => rust_sync.MigrationPreparationTransactionStatus(
  stageIndex: stageIndex,
  approximateValueZatoshi: BigInt.from(valueZatoshi),
  round: round,
  feeZatoshi: BigInt.from(10_000),
  plannedHeight: plannedHeight,
  projectedHeight: projectedHeight,
  projectedCompletionHeight: (minedHeight ?? projectedHeight) + 3,
  outputs: outputs,
  state: state,
  scheduledHeight: scheduledHeight,
  minedHeight: minedHeight,
  confirmationCount: confirmationCount,
  confirmationTarget: 3,
);

rust_sync.MigrationStatus _previewPrivateMigrationStatus() {
  return rust_sync.MigrationStatus(
    phase: kIronwoodMigrationWaitingDenomConfirmationsPhase,
    activeRunId: 'preview-run',
    targetValuesZatoshi: frb.Uint64List.fromList([
      8_000_000_000,
      4_000_000_000,
      1_000_000_000,
      500_000_000,
      500_000_000,
      220_000_000,
    ]),
    preparedNoteCount: 6,
    denominationConfirmationCount: 2,
    denominationConfirmationTarget: 3,
    denominationSplitCompletedCount: 0,
    denominationSplitTotalCount: 1,
    pendingTxCount: 0,
    broadcastedTxCount: 0,
    confirmedTxCount: 0,
    totalCount: 6,
    signedChildPcztCount: 0,
    pendingSplitStageCount: 0,
    canAbandon: false,
    signingBatchLimit: 35,
    scheduleMeanDelayBlocks: 144,
    scheduleMaxDelayBlocks: 576,
    preparationMeanDelayBlocks: 24,
    scheduledBroadcasts: const [],
    preparationTransactions: [
      _previewPreparationTransaction(
        stageIndex: 0,
        valueZatoshi: 14_220_000_000,
        round: 1,
        plannedHeight: 2_999_712,
        projectedHeight: 2_999_716,
        state: rust_sync.MigrationPreparationTransactionState.completed,
        scheduledHeight: 2_999_712,
        minedHeight: 2_999_716,
        confirmationCount: 3,
        outputs: [
          _previewPreparationOutput(
            10_000_000_000,
            rust_sync.MigrationPreparationOutputKind.continuation,
            nextRound: 2,
          ),
          _previewPreparationOutput(
            4_219_990_000,
            rust_sync.MigrationPreparationOutputKind.migration,
          ),
        ],
      ),
      _previewPreparationTransaction(
        stageIndex: 1,
        valueZatoshi: 8_000_000_000,
        round: 1,
        plannedHeight: 2_999_856,
        projectedHeight: 2_999_998,
        state: rust_sync.MigrationPreparationTransactionState.confirming,
        scheduledHeight: 2_999_856,
        minedHeight: 2_999_998,
        confirmationCount: 2,
        outputs: [
          _previewPreparationOutput(
            5_000_000_000,
            rust_sync.MigrationPreparationOutputKind.migration,
          ),
          _previewPreparationOutput(
            2_999_990_000,
            rust_sync.MigrationPreparationOutputKind.change,
          ),
        ],
      ),
      _previewPreparationTransaction(
        stageIndex: 2,
        valueZatoshi: 4_000_000_000,
        round: 1,
        plannedHeight: 3_000_000,
        projectedHeight: 3_000_000,
        state: rust_sync.MigrationPreparationTransactionState.broadcasted,
        scheduledHeight: 3_000_000,
        outputs: [
          _previewPreparationOutput(
            3_999_990_000,
            rust_sync.MigrationPreparationOutputKind.migration,
          ),
        ],
      ),
      _previewPreparationTransaction(
        stageIndex: 3,
        valueZatoshi: 2_000_000_000,
        round: 1,
        plannedHeight: 3_000_144,
        projectedHeight: 3_000_144,
        state: rust_sync.MigrationPreparationTransactionState.scheduled,
        scheduledHeight: 3_000_144,
        outputs: [
          _previewPreparationOutput(
            1_999_990_000,
            rust_sync.MigrationPreparationOutputKind.migration,
          ),
        ],
      ),
      _previewPreparationTransaction(
        stageIndex: 4,
        valueZatoshi: 10_000_000_000,
        round: 2,
        plannedHeight: 3_000_171,
        projectedHeight: 3_000_171,
        state: rust_sync.MigrationPreparationTransactionState.awaitingInputs,
        outputs: [
          _previewPreparationOutput(
            9_999_990_000,
            rust_sync.MigrationPreparationOutputKind.migration,
          ),
        ],
      ),
      _previewPreparationTransaction(
        stageIndex: 5,
        valueZatoshi: 500_000_000,
        round: 2,
        plannedHeight: 3_000_195,
        projectedHeight: 3_000_195,
        state: rust_sync.MigrationPreparationTransactionState.awaitingInputs,
        outputs: [
          _previewPreparationOutput(
            499_990_000,
            rust_sync.MigrationPreparationOutputKind.change,
          ),
        ],
      ),
    ],
    parts: const [],
  );
}

rust_sync.MigrationStatus _previewPrivateMigrationTransferStatus() {
  return rust_sync.MigrationStatus(
    phase: kIronwoodMigrationWaitingConfirmationsPhase,
    activeRunId: 'preview-run',
    targetValuesZatoshi: frb.Uint64List.fromList([
      8_000_000_000,
      4_000_000_000,
      1_000_000_000,
      500_000_000,
      500_000_000,
      220_000_000,
    ]),
    preparedNoteCount: 6,
    denominationConfirmationCount: 3,
    denominationConfirmationTarget: 3,
    denominationSplitCompletedCount: 1,
    denominationSplitTotalCount: 1,
    pendingTxCount: 3,
    broadcastedTxCount: 3,
    confirmedTxCount: 2,
    totalCount: 6,
    signedChildPcztCount: 0,
    pendingSplitStageCount: 0,
    canAbandon: false,
    signingBatchLimit: 35,
    scheduleMeanDelayBlocks: 144,
    scheduleMaxDelayBlocks: 576,
    estimatedCompletionHeight: 3_000_216,
    scheduledBroadcasts: [
      rust_sync.MigrationScheduledBroadcast(
        txidHex: 'preview-txid',
        valueZatoshi: BigInt.from(1_000_000_000),
        scheduledAtMs: DateTime(2026, 7, 18, 12).millisecondsSinceEpoch,
        scheduledHeight: 3_000_144,
        status: 'scheduled',
      ),
    ],
    parts: [
      _previewMigrationPart(
        1,
        4_000_000_000,
        rust_sync.MigrationPartState.completed,
        scheduleOrder: 3,
        scheduledHeight: 3_000_100,
      ),
      _previewMigrationPart(
        4,
        500_000_000,
        rust_sync.MigrationPartState.migrating,
        scheduleOrder: 0,
        scheduledHeight: 3_000_200,
      ),
      _previewMigrationPart(
        0,
        8_000_000_000,
        rust_sync.MigrationPartState.scheduled,
        scheduleOrder: 1,
        scheduledHeight: 3_000_300,
      ),
      _previewMigrationPart(
        5,
        220_000_000,
        rust_sync.MigrationPartState.scheduled,
        scheduleOrder: 2,
        scheduledHeight: 3_000_400,
      ),
      _previewMigrationPart(
        3,
        500_000_000,
        rust_sync.MigrationPartState.scheduled,
        scheduleOrder: 4,
        scheduledHeight: 3_000_500,
      ),
      _previewMigrationPart(
        2,
        1_000_000_000,
        rust_sync.MigrationPartState.scheduled,
        scheduleOrder: 5,
        scheduledHeight: 3_000_600,
      ),
    ],
  );
}

rust_sync.MigrationStatus _previewPrivateMigrationNeedsInputStatus() {
  return rust_sync.MigrationStatus(
    phase: kIronwoodMigrationReadyToMigratePhase,
    activeRunId: 'preview-run',
    targetValuesZatoshi: frb.Uint64List.fromList([
      8_000_000_000,
      4_000_000_000,
      1_000_000_000,
      500_000_000,
      500_000_000,
      220_000_000,
    ]),
    preparedNoteCount: 6,
    denominationConfirmationCount: 3,
    denominationConfirmationTarget: 3,
    denominationSplitCompletedCount: 1,
    denominationSplitTotalCount: 1,
    pendingTxCount: 4,
    broadcastedTxCount: 1,
    confirmedTxCount: 1,
    totalCount: 6,
    signedChildPcztCount: 2,
    pendingSplitStageCount: 0,
    canAbandon: false,
    signingBatchLimit: 35,
    scheduleMeanDelayBlocks: 144,
    scheduleMaxDelayBlocks: 576,
    scheduledBroadcasts: const [],
    parts: [
      _previewMigrationPart(
        0,
        4_000_000_000,
        rust_sync.MigrationPartState.completed,
      ),
      _previewMigrationPart(
        1,
        500_000_000,
        rust_sync.MigrationPartState.needsInput,
      ),
      _previewMigrationPart(
        2,
        8_000_000_000,
        rust_sync.MigrationPartState.migrating,
      ),
      _previewMigrationPart(
        3,
        220_000_000,
        rust_sync.MigrationPartState.scheduled,
      ),
      _previewMigrationPart(
        4,
        500_000_000,
        rust_sync.MigrationPartState.scheduled,
      ),
      _previewMigrationPart(
        5,
        1_000_000_000,
        rust_sync.MigrationPartState.scheduled,
      ),
    ],
  );
}

rust_sync.MigrationStatus _previewPostPrepareWaitingStatus() =>
    _previewPostPrepareStatus(
      phase: kIronwoodMigrationReadyToMigratePhase,
      parts: _previewPostPrepareParts(),
      proofReady: false,
    );

rust_sync.MigrationStatus _previewPostPrepareSigningStatus() =>
    _previewPostPrepareStatus(
      phase: kIronwoodMigrationReadyToMigratePhase,
      parts: _previewPostPrepareParts(
        firstState: rust_sync.MigrationPartState.needsInput,
      ),
      proofReady: true,
      currentSigningPartIndices: const [0, 1, 2],
    );

rust_sync.MigrationStatus _previewPostPrepareProgressedStatus() =>
    _previewPostPrepareStatus(
      phase: kIronwoodMigrationBroadcastScheduledPhase,
      parts: _previewPostPrepareParts(completedNoteCount: 1),
    );

rust_sync.MigrationStatus _previewPostPrepareActiveStatus() =>
    _previewPostPrepareStatus(
      phase: kIronwoodMigrationWaitingConfirmationsPhase,
      parts: _previewPostPrepareParts(
        completedNoteCount: 1,
        activeNoteIndex: 1,
      ),
    );

const _migrationSchedulePreviewValues = <int>[
  4_000_000_000,
  1_000_000_000,
  215_000_000,
  3_500_000_000,
  400_000_000,
  100_000_000,
  100_000_000,
  100_000_000,
  585_000_000,
];

rust_sync.MigrationStatus _previewMigrationScheduleStatus() {
  final parts = [
    for (var index = 0; index < _migrationSchedulePreviewValues.length; index++)
      _previewMigrationPart(
        index,
        _migrationSchedulePreviewValues[index],
        index < 4
            ? rust_sync.MigrationPartState.completed
            : index == 4
            ? rust_sync.MigrationPartState.confirming
            : rust_sync.MigrationPartState.preparing,
        scheduleOrder: index,
        scheduledHeight: 3_000_030 + index * 18,
        confirmationCount: index == 4 ? 1 : null,
      ),
  ];
  return rust_sync.MigrationStatus(
    phase: kIronwoodMigrationBroadcastScheduledPhase,
    activeRunId: 'migration-schedule-preview-run',
    targetValuesZatoshi: frb.Uint64List.fromList(
      _migrationSchedulePreviewValues,
    ),
    preparedNoteCount: parts.length,
    denominationConfirmationCount: 3,
    denominationConfirmationTarget: 3,
    denominationSplitCompletedCount: 1,
    denominationSplitTotalCount: 1,
    pendingTxCount: 5,
    broadcastedTxCount: 5,
    confirmedTxCount: 4,
    totalCount: parts.length,
    signedChildPcztCount: 4,
    pendingSplitStageCount: 0,
    canAbandon: false,
    signingBatchLimit: 8,
    scheduleMeanDelayBlocks: 108,
    scheduleMaxDelayBlocks: 432,
    nextProofWindowHeight: 3_000_144,
    nextProofWindowPartIndices: frb.Uint32List.fromList(const [5, 6, 7, 8]),
    proofReady: false,
    estimatedCompletionHeight: 3_000_216,
    scheduledBroadcasts: const [],
    parts: parts,
  );
}

/// A run early enough that Rust has only committed a height to the parts it has
/// already signed and promoted. The rest arrive as `preparing` with no height,
/// which is what the schedule surface has to project a cadence for.
rust_sync.MigrationStatus _previewMigrationSchedulePendingStatus() {
  const assignedHeights = <int?>[
    2_999_930,
    2_999_948,
    2_999_966,
    3_000_120,
    null,
    null,
    null,
    null,
    null,
  ];
  final parts = [
    for (var index = 0; index < _migrationSchedulePreviewValues.length; index++)
      _previewMigrationPart(
        index,
        _migrationSchedulePreviewValues[index],
        index < 2
            ? rust_sync.MigrationPartState.completed
            : index == 2
            ? rust_sync.MigrationPartState.confirming
            : index == 3
            ? rust_sync.MigrationPartState.scheduled
            : rust_sync.MigrationPartState.preparing,
        scheduleOrder: index,
        scheduledHeight: assignedHeights[index],
        confirmationCount: index == 2 ? 1 : null,
      ),
  ];
  return rust_sync.MigrationStatus(
    phase: kIronwoodMigrationWaitingConfirmationsPhase,
    activeRunId: 'migration-schedule-pending-preview-run',
    targetValuesZatoshi: frb.Uint64List.fromList(
      _migrationSchedulePreviewValues,
    ),
    preparedNoteCount: parts.length,
    denominationConfirmationCount: 3,
    denominationConfirmationTarget: 3,
    denominationSplitCompletedCount: 1,
    denominationSplitTotalCount: 1,
    pendingTxCount: 4,
    broadcastedTxCount: 3,
    confirmedTxCount: 2,
    totalCount: parts.length,
    signedChildPcztCount: 0,
    pendingSplitStageCount: 0,
    canAbandon: false,
    signingBatchLimit: 8,
    scheduleMeanDelayBlocks: 108,
    scheduleMaxDelayBlocks: 432,
    scheduledBroadcasts: const [],
    parts: parts,
  );
}

const _postPrepareNoteValues = <int>[
  4_000_000_000,
  3_500_000_000,
  2_500_000_000,
];

List<rust_sync.MigrationPartStatus> _previewPostPrepareParts({
  rust_sync.MigrationPartState firstState =
      rust_sync.MigrationPartState.scheduled,
  int completedNoteCount = 0,
  int? activeNoteIndex,
}) => [
  for (var index = 0; index < _postPrepareNoteValues.length; index++)
    _previewMigrationPart(
      index,
      _postPrepareNoteValues[index],
      index < completedNoteCount
          ? rust_sync.MigrationPartState.completed
          : index == activeNoteIndex
          ? rust_sync.MigrationPartState.confirming
          : index == 0
          ? firstState
          : rust_sync.MigrationPartState.scheduled,
    ),
];

rust_sync.MigrationStatus _previewPostPrepareStatus({
  required String phase,
  required List<rust_sync.MigrationPartStatus> parts,
  bool? proofReady,
  List<int> currentSigningPartIndices = const [],
}) => rust_sync.MigrationStatus(
  phase: phase,
  activeRunId: 'post-prepare-preview-run',
  targetValuesZatoshi: frb.Uint64List.fromList(_postPrepareNoteValues),
  preparedNoteCount: _postPrepareNoteValues.length,
  denominationConfirmationCount: 3,
  denominationConfirmationTarget: 3,
  denominationSplitCompletedCount: 1,
  denominationSplitTotalCount: 1,
  pendingTxCount: _postPrepareNoteValues.length,
  broadcastedTxCount: 1,
  confirmedTxCount: parts
      .where((part) => part.state == rust_sync.MigrationPartState.completed)
      .length,
  totalCount: _postPrepareNoteValues.length,
  signedChildPcztCount: 0,
  pendingSplitStageCount: 0,
  canAbandon: false,
  signingBatchLimit: 8,
  scheduleMeanDelayBlocks: 108,
  scheduleMaxDelayBlocks: 432,
  proofReady: proofReady,
  currentSigningPartIndices: currentSigningPartIndices.isEmpty
      ? null
      : frb.Uint32List.fromList(currentSigningPartIndices),
  scheduledBroadcasts: const [],
  parts: parts,
);

rust_sync.MigrationPartStatus _previewMigrationPart(
  int partIndex,
  int valueZatoshi,
  rust_sync.MigrationPartState state, {
  int? scheduleOrder,
  int? scheduledHeight,
  int? confirmationCount,
}) {
  return rust_sync.MigrationPartStatus(
    partIndex: partIndex,
    scheduleOrder: scheduleOrder,
    valueZatoshi: BigInt.from(valueZatoshi),
    state: state,
    scheduledHeight: scheduledHeight,
    confirmationCount:
        confirmationCount ??
        (state == rust_sync.MigrationPartState.completed ? 3 : 0),
    confirmationTarget: 3,
  );
}

class _PreviewNetworkPrivacyNotifier extends NetworkPrivacyNotifier {
  _PreviewNetworkPrivacyNotifier(this.initialState);

  final NetworkPrivacyState initialState;

  @override
  NetworkPrivacyState build() => initialState;

  @override
  Future<void> setTorEnabled(bool enabled) async {}
}

class _PreviewAccountNotifier extends AccountNotifier {
  _PreviewAccountNotifier(this.initialState);

  final AccountState initialState;

  @override
  FutureOr<AccountState> build() => initialState;

  @override
  Future<void> switchAccount(String uuid) async {
    final prev = state.value ?? initialState;
    state = AsyncData(prev.copyWith(activeAccountUuid: uuid));
  }

  @override
  Future<void> renameAccount(String uuid, String newName) async {
    final prev = state.value ?? initialState;
    state = AsyncData(
      prev.copyWith(
        accounts: [
          for (final account in prev.accounts)
            if (account.uuid == uuid)
              account.copyWith(name: newName)
            else
              account,
        ],
      ),
    );
  }

  @override
  Future<void> updateProfilePicture(
    String uuid,
    String profilePictureId,
  ) async {
    final prev = state.value ?? initialState;
    state = AsyncData(
      prev.copyWith(
        accounts: [
          for (final account in prev.accounts)
            if (account.uuid == uuid)
              account.copyWith(profilePictureId: profilePictureId)
            else
              account,
        ],
      ),
    );
  }

  @override
  Future<void> removeAccount(
    String uuid, {
    int? confirmedUnsharedGiftCardCount,
  }) async {
    final prev = state.value ?? initialState;
    final updated = [
      for (final account in prev.accounts)
        if (account.uuid != uuid) account,
    ];
    state = AsyncData(prev.copyWith(accounts: updated));
  }

  @override
  Future<void> resetWallet({int? confirmedUnsharedGiftCardCount}) async {
    state = const AsyncData(AccountState());
  }
}

class _PreviewMigrationCoordinator extends IronwoodMigrationCoordinator {
  _PreviewMigrationCoordinator({required this.accountUuid, this.status});

  final String? accountUuid;
  final rust_sync.MigrationStatus? status;

  @override
  IronwoodMigrationCoordinatorState build() {
    final uuid = accountUuid;
    final previewStatus = status;
    return IronwoodMigrationCoordinatorState(
      statuses: uuid == null || previewStatus == null
          ? const {}
          : {uuid: previewStatus},
    );
  }

  @override
  Future<void> recover(String accountUuid) async {
    state = state.copyWith(
      errors: Map<String, String>.from(state.errors)..remove(accountUuid),
    );
  }
}

class _PreviewSyncNotifier extends SyncNotifier {
  _PreviewSyncNotifier(this.activeAccountUuid, {this.initialState});

  final String? activeAccountUuid;
  final SyncState? initialState;

  @override
  Future<SyncState> build() async =>
      initialState ??
      SyncState(
        accountUuid: activeAccountUuid,
        hasAccountScopedData: activeAccountUuid != null,
        isSyncing: true,
        percentage: 0.34,
        remainingScanBlocks: 66,
        totalBalance: BigInt.from(14223000000),
      );

  @override
  Future<void> refreshAfterSend() async {}

  @override
  Future<void> refreshAfterAccountSwitch() async {}

  @override
  Future<WalletMutationSyncPause> pauseForWalletMutation({
    FutureOr<void> Function()? onStoppingSync,
  }) async {
    return const WalletMutationSyncPause(
      hadActiveSync: false,
      hadPolling: false,
      hadMempoolObserver: false,
    );
  }

  @override
  void resumeAfterWalletMutation(
    WalletMutationSyncPause pause, {
    bool forceRestart = false,
  }) {}

  @override
  Future<void> clearSensitiveStateForLock() async {}
}

class _PreviewShieldSyncNotifier extends _PreviewSyncNotifier {
  _PreviewShieldSyncNotifier(super.activeAccountUuid, {super.initialState});

  void finishShielding(BigInt amount) {
    final current = state.value!;
    state = AsyncData(
      current.copyWith(
        orchardBalance: current.orchardBalance + amount,
        transparentBalance: BigInt.zero,
        canShieldTransparentBalance: false,
        shieldTransparentAmount: BigInt.zero,
        shieldTransparentFee: BigInt.zero,
      ),
    );
  }
}

class _PreviewPrivacyModeNotifier extends PrivacyModeNotifier {
  @override
  Future<void> set(bool enabled) async {
    state = enabled;
  }
}

class _PreviewZecMarketDataSource implements ZecMarketDataSource {
  const _PreviewZecMarketDataSource(this.data);

  final ZecMarketData? data;

  @override
  Future<ZecMarketData?> fetchMarketData() async => data;
}

class _PreviewReceiveAddressService implements ReceiveAddressService {
  const _PreviewReceiveAddressService();

  @override
  Future<String> loadBonsaiReceiveAddress(String accountUuid) async {
    throw UnsupportedError('Bonsai Regtest is unavailable in this fixture.');
  }

  @override
  Future<String?> readCachedBonsaiReceiveAddress(String accountUuid) async =>
      null;

  @override
  Future<String> prepareBonsaiReceiveAddress(
    String accountUuid, {
    HardwareKeyPolicy policy = HardwareKeyPolicy.storedOnly,
  }) => loadBonsaiReceiveAddress(accountUuid);

  @override
  String? getCachedTransparentAddress(String accountUuid) =>
      't1WidgetbookTransparentAddress';

  @override
  Future<String> loadShieldedAddress({
    required String accountUuid,
    String? currentShieldedAddress,
  }) async {
    return currentShieldedAddress?.isNotEmpty == true
        ? currentShieldedAddress!
        : 'u1widgetbookaccountsaddress';
  }

  @override
  Future<String> loadTransparentReceiveAddress({
    required String accountUuid,
  }) async {
    return 't1WidgetbookTransparentAddress';
  }

  @override
  Future<String> reserveOrchardAddress({required String accountUuid}) async {
    return 'u1widgetbookaccountsreservedaddress';
  }

  @override
  Future<String> renewShieldedAddress({required String accountUuid}) async {
    return 'u1widgetbookaccountsrenewedaddress';
  }
}

Widget buildGiftCardClaimTransitionPreview(BuildContext context) =>
    const _GiftCardProgressPreview(confirmations: 0, interactive: true);

Widget buildGiftCardClaimDetailTransitionPreview(BuildContext context) =>
    const _GiftCardProgressPreview(
      confirmations: 0,
      interactive: true,
      detail: true,
    );

Widget buildGiftCardCreatingActivityPreview(BuildContext context) =>
    const _GiftCardProgressPreview(creating: true, confirmations: 0);
Widget buildGiftCardCreatedActivityPreview(BuildContext context) =>
    const _GiftCardProgressPreview(creating: true, confirmations: 1);
Widget buildGiftCardClaimBroadcastPreview(BuildContext context) =>
    const _GiftCardProgressPreview(confirmations: 0);
Widget buildGiftCardClaimOneConfirmationPreview(BuildContext context) =>
    const _GiftCardProgressPreview(confirmations: 1);
Widget buildGiftCardClaimFiveConfirmationsPreview(BuildContext context) =>
    const _GiftCardProgressPreview(confirmations: 5);
Widget buildGiftCardClaimCompletePreview(BuildContext context) =>
    const _GiftCardProgressPreview(confirmations: 6);
Widget buildGiftCardCreatingDetailPreview(BuildContext context) =>
    const _GiftCardProgressPreview(
      creating: true,
      confirmations: 0,
      detail: true,
    );
Widget buildGiftCardCreatedDetailPreview(BuildContext context) =>
    const _GiftCardProgressPreview(
      creating: true,
      confirmations: 1,
      detail: true,
    );
Widget buildGiftCardRedeemingDetailPreview(BuildContext context) =>
    const _GiftCardProgressPreview(confirmations: 0, detail: true);
Widget buildGiftCardRedeemedDetailPreview(BuildContext context) =>
    const _GiftCardProgressPreview(confirmations: 1, detail: true);

/// Uses the production Activity and receipt screens with an isolated wallet.
/// A broadcast-only claim intentionally has no wallet transaction to render.
class _GiftCardProgressPreview extends StatefulWidget {
  const _GiftCardProgressPreview({
    this.creating = false,
    required this.confirmations,
    this.detail = false,
    this.interactive = false,
  });
  final bool interactive;
  final bool creating;
  final int confirmations;
  final bool detail;

  @override
  State<_GiftCardProgressPreview> createState() =>
      _GiftCardProgressPreviewState();
}

class _GiftCardProgressPreviewState extends State<_GiftCardProgressPreview> {
  late final GoRouter _router;
  late rust_sync.TransactionInfo _transaction;
  late List<rust_sync.TransactionInfo> _history;
  late GiftCardActivityIndex _index;
  late GiftCardActivityMetadata _metadata;
  final _timestamp = DateTime.now().toUtc();
  late int _stage;

  static const _stages = [
    'Broadcast',
    'Detected',
    '1 conf',
    '5 conf',
    '6 conf',
  ];

  void _updateFixture() {
    final txid = widget.creating
        ? List.filled(32, '12').join()
        : List.generate(
            32,
            (index) => (31 - index).toRadixString(16).padLeft(2, '0'),
          ).join();
    final amount = BigInt.from(445000000);
    final mined = _stage >= 2;
    final seconds = BigInt.from(_timestamp.millisecondsSinceEpoch ~/ 1000);
    _transaction = rust_sync.TransactionInfo(
      txidHex: txid,
      minedHeight: mined ? BigInt.from(100) : BigInt.zero,
      expiredUnmined: false,
      accountBalanceDelta: widget.creating ? -445010000 : 445000000,
      fee: widget.creating || _stage == 4 ? BigInt.from(10000) : BigInt.zero,
      feeState: rust_sync.TransactionFeeState.known,
      detailsComplete: true,
      provisional: false,
      amountIncludesFee: false,
      blockTime: mined ? seconds + BigInt.from(75) : BigInt.zero,
      isTransparent: false,
      txKind: widget.creating
          ? 'sent'
          : mined
          ? 'received'
          : 'receiving',
      displayAmount: amount,
      displayPool: 'ironwood',
      // Incoming mempool observations do not know the sender's creation time.
      createdTime: widget.creating ? seconds : BigInt.zero,
    );
    _history = [
      if (widget.creating || _stage > 0) _transaction,
      if (widget.interactive)
        rust_sync.TransactionInfo(
          txidHex: List.filled(32, '56').join(),
          minedHeight: BigInt.from(90),
          expiredUnmined: false,
          accountBalanceDelta: 100000000,
          fee: BigInt.zero,
          feeState: rust_sync.TransactionFeeState.notApplicable,
          detailsComplete: true,
          provisional: false,
          amountIncludesFee: false,
          blockTime: seconds - BigInt.from(30),
          isTransparent: false,
          txKind: 'received',
          displayAmount: BigInt.from(100000000),
          displayPool: 'ironwood',
          createdTime: BigInt.zero,
        ),
    ];
    if (widget.creating) {
      _metadata = GiftCardActivityMetadata(
        kind: GiftCardActivityKind.created,
        claimFeeReserveZatoshi: BigInt.from(10000),
        amountZatoshi: amount,
        artworkId: 'ruby',
        message: 'A little something for you.',
        fiatSnapshot: const PaymentLinkFiatSnapshot(amount: 142.23),
      );
      _index = GiftCardActivityIndex(
        createdTxids: {txid},
        createdMetadataByTxid: {txid: _metadata},
      );
    } else {
      _index = GiftCardActivityIndex.forAccount(
        accountUuid: _accountsDesignState.activeAccountUuid!,
        createdRecords: const [],
        receivedRecords: [
          PaymentLinkReceivedRecord(
            network: 'main',
            address: 'preview-gift-card',
            amountZatoshi: amount,
            createdAt: _timestamp.subtract(const Duration(days: 1)),
            artworkId: 'ruby',
            message: 'A little something for you.',
            fiatSnapshot: const PaymentLinkFiatSnapshot(amount: 142.23),
            status: mined
                ? PaymentLinkReceivedStatus.received
                : PaymentLinkReceivedStatus.receiving,
            claimLink: null,
            destinationAccountUuid: _accountsDesignState.activeAccountUuid,
            claimTxids: txid,
            claimSubmittedAt: _timestamp,
            claimDestinationPool: 'ironwood',
            updatedAt: _timestamp.add(Duration(seconds: _stage * 75)),
          ),
        ],
      );
      _metadata = _index.metadataFor(_transaction)!;
    }
  }

  @override
  void initState() {
    super.initState();
    _stage = widget.confirmations == 0
        ? 0
        : widget.confirmations == 1
        ? 2
        : widget.confirmations == 5
        ? 3
        : 4;
    _updateFixture();
    final initialTransaction = _index
        .withPendingClaims(_history)
        .firstWhere((transaction) => _index.kindFor(transaction) != null);
    final txid = initialTransaction.txidHex;
    _router = GoRouter(
      initialLocation: widget.detail ? '/activity/tx/$txid' : '/activity',
      routes: [
        GoRoute(
          path: '/activity',
          builder: (_, _) =>
              MobileActivityScreen(historyLoader: (_) async => _history),
        ),
        GoRoute(
          path: '/activity/tx/:txid',
          builder: (_, state) {
            final args = state.extra as MobileTransactionStatusArgs?;
            return MobileTransactionStatusScreen(
              args:
                  args ??
                  MobileTransactionStatusArgs(
                    txidHex: txid,
                    txKind: initialTransaction.txKind,
                    initialTransaction: initialTransaction,
                    giftCard: _metadata,
                  ),
              historyLoader: (_, _) async => _history,
              detailLoader: (_, _) async => null,
            );
          },
        ),
      ],
    );
  }

  @override
  void dispose() {
    _router.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final accountUuid = _accountsDesignState.activeAccountUuid;
    return ProviderScope(
      overrides: [
        swapFeatureEnabledProvider.overrideWithValue(true),
        appBootstrapProvider.overrideWithValue(
          _homeBootstrap(_accountsDesignState),
        ),
        accountProvider.overrideWith(
          () => _PreviewAccountNotifier(_accountsDesignState),
        ),
        syncProvider.overrideWith(
          () => _GiftCardPreviewSyncNotifier(
            accountUuid,
            initialState: _homeSyncedState(
              orchardBalance: BigInt.from(1000000000),
              recentTransactions: _history,
            ),
          ),
        ),
        privacyModeProvider.overrideWith(_PreviewPrivacyModeNotifier.new),
        giftCardActivityIndexProvider.overrideWith((ref, _) async => _index),
        swapActivityRowItemsProvider.overrideWith((ref, _) async => const []),
        addressBookProvider.overrideWith(_GiftCardPreviewAddressBook.new),
        ownAccountAddressesProvider.overrideWith((ref) async => const {}),
      ],
      child: MaterialApp.router(
        routerConfig: _router,
        debugShowCheckedModeBanner: false,
        // Keep the Widgetbook locale selection inside this nested app.
        locale: Localizations.maybeLocaleOf(context),
        supportedLocales: appSupportedLocales(preview: true),
        localizationsDelegates: appLocalizationsDelegates,
        builder: (context, child) => _MobilePreviewFrame(
          child: Material(
            color: context.colors.background.window,
            child: Consumer(
              builder: (context, ref, _) => Column(
                children: [
                  if (widget.interactive)
                    Padding(
                      padding: const EdgeInsets.all(AppSpacing.s),
                      child: Wrap(
                        spacing: AppSpacing.xxs,
                        runSpacing: AppSpacing.xxs,
                        children: [
                          for (var stage = 0; stage < _stages.length; stage++)
                            AppButton(
                              key: ValueKey('gift_card_stage_$stage'),
                              size: AppButtonSize.small,
                              variant: stage == _stage
                                  ? AppButtonVariant.primary
                                  : AppButtonVariant.secondary,
                              onPressed: () {
                                setState(() {
                                  _stage = stage;
                                  _updateFixture();
                                });
                                ref.invalidate(
                                  giftCardActivityIndexProvider(accountUuid!),
                                );
                                (ref.read(syncProvider.notifier)
                                        as _GiftCardPreviewSyncNotifier)
                                    .updateHistory(_history);
                              },
                              child: Text(_stages[stage]),
                            ),
                        ],
                      ),
                    ),
                  Expanded(child: child!),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _GiftCardPreviewAddressBook extends AddressBookNotifier {
  @override
  AddressBookState build() => const AddressBookState();
}

class _GiftCardPreviewSyncNotifier extends _PreviewSyncNotifier {
  _GiftCardPreviewSyncNotifier(super.accountUuid, {super.initialState});

  void updateHistory(List<rust_sync.TransactionInfo> transactions) {
    final current = state.value;
    if (current != null) {
      state = AsyncData(current.copyWith(recentTransactions: transactions));
    }
  }
}

/// Steady state of the private recovery control. The mobile counterpart is
/// `buildMobileSettingsFooterUseCase`, which already scrolls to the same
/// group, so there is no separate mobile fixture.
Widget buildSettingsRecoveryUseCase(BuildContext context) =>
    _buildSettingsMainUseCase(
      const NetworkPrivacyState.off(),
      initialScrollOffset: 900,
    );

Widget buildSettingsRecoveryChangingUseCase(BuildContext context) =>
    _buildSettingsMainUseCase(
      const NetworkPrivacyState.off(),
      recoveryChanging: true,
      initialScrollOffset: 900,
    );
Widget buildMobileSettingsRecoveryChangingUseCase(BuildContext context) =>
    _buildMobileSettingsFooterUseCase(recoveryChanging: true);

class _PreviewEnhancePirEnabled extends EnhancePirNotifier {
  @override
  bool build() => true;
}

class _PreviewPrivateQueries extends EnhancePirNotifier {
  _PreviewPrivateQueries(this.enabled);
  final bool enabled;
  @override
  bool build() => enabled;
}

class _PreviewEnhancePirChanging extends EnhancePirTransitionNotifier {
  @override
  EnhancePirTransition? build() => EnhancePirTransition.changing;
}

Widget buildWelcomePrivateQueriesEnabledUseCase(BuildContext context) =>
    _buildWelcomeNetworkSettingsUseCase(
      const NetworkPrivacyState.off(),
      recoveryEnabled: true,
    );
Widget buildWelcomePrivateQueriesChangingUseCase(BuildContext context) =>
    _buildWelcomeNetworkSettingsUseCase(
      const NetworkPrivacyState.off(),
      recoveryChanging: true,
    );

class _PreviewWelcomePrivacy extends EnhancePirNotifier {
  _PreviewWelcomePrivacy(this.enabled);
  final bool enabled;
  @override
  bool build() => enabled;
  @override
  Future<void> set(bool enabled) async => state = enabled;
}

/// Home harness for the Gift walkthrough; all wallet lifecycle data comes from
/// its in-memory parent fixture, including the pending claim Activity row.
Widget buildMobileGiftHomeReviewUseCase(
  BuildContext context, {
  AccountInfo? account,
}) {
  final gift =
      account ??
      const AccountInfo(
        uuid: 'gift-preview',
        name: 'My gift wallet',
        order: 0,
        setupPending: true,
        giftEducationPending: true,
      );
  return _buildMobileHomeUseCase(
    accountState: AccountState(
      accounts: [gift],
      activeAccountUuid: gift.uuid,
      activeAddress: 'u1preview',
    ),
    syncState: SyncState(accountUuid: gift.uuid),
    inheritWalletState: true,
    votingVisible: false,
    swapEnabled: false,
  );
}

Widget buildMobileSettingsViewingKeyQrUseCase(BuildContext context) =>
    buildMobileSettingsViewingKeyRevealUseCase(
      context,
      format: ViewingKeyFormat.qr,
    );
Widget buildMobileSettingsIncomingViewingKeyUseCase(BuildContext context) =>
    buildMobileSettingsViewingKeyRevealUseCase(
      context,
      type: ViewingKeyType.incoming,
      format: ViewingKeyFormat.text,
    );
Widget buildMobileSettingsIncomingViewingKeyQrUseCase(BuildContext context) =>
    buildMobileSettingsViewingKeyRevealUseCase(
      context,
      type: ViewingKeyType.incoming,
      format: ViewingKeyFormat.qr,
    );

Widget buildSettingsViewingKeyQrUseCase(BuildContext context) =>
    buildSettingsViewingKeyRevealUseCase(context, format: ViewingKeyFormat.qr);
Widget buildSettingsIncomingViewingKeyUseCase(BuildContext context) =>
    buildSettingsViewingKeyRevealUseCase(
      context,
      type: ViewingKeyType.incoming,
      format: ViewingKeyFormat.text,
    );
Widget buildSettingsIncomingViewingKeyQrUseCase(BuildContext context) =>
    buildSettingsViewingKeyRevealUseCase(
      context,
      type: ViewingKeyType.incoming,
      format: ViewingKeyFormat.qr,
    );

Widget buildSettingsViewingKeyTextUseCase(BuildContext context) =>
    buildSettingsViewingKeyRevealUseCase(
      context,
      format: ViewingKeyFormat.text,
    );

Widget buildMobileSettingsViewingKeyTextUseCase(BuildContext context) =>
    buildMobileSettingsViewingKeyRevealUseCase(
      context,
      format: ViewingKeyFormat.text,
    );

Widget buildSettingsViewingKeyChoiceUseCase(BuildContext context) =>
    buildSettingsViewingKeyRevealUseCase(context, type: null);

Widget buildMobileSettingsViewingKeyChoiceUseCase(BuildContext context) =>
    buildMobileSettingsViewingKeyRevealUseCase(context, type: null);

// ── Post-quantum storage (Bonsai Regtest) ─────────────────────────────

final _previewQuantumSafeMove = QuantumSafeMoveIn(
  accountUuid: 'preview-account-1',
  address: 'turegtest1qx8f9d2k7m2pq4vz6wl0n3h5s8t2c7r9y4e6u1a3j5g7b9d2k7m2xa0',
  amountZatoshi: BigInt.from(18085000),
  feeZatoshi: BigInt.from(15000),
);

SyncState _quantumSafeStorageState({required bool funded}) =>
    _homeSyncedState(
      orchardBalance: BigInt.from(1230000000),
      transparentBalance: BigInt.from(18100000),
    ).copyWith(
      quantumSafeTotalBalance: BigInt.from(funded ? 120000000 : 0),
      quantumSafeBalance: BigInt.from(funded ? 105000000 : 0),
      hasQuantumSafeBalanceData: true,
    );

Widget _buildQuantumSafeUseCase(
  String path,
  Widget screen, {
  required bool mobile,
  bool funded = true,
  SyncState? syncState,
}) => ProviderScope(
  overrides: [
    postQuantumActiveProvider.overrideWithValue(true),
    vaultFeeProvider.overrideWith(
      (ref, query) => _previewQuantumSafeMove.feeZatoshi,
    ),
    vaultCachedReceiverProvider.overrideWith(
      (ref, account) async => _vaultAddress,
    ),
    postQuantumWithdrawReceiverProvider.overrideWithValue(
      (ref, account) async => _accountsDesignState.activeAddress!,
    ),
    postQuantumWithdrawMaxProvider.overrideWithValue(
      (ref, account, address) async => BigInt.from(14313056200),
    ),
    zecHomeUsdUnitPriceProvider.overrideWithValue(70),
    quantumSafeMoveInLoaderProvider.overrideWithValue(
      (ref, account) async => _previewQuantumSafeMove,
    ),
    appBootstrapProvider.overrideWithValue(
      _accountsBootstrap(_accountsDesignState, initialLocation: path),
    ),
    accountProvider.overrideWith(
      () => _PreviewAccountNotifier(_accountsDesignState),
    ),
    syncProvider.overrideWith(
      () => _PreviewSyncNotifier(
        _accountsDesignState.activeAccountUuid,
        initialState: syncState ?? _quantumSafeStorageState(funded: funded),
      ),
    ),
  ],
  child: mobile
      ? _MobilePreviewFrame(child: screen)
      : _SettingsSubScreenHarness(path: path, screen: screen),
);

Widget buildQuantumSafeStorageEmptyUseCase(BuildContext context) =>
    _buildQuantumSafeUseCase(
      kQuantumSafeStorageRoute,
      const QuantumSafeStorageScreen(),
      mobile: false,
      funded: false,
    );

Widget buildQuantumSafeStorageUseCase(BuildContext context) =>
    _buildQuantumSafeUseCase(
      kQuantumSafeStorageRoute,
      const QuantumSafeStorageScreen(),
      mobile: false,
    );

Widget buildQuantumSafeMoveInUseCase(BuildContext context) =>
    _buildQuantumSafeUseCase(
      kQuantumSafeMoveInRoute,
      const QuantumSafeMoveInScreen(),
      mobile: false,
    );

Widget buildQuantumSafeBeforeMoveUseCase(BuildContext context) =>
    _buildQuantumSafeUseCase(
      kQuantumSafeBeforeMoveRoute,
      QuantumSafeBeforeMoveScreen(move: _previewQuantumSafeMove),
      mobile: false,
    );

Widget buildMobileQuantumSafeStorageEmptyUseCase(BuildContext context) =>
    _buildQuantumSafeUseCase(
      kQuantumSafeStorageRoute,
      const QuantumSafeStorageScreen(),
      mobile: true,
      funded: false,
    );

Widget buildMobileQuantumSafeStorageUseCase(BuildContext context) =>
    _buildQuantumSafeUseCase(
      kQuantumSafeStorageRoute,
      const QuantumSafeStorageScreen(),
      mobile: true,
    );

Widget buildMobileQuantumSafeMoveInUseCase(BuildContext context) =>
    _buildQuantumSafeUseCase(
      kQuantumSafeMoveInRoute,
      const QuantumSafeMoveInScreen(),
      mobile: true,
    );

Widget buildMobileQuantumSafeBeforeMoveUseCase(BuildContext context) =>
    _buildQuantumSafeUseCase(
      kQuantumSafeBeforeMoveRoute,
      QuantumSafeBeforeMoveScreen(move: _previewQuantumSafeMove),
      mobile: true,
    );

// ── Post-quantum vault v2 (Bonsai Regtest) ─────────────────────────────────
// Presentational pages from the v2 wireframes, shown only through capture
// scenarios. Amounts follow the wireframes: 12.30 shielded + 0.18
// transparent on Home; 12.00 + 0.45 on Move in; 1.20 already in the vault.

const _vaultAddress =
    'tu1qx8f8hz3wl0n3h5s8t2c7r9y4e6u1a3j5g7b9pq4vz6wk49a8n9d2k7m2';

SyncState _vaultHomeState() => _homeSyncedState(
  orchardBalance: BigInt.from(1230000000),
  transparentBalance: BigInt.from(18000000),
  recentTransactions: [_homeTx(5)],
);

Widget buildDesktopHomeVaultBannerUseCase(BuildContext context) =>
    _buildDesktopHomeUseCase(
      accountState: _accountsDesignState,
      syncState: _vaultHomeState(),
      migrationCta: const IronwoodHomeMigrationCtaState.hidden(),
      zecUsdPrice: 334.96,
      quantumSafe: true,
    );

Widget buildDesktopHomeVaultBackupUseCase(BuildContext context) =>
    _buildDesktopHomeUseCase(
      accountState: _setupPreviewState,
      syncState: _vaultHomeState().copyWith(
        accountUuid: _setupPreviewState.activeAccountUuid,
      ),
      migrationCta: const IronwoodHomeMigrationCtaState.hidden(),
      zecUsdPrice: 334.96,
      setupPreview: true,
      quantumSafe: true,
    );

Widget buildDesktopSettingsVaultUseCase(BuildContext context) =>
    _buildSettingsMainUseCase(
      const NetworkPrivacyState.off(),
      bonsai: true,
      syncState: _vaultHomeState(),
    );

/// Before the first move: 12.00 shielded, 0.45 transparent, empty vault.
SyncState _vaultBeforeState() =>
    _homeSyncedState(
      orchardBalance: BigInt.from(1200000000),
      transparentBalance: BigInt.from(45000000),
    ).copyWith(
      quantumSafeTotalBalance: BigInt.zero,
      quantumSafeBalance: BigInt.zero,
      hasQuantumSafeBalanceData: true,
    );

/// After moving 1.20 in: Home's 12.30 shielded and 0.18 transparent.
SyncState _vaultFundedState() => _vaultHomeState().copyWith(
  quantumSafeTotalBalance: BigInt.from(120000000),
  quantumSafeBalance: BigInt.from(120000000),
  hasQuantumSafeBalanceData: true,
);

Widget _vaultPage(Widget page, {bool funded = false}) =>
    _buildQuantumSafeUseCase(
      kQuantumSafeStorageRoute,
      page,
      mobile: kAppFormFactor == AppFormFactor.mobile,
      syncState: funded ? _vaultFundedState() : _vaultBeforeState(),
    );

Widget buildQuantumVaultEmptyUseCase(BuildContext context) =>
    _vaultPage(const QuantumVaultEmptyView());

Widget buildQuantumVaultUseCase(BuildContext context) => _vaultPage(
  const QuantumVaultView(
    amountText: '1.20',
    fiatText: r'$403.20',
    activity: [
      QuantumVaultActivity(amountText: '1.20', timestampText: 'Dec 5'),
    ],
  ),
  funded: true,
);

Widget buildQuantumVaultReceiveUseCase(BuildContext context) =>
    _vaultPage(const QuantumVaultReceiveView(address: _vaultAddress));

Widget buildQuantumVaultMoveInUseCase(
  BuildContext context, {
  QuantumVaultSource source = QuantumVaultSource.shielded,
}) => _vaultPage(
  QuantumVaultMoveInView(
    source: source,
    shieldedText: '12.00',
    transparentText: '0.45',
    amountText: source == QuantumVaultSource.shielded ? '12.00' : '0.45',
    fiatText: source == QuantumVaultSource.shielded ? r'$3,961.56' : r'$148.56',
    vaultAddress: _vaultAddress,
  ),
);

Widget buildQuantumVaultMoveInTransparentUseCase(BuildContext context) =>
    buildQuantumVaultMoveInUseCase(
      context,
      source: QuantumVaultSource.transparent,
    );

Widget buildQuantumVaultBeforeMoveUseCase(BuildContext context) =>
    _vaultPage(const QuantumVaultBeforeMoveView(amountText: '12.00'));

Widget _vaultReview(QuantumVaultMoveKind kind) {
  final (amount, fiat, fee) = switch (kind) {
    QuantumVaultMoveKind.shielded => ('12.00', r'$3,961.56', '0.001'),
    QuantumVaultMoveKind.transparent => ('0.45', r'$148.56', '0.001'),
    QuantumVaultMoveKind.all => ('12.45', r'$4,110.12', '0.002'),
  };
  return _vaultPage(
    QuantumVaultReviewView(
      kind: kind,
      amountText: amount,
      fiatText: fiat,
      shieldedText: '12.00',
      transparentText: '0.45',
      feeText: fee,
      vaultAddressText: _vaultAddress,
      pictureId: _accountsDesignState.activeAccount?.profilePictureId,
      onConfirm: () {},
      onCancel: () {},
    ),
  );
}

Widget buildQuantumVaultReviewShieldedUseCase(BuildContext context) =>
    _vaultReview(QuantumVaultMoveKind.shielded);

Widget buildQuantumVaultReviewTransparentUseCase(BuildContext context) =>
    _vaultReview(QuantumVaultMoveKind.transparent);

Widget buildQuantumVaultReviewAllUseCase(BuildContext context) =>
    _vaultReview(QuantumVaultMoveKind.all);

Widget _vaultStatus({required bool completed}) => _vaultPage(
  QuantumVaultStatusView(
    completed: completed,
    amountText: '12.00',
    fiatText: r'$3,961.56',
    feeText: '0.001',
    timestampText: '6 Dec, 13:30',
    vaultAddressText: truncatedAddress(_vaultAddress),
    txIdText: '3f9a2c1b … 7d4e8a20',
  ),
);

Widget buildQuantumVaultProgressUseCase(BuildContext context) =>
    _vaultStatus(completed: false);

Widget buildQuantumVaultDoneUseCase(BuildContext context) =>
    _vaultStatus(completed: true);

Widget buildQuantumVaultMoveOutUseCase(BuildContext context) => _vaultPage(
  QuantumVaultMoveOutView(
    amountText: '1.20',
    fiatText: r'$396.00',
    address: _accountsDesignState.activeAddress!,
    pictureId: _accountsDesignState.activeAccount?.profilePictureId,
    onConfirm: () {},
    onCancel: () {},
    feeText: '0.0053',
    receiveText: '1.20',
  ),
  funded: true,
);

Widget buildPostQuantumIntroCapture(BuildContext context) =>
    _buildQuantumSafeUseCase(
      kQuantumSafeStorageRoute,
      PostQuantumIntroView(onContinue: () {}, onAbout: () {}),
      mobile: kAppFormFactor == AppFormFactor.mobile,
    );
Widget buildPostQuantumAboutCapture(BuildContext context) =>
    _buildQuantumSafeUseCase(
      kQuantumSafeStorageRoute,
      PostQuantumIntroView(about: true, onAbout: () {}),
      mobile: kAppFormFactor == AppFormFactor.mobile,
    );
Widget buildPostQuantumVaultCapture(BuildContext context) =>
    _buildQuantumSafeUseCase(
      kQuantumSafeStorageRoute,
      PostQuantumVaultView(
        onSend: () {},
        onDeposit: () {},
        onWithdraw: () {},
        onReceive: () {},
        onAbout: () {},
        amountText: '143.133312',
        hasFunds: true,
        phase: 0,
      ),
      mobile: kAppFormFactor == AppFormFactor.mobile,
    );
Widget buildPostQuantumVaultPhaseCapture(BuildContext context) =>
    _buildQuantumSafeUseCase(
      kQuantumSafeStorageRoute,
      PostQuantumVaultView(
        onSend: () {},
        onDeposit: () {},
        onWithdraw: () {},
        onReceive: () {},
        onAbout: () {},
        amountText: '143.133312',
        hasFunds: true,
        phase: .5,
      ),
      mobile: kAppFormFactor == AppFormFactor.mobile,
    );
Widget buildPostQuantumVaultEmptyCapture(BuildContext context) =>
    _buildQuantumSafeUseCase(
      kQuantumSafeStorageRoute,
      PostQuantumVaultView(
        amountText: '0',
        hasFunds: false,
        phase: 0,
        onDeposit: () {},
        onReceive: () {},
        onAbout: () {},
      ),
      mobile: kAppFormFactor == AppFormFactor.mobile,
    );
Widget buildPostQuantumDepositedCapture(BuildContext context) => MediaQuery(
  data: MediaQuery.of(context).copyWith(disableAnimations: false),
  child: buildMobileVaultSuccess(
    context,
    withdrawing: false,
    onDone: () {},
    onActivity: () {},
  ),
);
Widget buildPostQuantumWithdrawnCapture(BuildContext context) => MediaQuery(
  data: MediaQuery.of(context).copyWith(disableAnimations: false),
  child: buildMobileVaultSuccess(
    context,
    withdrawing: true,
    onDone: () {},
    onActivity: () {},
  ),
);

Widget buildPostQuantumWithdrawCapture(BuildContext context) =>
    _buildQuantumSafeUseCase(
      kQuantumVaultMoveOutRoute,
      const QuantumVaultMoveOutRoute(),
      mobile: kAppFormFactor == AppFormFactor.mobile,
      syncState: _homeSyncedState(ironwoodBalance: BigInt.from(1200000000))
          .copyWith(
            quantumSafeTotalBalance: BigInt.from(14313331200),
            quantumSafeBalance: BigInt.from(14313331200),
            hasQuantumSafeBalanceData: true,
          ),
    );

Widget buildPostQuantumPickerCapture(BuildContext context) =>
    buildPostQuantumDepositCapture(context, picker: true);

Widget buildPostQuantumDepositCapture(
  BuildContext context, {
  bool picker = false,
}) => _buildQuantumSafeUseCase(
  kQuantumSafeMoveInRoute,
  const QuantumVaultMoveInRoute(),
  mobile: kAppFormFactor == AppFormFactor.mobile,
  syncState:
      _homeSyncedState(
        ironwoodBalance: picker ? BigInt.from(12333000000) : BigInt.zero,
        transparentBalance: BigInt.from(picker ? 123000000 : 1312331200),
      ).copyWith(
        quantumSafeTotalBalance: BigInt.zero,
        quantumSafeBalance: BigInt.zero,
        hasQuantumSafeBalanceData: true,
      ),
);

/// Which notice the deposit amount card's slot shows in a capture.
enum PostQuantumNoticeCapture { blocked, checking, signerLimit }

/// The deposit amount page with a fixed notice in the card's slot.
Widget buildPostQuantumDepositNoticeCapture(
  BuildContext context,
  PostQuantumNoticeCapture notice,
) => _buildQuantumSafeUseCase(
  kQuantumSafeMoveInRoute,
  Builder(
    builder: (context) {
      final l10n = context.l10n;
      final limited = notice == PostQuantumNoticeCapture.signerLimit;
      final view = QuantumVaultMoveInView(
        source: QuantumVaultSource.shielded,
        shieldedText: '0.005', // l10n-ignore: preview amount
        transparentText: '13.1233120', // l10n-ignore: preview amount
        amountText: limited ? '0.8' : '0.003',
        fiatText: limited ? r'$56.00' : r'$0.21',
        vaultAddress: _vaultAddress,
        vaultBalance: '0 ZEC', // l10n-ignore: preview amount
        onSourceChanged: (_) {},
        onMax: () {},
        notice: switch (notice) {
          PostQuantumNoticeCapture.blocked => null,
          PostQuantumNoticeCapture.checking => VaultAmountNotice(
            l10n.postQuantumCheckingFee,
            kind: VaultNoticeKind.checking,
          ),
          PostQuantumNoticeCapture.signerLimit => VaultAmountNotice(
            // l10n-ignore: preview amount
            l10n.postQuantumSignerLimit('0.12345678 ZEC'),
            action: l10n.postQuantumUseAmount,
            onAction: () {},
          ),
        },
      );
      return notice == PostQuantumNoticeCapture.blocked
          ? _VaultPrivateQueriesCapture(child: view)
          : view;
    },
  ),
  mobile: kAppFormFactor == AppFormFactor.mobile,
);

/// Opens the Private queries explanation over [child], as a refused move does.
class _VaultPrivateQueriesCapture extends ConsumerStatefulWidget {
  const _VaultPrivateQueriesCapture({required this.child});
  final Widget child;

  @override
  ConsumerState<_VaultPrivateQueriesCapture> createState() =>
      _VaultPrivateQueriesCaptureState();
}

class _VaultPrivateQueriesCaptureState
    extends ConsumerState<_VaultPrivateQueriesCapture> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(showVaultPrivateQueriesNotice(context, ref));
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

Widget buildPostQuantumDepositNoticeBlockedCapture(BuildContext context) =>
    buildPostQuantumDepositNoticeCapture(
      context,
      PostQuantumNoticeCapture.blocked,
    );

Widget buildPostQuantumDepositNoticeCheckingCapture(BuildContext context) =>
    buildPostQuantumDepositNoticeCapture(
      context,
      PostQuantumNoticeCapture.checking,
    );

Widget buildPostQuantumDepositNoticeSignerCapture(BuildContext context) =>
    buildPostQuantumDepositNoticeCapture(
      context,
      PostQuantumNoticeCapture.signerLimit,
    );

Widget buildPostQuantumBeforeMoveCapture(BuildContext context) =>
    _buildQuantumSafeUseCase(
      kQuantumSafeBeforeMoveRoute,
      QuantumVaultBeforeMoveRoute(
        draft: QuantumVaultMoveDraft(
          accountUuid: _accountsDesignState.activeAccountUuid!,
          source: QuantumVaultSource.shielded,
          address: _vaultAddress,
          amountZatoshi: BigInt.from(1200000000),
        ),
      ),
      mobile: kAppFormFactor == AppFormFactor.mobile,
    );
