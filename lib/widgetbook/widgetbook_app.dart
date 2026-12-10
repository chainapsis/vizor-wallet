import 'desktop_gift_import_use_cases.dart';
// ignore_for_file: depend_on_referenced_packages
// widgetbook is a dev-only dependency; imports of it are confined to
// `lib/widgetbook/` and `lib/widgetbook.dart`, which are not reachable from
// the production entry point `lib/main.dart`.

import 'package:flutter/widgets.dart';
import 'package:widgetbook/widgetbook.dart';

import '../src/core/l10n/app_language.dart';
import '../src/core/l10n/locale_typography.dart';
import '../src/core/theme/app_theme.dart';
import 'address_book_use_cases.dart';
import 'address_verify_use_cases.dart';
import 'activity_use_cases.dart';
import 'button_use_cases.dart';
import 'carousel_use_cases.dart';
import 'chip_use_cases.dart';
import 'context_menu_use_cases.dart';
import 'color_use_cases.dart';
import 'icon_use_cases.dart';
import 'keystone_use_cases.dart';
import 'ledger_use_cases.dart';
import 'mobile_pay_use_cases.dart';
import 'mobile_shell_use_cases.dart';
import 'mobile_welcome_network_use_cases.dart';
import 'mobile_gift_onboarding_use_cases.dart';
import 'desktop_gift_onboarding_use_cases.dart';
import 'payment_request_use_cases.dart';
import 'request_amount_use_cases.dart';
import 'pay_use_cases.dart';
import 'payment_link_mobile_use_cases.dart';
import 'payment_link_amount_currency_use_cases.dart';
import 'payment_link_claim_outcome_use_cases.dart';
import 'payment_link_use_cases.dart';
import 'receive_use_cases.dart';
import 'received_receipt_use_cases.dart';
import 'review_components_use_cases.dart';
import 'screen_use_cases.dart';
import 'send_review_status_use_cases.dart';
import 'send_use_cases.dart';
import 'swap_use_cases.dart';
import 'text_field_use_cases.dart';
import 'token_use_cases.dart';
import 'toast_use_cases.dart';
import 'typography_use_cases.dart';
import 'voting_use_cases.dart';
import 'wallet_pir_server_use_cases.dart';

/// Top-level Widgetbook app for the Zcash design system.
///
/// Only color tokens are registered in this first pass; more components will
/// be added as the design system grows. The ThemeAddon wraps every use case
/// in [AppTheme] with either [AppThemeData.dark] or [AppThemeData.light], so
/// the page chrome reacts to the selected theme while individual swatches
/// always show both dark and light values side-by-side.
class WidgetbookApp extends StatelessWidget {
  const WidgetbookApp({super.key});

  static const _initialRoute = String.fromEnvironment(
    'VIZOR_WIDGETBOOK_INITIAL_ROUTE',
    defaultValue: '/',
  );

  @override
  Widget build(BuildContext context) {
    // `.material` instead of the default `Widgetbook()` because the default
    // `widgetsAppBuilder` in widgetbook 3.22.0 constructs a `WidgetsApp`
    // without a `pageRouteBuilder` and throws on first build. The MaterialApp
    // wrapper is only chrome for Widgetbook's own navigation — use cases
    // still render inside `AppTheme` via the ThemeAddon below.
    return Widgetbook.material(
      initialRoute: _initialRoute,
      addons: [
        ThemeAddon<AppThemeData>(
          themes: const [
            WidgetbookTheme(name: 'Dark', data: AppThemeData.dark),
            WidgetbookTheme(name: 'Light', data: AppThemeData.light),
          ],
          themeBuilder: (context, theme, child) => AppTheme(
            data: theme,
            child: LocaleTypography(child: child),
          ),
          initialTheme: const WidgetbookTheme(
            name: 'Dark',
            data: AppThemeData.dark,
          ),
        ),
        // Previews every language, released or not.
        LocalizationAddon(
          locales: appSupportedLocales(preview: true),
          localizationsDelegates: appLocalizationsDelegates,
          initialLocale: AppLanguage.en.locale,
        ),
      ],
      directories: [
        buildLedgerWidgetbookFolder(),
        WidgetbookFolder(
          name: 'Screens',
          children: [
            buildWalletPirServerWidgetbookComponent(),
            WidgetbookComponent(
              name: 'Voting',
              useCases: [
                WidgetbookUseCase(
                  name: 'Start',
                  builder: buildRetroactiveVotingUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Three unanswered',
                  builder: buildRetroactiveVotingPartialUseCase,
                ),
                WidgetbookUseCase(
                  name: 'All answered',
                  builder: buildRetroactiveVotingCompleteUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Participation unavailable',
                  builder: buildVotingUnavailableUseCase,
                ),
              ],
            ),
            WidgetbookFolder(
              name: 'Onboarding',
              children: [
                WidgetbookComponent(
                  name: 'Home setup guidance - Desktop',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Backup and education',
                      builder: buildDesktopHomeSetupUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Initial scan',
                      builder: buildDesktopHomeSetupImportingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Zcash introduction',
                      builder: buildDesktopZcashEducationIntroUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Address types',
                      builder: buildDesktopZcashEducationAddressTypesUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Things to know',
                      builder: buildDesktopZcashEducationThingsToKnowUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Gift onboarding - Desktop',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Imported receiving account',
                      builder: buildDesktopGiftReceivingAccountUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Imported accounts scrolling',
                      builder: buildDesktopGiftReceivingManyAccountsUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Recipient preparation',
                      builder: buildDesktopGiftReceivingPendingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Recipient retry',
                      builder: buildDesktopGiftReceivingErrorUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Entry',
                      builder: buildDesktopGiftEntryUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Checking card',
                      builder: buildDesktopGiftCheckingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Ready to create',
                      builder: buildDesktopGiftInspectedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Set password',
                      builder: buildDesktopGiftPasswordUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Inspection error',
                      builder: buildDesktopGiftCheckErrorUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Long scan consent',
                      builder: buildDesktopGiftLongScanUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Welcome',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Large',
                      builder: buildWelcomeLargeUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Add account',
                      builder: buildDesktopAddAccountWelcomeUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Network settings',
                      builder: buildWelcomeNetworkSettingsUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Network settings - Tor connecting',
                      builder: buildWelcomeNetworkSettingsTorConnectingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Network settings - Tor connected',
                      builder: buildWelcomeNetworkSettingsTorConnectedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Network settings - Private queries enabled',
                      builder: buildWelcomePrivateQueriesEnabledUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Network settings - Private queries changing',
                      builder: buildWelcomePrivateQueriesChangingUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Mobile welcome network settings',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Off',
                      builder: buildMobileWelcomeNetworkOff,
                    ),
                    WidgetbookUseCase(
                      name: 'Private queries on',
                      builder: buildMobileWelcomePrivateQueriesEnabled,
                    ),
                    WidgetbookUseCase(
                      name: 'Private queries changing',
                      builder: buildMobileWelcomePrivateQueriesChanging,
                    ),
                    WidgetbookUseCase(
                      name: 'Private queries save failed',
                      builder: buildMobileWelcomePrivateQueriesFailed,
                    ),
                    WidgetbookUseCase(
                      name: 'Connecting',
                      builder: buildMobileWelcomeNetworkConnecting,
                    ),
                    WidgetbookUseCase(
                      name: 'Connected',
                      builder: buildMobileWelcomeNetworkConnected,
                    ),
                    WidgetbookUseCase(
                      name: 'Switching to direct',
                      builder: buildMobileWelcomeNetworkSwitching,
                    ),
                    WidgetbookUseCase(
                      name: 'Tor failed',
                      builder: buildMobileWelcomeNetworkFailed,
                    ),
                    WidgetbookUseCase(
                      name: 'Tor setting not saved',
                      builder: buildMobileWelcomeNetworkSaveFailed,
                    ),
                    WidgetbookUseCase(
                      name: 'Direct setting not saved',
                      builder: buildMobileWelcomeNetworkDirectSaveFailed,
                    ),
                    WidgetbookUseCase(
                      name: 'Switch failed',
                      builder: buildMobileWelcomeNetworkSwitchFailed,
                    ),
                    WidgetbookUseCase(
                      name: 'RPC wrong network',
                      builder: buildMobileWelcomeNetworkWrongChain,
                    ),
                    WidgetbookUseCase(
                      name: 'RPC save failed',
                      builder: buildMobileWelcomeNetworkRpcSaveFailed,
                    ),
                    WidgetbookUseCase(
                      name: 'RPC checking',
                      builder: buildMobileWelcomeNetworkRpcPending,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Import customise account',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Default',
                      builder: buildCustomiseAccountUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Mobile import customise account',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Default',
                      builder: buildMobileCustomiseAccountUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Unlock',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Login',
                      builder: buildUnlockLoginUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Mobile lock',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Passcode only',
                      builder: buildMobileUnlockPasscodeUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Face ID',
                      builder: buildMobileUnlockFaceIdUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Face ID sign-in backdrop',
                      builder: buildMobileUnlockBiometricBackdropUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Touch ID',
                      builder: buildMobileUnlockTouchIdUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Fingerprint',
                      builder: buildMobileUnlockFingerprintUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Use Face ID next time',
                      builder: buildMobileUnlockFaceIdOptInUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Use Touch ID next time',
                      builder: buildMobileUnlockTouchIdOptInUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Use fingerprint next time',
                      builder: buildMobileUnlockFingerprintOptInUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Forgot passcode',
                      builder: buildMobileForgotPasscodeSheetUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Last warning',
                      builder: buildMobileForgotPasscodeLastWarningUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Screenshot warning',
                      builder: buildMobileSeedScreenshotWarningSheetUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Mobile onboarding',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Secret phrase revealed',
                      builder: buildMobileSecretPassphraseRevealedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Secret phrase long words',
                      builder: buildMobileSecretPassphraseLongWordsUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Secret phrase protected',
                      builder: buildMobileSecretPassphraseProtectedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Secret phrase screenshot warning',
                      builder:
                          buildMobileSecretPassphraseScreenshotWarningUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Import paste',
                      builder: buildMobileImportPasteUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Import paste error',
                      builder: buildMobileImportPasteErrorUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Import manual empty',
                      builder: buildMobileImportManualEmptyUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Import manual typing',
                      builder: buildMobileImportManualTypingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Import manual error',
                      builder: buildMobileImportManualErrorUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Import manual finish',
                      builder: buildMobileImportManualDoneUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Import review 12 words',
                      builder: buildMobileImportReview12UseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Import review 15 words',
                      builder: buildMobileImportReview15UseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Import review 18 words',
                      builder: buildMobileImportReview18UseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Import review 24 words',
                      builder: buildMobileImportReview24UseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Create passcode',
                      builder: buildMobileCreatePasscodeUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Face ID opt-in',
                      builder: buildMobileFaceIdOptInUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Touch ID opt-in',
                      builder: buildMobileTouchIdOptInUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Fingerprint opt-in',
                      builder: buildMobileFingerprintOptInUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Mobile Keystone',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Connect',
                      builder: buildMobileKeystoneConnectUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Scan permission',
                      builder: buildMobileKeystoneScanRequestingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Scan denied',
                      builder: buildMobileKeystoneScanDeniedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Scan restricted',
                      builder: buildMobileKeystoneScanRestrictedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Scan active',
                      builder: buildMobileKeystoneScanActiveUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Scan loading',
                      builder: buildMobileKeystoneScanLoadingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'PCZT QR default',
                      builder: buildMobileKeystonePcztQrDefaultUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'PCZT QR mobile optimized',
                      builder: buildMobileKeystonePcztQrOptimizedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Signing loading',
                      builder: buildMobileKeystoneSigningLoadingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Signing QR ready',
                      builder: buildMobileKeystoneSigningReadyUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Signing scanner',
                      builder: buildMobileKeystoneSigningScannerUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Select account',
                      builder: buildMobileKeystoneSelectAccountUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Birthday height',
                      builder: buildMobileKeystoneBirthdayUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Lost Password',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Countdown',
                      builder: buildLostPasswordCountdownUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Enabled',
                      builder: buildLostPasswordEnabledUseCase,
                    ),
                  ],
                ),
              ],
            ),
            WidgetbookFolder(
              name: 'Home',
              children: [
                WidgetbookComponent(
                  name: 'Mobile',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Home manual backup and Zcash education carousel',
                      builder: buildMobileHomeBackupAndEducationUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Home education after backup completes',
                      builder: buildMobileHomeEducationOnlyUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Home Zcash introduction without setup progress',
                      builder: buildMobileZcashEducationIntroUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Home Zcash address types without setup progress',
                      builder: buildMobileZcashEducationAddressTypesUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Home Zcash final introduction page',
                      builder: buildMobileZcashEducationThingsToKnowUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Mobile Home backup reminder',
                      builder: buildMobileHomeBackupReminderUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Default',
                      builder: buildMobileHomeDefaultUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Gift Cards',
                      builder: buildMobileHomeGiftCardsUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'No activity',
                      builder: buildMobileHomeNoActivityUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'No balance',
                      builder: buildMobileHomeNoBalanceUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'No balance keystone',
                      builder: buildMobileHomeNoBalanceKeystoneUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Importing',
                      builder: buildMobileHomeImportingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Accounts modal',
                      builder: buildMobileHomeAccountsModalUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'NU7 announcement',
                      builder: buildMobileHomeNu7AnnouncementUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Desktop',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Gift Cards',
                      builder: buildDesktopHomeGiftCardsUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'NU7 announcement',
                      builder: buildDesktopHomeNu7AnnouncementUseCase,
                    ),
                  ],
                ),
              ],
            ),
            WidgetbookFolder(
              name: 'Ironwood migration',
              children: [
                WidgetbookComponent(
                  name: 'Desktop',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'How it works',
                      builder: buildIronwoodMigrationHowItWorksUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'What to expect',
                      builder: buildIronwoodMigrationWhatToExpectUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Migration options',
                      builder: buildIronwoodMigrationOptionsUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Finding private batches',
                      builder: buildIronwoodMigrationAnalyzingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Private review',
                      builder: buildIronwoodMigrationPrivateReviewUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Preparation schedule',
                      builder: buildIronwoodMigrationPreparationScheduleUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Preparation schedule · Large text',
                      builder:
                          buildIronwoodMigrationPreparationScheduleLargeTextUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Migration schedule',
                      builder: buildIronwoodMigrationScheduleUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Preparing',
                      builder:
                          buildIronwoodMigrationPrivateStatusWaitingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Migrating',
                      builder:
                          buildIronwoodMigrationPrivateStatusMigratingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Migration complete',
                      builder: buildIronwoodMigrationCompleteUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Migration stopped by network upgrade',
                      builder: buildIronwoodMigrationUpgradeStoppedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Home - Migration stopped by network upgrade',
                      builder:
                          buildDesktopHomeIronwoodMigrationUpgradeStoppedUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Mobile',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Home - Migration required',
                      builder: buildMobileHomeIronwoodMigrationRequiredUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Home - Migration in progress',
                      builder:
                          buildMobileHomeIronwoodMigrationInProgressUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Home - Announcement modal',
                      builder: buildMobileHomeIronwoodAnnouncementUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'About Ironwood',
                      builder: buildMobileIronwoodMigrationIntroUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Ironwood steps',
                      builder: buildMobileIronwoodMigrationHowItWorksUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Migration type',
                      builder: buildMobileIronwoodMigrationOptionsUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Migration type - Fast',
                      builder: buildMobileIronwoodMigrationFastReviewUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Notifications - Enable',
                      builder:
                          buildMobileIronwoodMigrationNotificationsPromptUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Notifications - Confirm skip',
                      builder:
                          buildMobileIronwoodMigrationNotificationsConfirmationUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Start - Loading',
                      builder: buildMobileIronwoodMigrationStartLoadingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Start - Keystone ready',
                      builder:
                          buildMobileIronwoodMigrationStartKeystoneReadyUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Preparation - Active',
                      builder:
                          buildMobileIronwoodMigrationPreparationActiveUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Preparation - Continue',
                      builder:
                          buildMobileIronwoodMigrationPreparationPausedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Preparation - Continue with Keystone',
                      builder:
                          buildMobileIronwoodMigrationPreparationPausedKeystoneUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Preparation - Syncing',
                      builder:
                          buildMobileIronwoodMigrationPreparationSyncingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Preparation schedule',
                      builder:
                          buildMobileIronwoodMigrationPreparationScheduleUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Migration - Syncing',
                      builder: buildMobileIronwoodMigrationSyncingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Migration schedule',
                      builder: buildMobileIronwoodMigrationScheduleUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Migration schedule - pending assignment',
                      builder:
                          buildMobileIronwoodMigrationSchedulePendingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Migration - Preparation done',
                      builder:
                          buildMobileIronwoodMigrationPreparationCompleteUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Migration - Waiting (notifications on)',
                      builder:
                          buildMobileIronwoodMigrationWaitingNotificationsOnUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Migration - Waiting (notifications off)',
                      builder:
                          buildMobileIronwoodMigrationWaitingNotificationsOffUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Migration - Needs input (batch blinking)',
                      builder: buildMobileIronwoodMigrationNeedsInputUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Migration - Keystone sign all',
                      builder:
                          buildMobileIronwoodMigrationKeystoneSignAllUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Migration - Broadcasting',
                      builder: buildMobileIronwoodMigrationBroadcastingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Migration - Complete',
                      builder: buildMobileIronwoodMigrationCompleteUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Home - Migration needs input',
                      builder: buildMobileIronwoodMigrationHomeAttentionUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Home - Migration needs input modal',
                      builder:
                          buildMobileIronwoodMigrationHomeAttentionModalUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Upgrade - Migration stopped',
                      builder:
                          buildMobileIronwoodMigrationUpgradeStoppedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Upgrade - Home banner',
                      builder:
                          buildMobileIronwoodMigrationHomeUpgradeStoppedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Upgrade - Home sheet',
                      builder:
                          buildMobileIronwoodMigrationHomeUpgradeStoppedModalUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Keystone - QR scan help',
                      builder: buildMobileIronwoodMigrationKeystoneHelpUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Keystone - Request loading',
                      builder:
                          buildMobileIronwoodMigrationKeystoneLoadingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Keystone - Request QR (multi-round)',
                      builder: buildMobileIronwoodMigrationKeystoneReadyUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Keystone - Request QR (single round)',
                      builder:
                          buildMobileIronwoodMigrationKeystoneReadySingleRoundUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Keystone - Signature scanner (multi-round)',
                      builder:
                          buildMobileIronwoodMigrationKeystoneScannerUseCase,
                    ),
                  ],
                ),
              ],
            ),
            WidgetbookFolder(
              name: 'Accounts',
              children: [
                WidgetbookComponent(
                  name: 'Screen',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Other account menu',
                      builder: buildAccountsOtherMenuUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Current account menu',
                      builder: buildAccountsCurrentMenuUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Edit account',
                      builder: buildAccountsEditAccountUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Profile picture',
                      builder: buildAccountsProfilePictureUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Remove account',
                      builder: buildAccountsRemoveUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Many accounts',
                      builder: buildAccountsManyUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Mobile',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Screen',
                      builder: buildMobileAccountsUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Software account menu',
                      builder: buildMobileAccountsSoftwareMenuUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Keystone account menu',
                      builder: buildMobileAccountsKeystoneMenuUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Edit account',
                      builder: buildMobileAccountsEditAccountUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Remove account',
                      builder: buildMobileAccountsRemoveAccountUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Remove unbacked account',
                      builder: buildMobileAccountsUnbackedUpRemoveUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Reset unbacked wallet',
                      builder: buildMobileAccountsUnbackedUpResetUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Remove account during migration',
                      builder:
                          buildMobileAccountsActiveMigrationRemoveAccountUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Many accounts',
                      builder: buildMobileAccountsManyUseCase,
                    ),
                  ],
                ),
              ],
            ),
            WidgetbookFolder(
              name: 'Settings',
              children: [
                WidgetbookComponent(
                  name: 'Screen',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Main',
                      builder: buildSettingsMainUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Tor connecting',
                      builder: buildSettingsTorConnectingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Tor connected',
                      builder: buildSettingsTorConnectedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Switching to direct',
                      builder: buildSettingsTorSwitchingToDirectUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Tor updates unavailable',
                      builder: buildSettingsTorUpdatesUnavailableUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Tor failed',
                      builder: buildSettingsTorFailedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Endpoint',
                      builder: buildSettingsEndpointUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Explorer',
                      builder: buildSettingsExplorerUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Explorer custom',
                      builder: buildSettingsExplorerCustomUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Explorer private',
                      builder: buildSettingsExplorerPrivateUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Mobile explorer',
                      builder: buildMobileExplorerUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Mobile explorer private',
                      builder: buildMobileExplorerPrivateUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Mobile explorer custom',
                      builder: buildMobileExplorerCustomUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Mobile settings explorer row',
                      builder: buildMobileSettingsExplorerUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Mobile security diagnostics',
                      builder: buildMobileSecurityDiagnosticsUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Secret passphrase gate',
                      builder: buildSettingsSecretPassphraseGateUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Mobile backup intro',
                      builder: buildMobileBackupIntroUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Mobile backup completion',
                      builder: buildMobileBackupCompletionUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Mobile secret passphrase gate',
                      builder: buildMobileSettingsSecretPassphraseGateUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Mobile secret passphrase reveal',
                      builder: buildMobileSettingsSecretPassphraseRevealUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Mobile secret passphrase gate - Large text',
                      builder:
                          buildMobileSettingsSecretPassphraseGateLargeTextUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Mobile secret passphrase reveal - Large text',
                      builder:
                          buildMobileSettingsSecretPassphraseRevealLargeTextUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Secret passphrase reveal',
                      builder: buildSettingsSecretPassphraseRevealUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Secret passphrase reveal without BIP39',
                      builder:
                          buildSettingsSecretPassphraseRevealWithoutBip39UseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Viewing key gate',
                      builder: buildSettingsViewingKeyGateUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Viewing key · choose access',
                      builder: buildSettingsViewingKeyChoiceUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Viewing key reveal',
                      builder: buildSettingsViewingKeyRevealUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Change password gate',
                      builder: buildSettingsChangePasswordGateUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Uninstall confirm',
                      builder: buildSettingsUninstallConfirmUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Uninstall done',
                      builder: buildSettingsUninstallDoneUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Link mobile confirm access',
                      builder: buildSettingsWalletLinkConfirmAccessUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Link mobile initial',
                      builder: buildSettingsWalletLinkInitialUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Link mobile QR',
                      builder: buildSettingsWalletLinkQrUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Link mobile success',
                      builder: buildSettingsWalletLinkSuccessUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Link mobile expired',
                      builder: buildSettingsWalletLinkExpiredUseCase,
                    ),
                  ],
                ),
              ],
            ),
            WidgetbookFolder(
              name: 'Utility',
              children: [
                WidgetbookComponent(
                  name: 'About and legal',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'About',
                      builder: buildAboutUtilityUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Terms',
                      builder: buildTermsUtilityUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Privacy',
                      builder: buildPrivacyUtilityUseCase,
                    ),
                  ],
                ),
              ],
            ),
            WidgetbookFolder(
              name: 'Receive',
              children: [
                WidgetbookComponent(
                  name: 'Desktop',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Shielded',
                      builder: buildReceiveDesktopShieldedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Transparent',
                      builder: buildReceiveDesktopTransparentUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Shielded modal',
                      builder: buildReceiveDesktopShieldedModalUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Transparent modal',
                      builder: buildReceiveDesktopTransparentModalUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Entry - Request ZEC button',
                      builder: buildReceiveDesktopRequestEntryUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Request modal - step 1 - empty',
                      builder: buildRequestModalStepOneEmptyUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Request modal - step 1 - amount',
                      builder: buildRequestModalStepOneAmountUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Request modal - step 1 - price unavailable',
                      builder: buildRequestModalStepOnePriceUnavailableUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Request modal - step 1 - amount + message',
                      builder: buildRequestModalStepOneMessageUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Request modal - step 1 - transparent',
                      builder: buildRequestModalStepOneTransparentUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Request modal - step 1 - amount error',
                      builder: buildRequestModalStepOneAmountErrorUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Request modal - step 2 - shielded',
                      builder: buildRequestModalStepTwoShieldedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Request modal - step 2 - transparent',
                      builder: buildRequestModalStepTwoTransparentUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Request modal - step 2 - 512-byte message',
                      builder: buildRequestModalStepTwoDenseUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Mobile',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Shielded',
                      builder: buildReceiveMobileShieldedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Transparent',
                      builder: buildReceiveMobileTransparentUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Shielded sheet',
                      builder: buildReceiveMobileShieldedSheetUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Transparent sheet',
                      builder: buildReceiveMobileTransparentSheetUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Home options sheet',
                      builder: buildReceiveMobileOptionsSheetUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Entry - Request ZEC button',
                      builder: buildRequestMobileEntryUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Request step 1 - empty',
                      builder: buildRequestMobileComposeEmptyUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Request step 1 - amount (USD mode)',
                      builder: buildRequestMobileComposeUsdUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Request step 1 - price unavailable',
                      builder: buildRequestMobileComposePriceUnavailableUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Request step 1 - message added',
                      builder: buildRequestMobileComposeMessageUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Request step 1 - amount error',
                      builder: buildRequestMobileComposeAmountErrorUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Request step 2 - shielded QR',
                      builder: buildRequestMobileResultShieldedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Request step 2 - transparent QR',
                      builder: buildRequestMobileResultTransparentUseCase,
                    ),
                  ],
                ),
              ],
            ),
            WidgetbookFolder(
              name: 'Pay',
              children: [
                WidgetbookComponent(
                  name: 'Confidential pay prototype',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Amount - Standard',
                      builder: buildConfidentialPayAmountUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Amount - Confidential',
                      builder: buildConfidentialPayAmountOnUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'No standard liquidity',
                      builder: buildConfidentialPayLiquidityUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Review - Confidential',
                      builder: buildConfidentialPayReviewUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'In progress - Confidential',
                      builder: buildConfidentialPayInProgressUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Completed - Confidential',
                      builder: buildConfidentialPayCompletedUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Desktop wizard',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Amount empty',
                      builder: buildPayAmountUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Recipient recent contact',
                      builder: buildPayRecipientUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Recipient new address',
                      builder: buildPayRecipientNewAddressUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Recipient quote error',
                      builder: buildPayRecipientQuoteErrorUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Review quote',
                      builder: buildPayReviewUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Review expired',
                      builder: buildPayReviewExpiredUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Desktop modals',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Asset selector',
                      builder: buildPayAssetSelectorUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Add contact',
                      builder: buildPayAddContactUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Desktop status',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'In progress',
                      builder: buildPayInProgressUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Completed',
                      builder: buildPayCompletedUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Mobile',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Amount - Loaded',
                      builder: buildMobilePayAmountUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Amount - Empty',
                      builder: buildMobilePayAmountEmptyUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Amount - Pricing refresh',
                      builder: buildMobilePayAmountRefreshingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Recipient - Initial',
                      builder: buildMobilePayRecipientUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Recipient - New address',
                      builder: buildMobilePayRecipientNewAddressUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Recipient - Matched contact',
                      builder: buildMobilePayRecipientMatchedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Add contact sheet',
                      builder: buildMobilePayAddContactUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Review',
                      builder: buildMobilePayReviewUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Review - Expired',
                      builder: buildMobilePayReviewExpiredUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Submitted',
                      builder: buildMobilePaySubmittedUseCase,
                    ),
                  ],
                ),
              ],
            ),
            WidgetbookFolder(
              name: 'Gift Cards',
              children: [
                WidgetbookComponent(
                  name: 'Desktop batch',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Create - Empty',
                      builder: buildPaymentLinkBatchEmptyUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Create - Amount',
                      builder: buildPaymentLinkBatchAmountUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Create - Calculating',
                      builder: buildPaymentLinkBatchCalculatingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Create - Review',
                      builder: buildPaymentLinkBatchReviewUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Batch detail - Payment pending',
                      builder: buildPaymentLinkBatchPendingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Batch detail - Just created',
                      builder: buildPaymentLinkBatchReadyUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Batch detail',
                      builder: buildPaymentLinkBatchDetailUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Batch detail - Mixed designs',
                      builder: buildPaymentLinkBatchDetailMixedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Create - Mixed designs',
                      builder: buildPaymentLinkBatchMixedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Batch detail - Save links',
                      builder: buildPaymentLinkBatchExportUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Home - Batch',
                      builder: buildPaymentLinkCardsListBatchUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Mobile',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Activity - Creating',
                      builder: buildGiftCardCreatingActivityPreview,
                    ),
                    WidgetbookUseCase(
                      name: 'Activity - Created',
                      builder: buildGiftCardCreatedActivityPreview,
                    ),
                    WidgetbookUseCase(
                      name: 'Activity - Claim transitions',
                      builder: buildGiftCardClaimTransitionPreview,
                    ),
                    WidgetbookUseCase(
                      name: 'Activity - Claim broadcast',
                      builder: buildGiftCardClaimBroadcastPreview,
                    ),
                    WidgetbookUseCase(
                      name: 'Activity - Claim 1 confirmation',
                      builder: buildGiftCardClaimOneConfirmationPreview,
                    ),
                    WidgetbookUseCase(
                      name: 'Activity - Claim 5 confirmations',
                      builder: buildGiftCardClaimFiveConfirmationsPreview,
                    ),
                    WidgetbookUseCase(
                      name: 'Activity - Claim complete',
                      builder: buildGiftCardClaimCompletePreview,
                    ),
                    WidgetbookUseCase(
                      name: 'Detail - Claim transitions',
                      builder: buildGiftCardClaimDetailTransitionPreview,
                    ),
                    WidgetbookUseCase(
                      name: 'Detail - Creating',
                      builder: buildGiftCardCreatingDetailPreview,
                    ),
                    WidgetbookUseCase(
                      name: 'Detail - Created',
                      builder: buildGiftCardCreatedDetailPreview,
                    ),
                    WidgetbookUseCase(
                      name: 'Detail - Redeeming',
                      builder: buildGiftCardRedeemingDetailPreview,
                    ),
                    WidgetbookUseCase(
                      name: 'Detail - Redeemed',
                      builder: buildGiftCardRedeemedDetailPreview,
                    ),
                    WidgetbookUseCase(
                      name: 'Onboarding - Full walkthrough',
                      builder: buildMobileGiftOnboardingWalkthrough,
                    ),
                    WidgetbookUseCase(
                      name: 'Onboarding - Card entry',
                      builder: buildMobileGiftOnboardingEntry,
                    ),
                    WidgetbookUseCase(
                      name: 'Onboarding - Add account card entry',
                      builder: buildMobileGiftAddAccountEntry,
                    ),
                    WidgetbookUseCase(
                      name: 'Onboarding - Gift found',
                      builder: buildMobileGiftOnboardingInspected,
                    ),
                    WidgetbookUseCase(
                      name: 'Onboarding - Add account gift found',
                      builder: buildMobileGiftAddAccountInspected,
                    ),
                    WidgetbookUseCase(
                      name: 'Onboarding - Checking card',
                      builder: buildMobileGiftOnboardingChecking,
                    ),
                    WidgetbookUseCase(
                      name: 'Onboarding - Passcode',
                      builder: buildMobileGiftOnboardingPasscode,
                    ),
                    WidgetbookUseCase(
                      name: 'Onboarding - Face ID',
                      builder: buildMobileGiftOnboardingBiometrics,
                    ),
                    WidgetbookUseCase(
                      name: 'Onboarding - Imported receiving account',
                      builder: buildMobileGiftOnboardingImportAccounts,
                    ),
                    WidgetbookUseCase(
                      name: 'Onboarding - Long scan warning',
                      builder: buildMobileGiftOnboardingLongSyncWarning,
                    ),
                    WidgetbookUseCase(
                      name: 'Onboarding - Claim failure toast',
                      builder: buildMobileGiftOnboardingClaimFailure,
                    ),
                    WidgetbookUseCase(
                      name: 'Onboarding - Setup error',
                      builder: buildMobileGiftOnboardingSubmissionError,
                    ),
                    WidgetbookUseCase(
                      name: 'Onboarding - Storage recovery',
                      builder: buildMobileGiftOnboardingStorageRecovery,
                    ),
                    WidgetbookUseCase(
                      name: 'Home - Empty',
                      builder: buildMobilePaymentLinkHomeEmptyUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Home - Cards',
                      builder: buildMobilePaymentLinkHomeCardsUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Amount - Empty',
                      builder: buildMobilePaymentLinkAmountEmptyUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Amount - Filled',
                      builder: buildMobilePaymentLinkAmountFilledUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Amount - USD input',
                      builder: buildGiftCardUsdAmountUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Amount - Focused',
                      builder: buildMobilePaymentLinkAmountFocusedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Message - Empty',
                      builder: buildMobilePaymentLinkMessageEmptyUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Message - Filled',
                      builder: buildMobilePaymentLinkMessageFilledUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Message - Focused',
                      builder: buildMobilePaymentLinkMessageFocusedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Review',
                      builder: buildMobilePaymentLinkReviewUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Ready - Celebrating',
                      builder: buildMobilePaymentLinkReadyCelebratingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Ready - Shareable',
                      builder: buildMobilePaymentLinkReadyUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Share Gift Card',
                      builder: buildMobilePaymentLinkShareQrUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Gift card QR - Full screen',
                      builder: buildMobilePaymentLinkQrFullscreenUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Redeem - Paste link',
                      builder: buildMobilePaymentLinkRedeemPasteUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Redeem - Scan QR',
                      builder: buildMobilePaymentLinkScanUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Redeem - Wrong QR',
                      builder: buildMobilePaymentLinkScanInvalidUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Redeem - Camera denied',
                      builder: buildMobilePaymentLinkScanDeniedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Redeem - Long sync warning',
                      builder:
                          buildMobilePaymentLinkRedeemLongSyncWarningUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Redeem - Checking',
                      builder: buildMobilePaymentLinkRedeemLoadingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Redeem - Invalid link',
                      builder: buildMobilePaymentLinkRedeemInvalidUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Received gift',
                      builder: buildMobilePaymentLinkReceivedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Claim - Choose account',
                      builder: buildMobilePaymentLinkClaimAccountUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Claim - Many accounts',
                      builder: buildMobilePaymentLinkClaimManyAccountsUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Received - Waiting for confirmations',
                      builder: buildMobilePaymentLinkReceivedWaitingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Interactive simulator',
                      builder: buildMobilePaymentLinkInteractiveUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Home',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Empty',
                      builder: buildPaymentLinkEmptyUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'How it works',
                      builder: buildPaymentLinkHelpUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Created list',
                      builder: buildPaymentLinkCardsListUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Share QR code',
                      builder: buildPaymentLinkShareQrUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Received list — claim pending',
                      builder: buildPaymentLinkCardsReceivingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Received list — mined',
                      builder: buildPaymentLinkCardsReceivedUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Create amount',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Empty',
                      builder: buildPaymentLinkCreateEmptyUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Focused',
                      builder: buildPaymentLinkCreateFocusedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'ZEC amount',
                      builder: buildPaymentLinkCreateAmountUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'USD amount',
                      builder: buildGiftCardUsdAmountUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'USD price loading',
                      builder: buildGiftCardAmountPriceLoadingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'USD price unavailable',
                      builder: buildGiftCardAmountPriceUnavailableUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Waiting for sync',
                      builder: buildPaymentLinkCreateSyncingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Insufficient balance',
                      builder: buildPaymentLinkCreateInsufficientUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Fiat loading',
                      builder: buildPaymentLinkCreateFiatLoadingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Fiat resolved',
                      builder: buildPaymentLinkCreateFiatUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Interactive simulator',
                      builder: buildPaymentLinkInteractiveUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Create message and review',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Message empty',
                      builder: buildPaymentLinkMessageEmptyUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Message filled',
                      builder: buildPaymentLinkMessageFilledUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Message interactive',
                      builder: buildPaymentLinkMessageInteractiveUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Message editor focused',
                      builder: buildPaymentLinkMessageEditingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Message too large',
                      builder: buildPaymentLinkMessageTooLargeUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Review',
                      builder: buildPaymentLinkReviewUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Review message side',
                      builder: buildPaymentLinkReviewMessageUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Ready and received',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Waiting for confirmations',
                      builder: buildPaymentLinkReadyWaitingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Ready',
                      builder: buildPaymentLinkReadyUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Received - Waiting for confirmations',
                      builder: buildPaymentLinkReceivedWaitingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Received gift',
                      builder: buildPaymentLinkReceivedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Received gift with message',
                      builder: buildPaymentLinkReceivedMessageUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Motion',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Interactive handoff',
                      builder: buildPaymentLinkMotionHandoffUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Redeem',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Claimed elsewhere',
                      builder: buildClaimedElsewhereUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Claim failed',
                      builder: buildClaimFailedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Checking result',
                      builder: buildClaimCheckingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Paste link',
                      builder: buildPaymentLinkRedeemPasteUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Long sync warning',
                      builder: buildPaymentLinkRedeemLongSyncWarningUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Loading',
                      builder: buildPaymentLinkRedeemLoadingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Invalid link',
                      builder: buildPaymentLinkRedeemInvalidUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'No available balance',
                      builder: buildClaimNoBalanceUseCase,
                    ),
                  ],
                ),
              ],
            ),
            WidgetbookFolder(
              name: 'Swap',
              children: [
                WidgetbookComponent(
                  name: 'Confidential swap prototype',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Standard quote ready',
                      builder: buildConfidentialSwapStandardUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Slippage settings',
                      builder: buildConfidentialSwapSettingsOnUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'No standard liquidity',
                      builder: buildConfidentialSwapLiquidityUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'No confidential liquidity',
                      builder: buildConfidentialSwapNoLiquidityUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Amount below minimum',
                      builder: buildConfidentialSwapMinimumUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Connection error',
                      builder: buildConfidentialSwapNetworkUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Unknown quote error',
                      builder: buildConfidentialSwapUnknownUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Confidential unavailable',
                      builder: buildConfidentialSwapDeniedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Confidential quote ready',
                      builder: buildConfidentialSwapReadyUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Requesting confidential quote',
                      builder: buildConfidentialSwapLoadingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Review - Confidential',
                      builder: buildConfidentialSwapReviewUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Review - Standard',
                      builder: buildConfidentialSwapStandardReviewUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Awaiting deposit - Confidential',
                      builder: buildConfidentialSwapStatusUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Completed - Confidential',
                      builder: buildConfidentialSwapCompletedUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Swap Page',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Input active - Pay amount',
                      builder: buildSwapPageFigmaNode1UseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Input active - Receive amount',
                      builder: buildSwapPageFigmaNode2UseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Amount entered',
                      builder: buildSwapPageFigmaNode3UseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Direction switched',
                      builder: buildSwapPageFigmaNode5UseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Fiat value input',
                      builder: buildSwapPageFigmaNode6UseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Unsupported fiat price',
                      builder: buildSwapPageUnsupportedFiatUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Tor connection blocked',
                      builder: buildSwapPageTorBlockedUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Swap Modals',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Address modal',
                      builder: buildSwapAddressModalFigmaNode7UseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Address scan - Permission',
                      builder: buildSwapAddressScanModalPermissionUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Address scan - Denied',
                      builder: buildSwapAddressScanModalDeniedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Address scan - Active',
                      builder: buildSwapAddressScanModalActiveUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Address scan - Loading',
                      builder: buildSwapAddressScanModalLoadingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Mobile address scan - Requesting',
                      builder: buildMobileSwapAddressScanRequestingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Mobile address scan - Denied',
                      builder: buildMobileSwapAddressScanDeniedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Mobile address scan - Active',
                      builder: buildMobileSwapAddressScanActiveUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Mobile address scan - Loading',
                      builder: buildMobileSwapAddressScanLoadingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Slippage modal',
                      builder: buildSwapSlippageModalUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Slippage custom',
                      builder: buildSwapSlippageModalCustomUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Slippage invalid',
                      builder: buildSwapSlippageModalInvalidUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Asset modal',
                      builder: buildSwapAssetModalUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Asset modal - Empty',
                      builder: buildSwapAssetModalEmptyUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Swap Review',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Default',
                      builder: buildSwapReviewDefaultUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'ZEC to external',
                      builder: buildSwapReviewZecToExternalUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Large amount - Left',
                      builder: buildSwapReviewLargeLeftAmountUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Large amount - Right',
                      builder: buildSwapReviewLargeRightAmountUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Large amounts - Both',
                      builder: buildSwapReviewLargeAmountsUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Swap Deposit',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Duration',
                      builder: buildSwapDepositDurationUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Countdown',
                      builder: buildSwapDepositCountdownUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Memo QR',
                      builder: buildSwapDepositMemoQrUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Hardware ZEC',
                      builder: buildSwapDepositHardwareZecUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Timeout',
                      builder: buildSwapDepositTimeoutUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Swap Status',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Progress',
                      builder: buildSwapStatusProgressUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Progress next step',
                      builder: buildSwapStatusProgressNextStepUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Large amount - Left',
                      builder: buildSwapStatusLargeLeftAmountUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Large amount - Right',
                      builder: buildSwapStatusLargeRightAmountUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Large amounts - Both',
                      builder: buildSwapStatusLargeAmountsUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Captured fiat basis',
                      builder: buildSwapStatusCapturedFiatUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Details collapsed',
                      builder: buildSwapStatusDetailsCollapsedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Details expanded',
                      builder: buildSwapStatusDetailsExpandedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Completed',
                      builder: buildSwapStatusCompletedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Failed',
                      builder: buildSwapStatusFailedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Incomplete deposit',
                      builder: buildSwapStatusIncompleteDepositUseCase,
                    ),
                  ],
                ),
              ],
            ),
            WidgetbookFolder(
              name: 'Send',
              children: [
                WidgetbookComponent(
                  name: 'Send page',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Empty state',
                      builder: buildSendEmptyUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Shielded - filled',
                      builder: buildSendShieldedFilledUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Price loading',
                      builder: buildSendPriceLoadingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'USD input',
                      builder: buildSendUsdInputUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Insufficient shielded balance',
                      builder: buildSendNotEnoughUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Shielded - memo too long',
                      builder: buildSendMemoTooLongUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Transparent recipient',
                      builder: buildSendTransparentUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Contact selected',
                      builder: buildSendContactSelectedUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Send review',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Address',
                      builder: buildSendReviewAddressUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Contact',
                      builder: buildSendReviewContactUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Payment request, contact',
                      builder: buildSendReviewPaymentRequestContactUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Payment request, address',
                      builder: buildSendReviewPaymentRequestAddressUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Send status',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'In progress',
                      builder: buildSendStatusInProgressUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Completed',
                      builder: buildSendStatusCompletedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Failed',
                      builder: buildSendStatusFailedUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Verify address modal',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Unknown address',
                      builder: buildVerifyAddressUnknownUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Unknown transparent address',
                      builder: buildVerifyAddressUnknownTransparentUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Known contact',
                      builder: buildVerifyAddressKnownContactUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'O / 0 showcase',
                      builder: buildVerifyAddressActionFooterUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Mobile O / 0 showcase',
                      builder: buildMobileVerifyAddressActionFooterUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Payment request card',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Full',
                      builder: buildPaymentRequestFullUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Pasted link',
                      builder: buildPaymentRequestPastedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Scanned QR - matches link',
                      builder: buildPaymentRequestScannedMatchesLinkUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Scanned QR - link differs',
                      builder: buildPaymentRequestScannedDiffersFromLinkUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Minimal',
                      builder: buildPaymentRequestMinimalUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Long values',
                      builder: buildPaymentRequestLongValuesUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Long values - message expanded',
                      builder: buildPaymentRequestLongValuesExpandedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Address expanded',
                      builder: buildPaymentRequestAddressExpandedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Checking',
                      builder: buildPaymentRequestCheckingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Error - address',
                      builder: buildPaymentRequestInvalidAddressUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Error - not enough ZEC',
                      builder: buildPaymentRequestInsufficientUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Error - syncing',
                      builder: buildPaymentRequestSyncingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Error - syncing stalled',
                      builder: buildPaymentRequestSyncStalledUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Error - check failed',
                      builder: buildPaymentRequestFailedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Replaced notice',
                      builder: buildPaymentRequestReplacedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Transparent recipient',
                      builder: buildPaymentRequestTransparentUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Saved contact recipient',
                      builder: buildPaymentRequestContactUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Own account recipient',
                      builder: buildPaymentRequestOwnAccountUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Own account, address expanded',
                      builder: buildPaymentRequestOwnAccountExpandedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Note without message',
                      builder: buildPaymentRequestNoteOnlyUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'No amount',
                      builder: buildPaymentRequestNoAmountUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Text scale 1.5x',
                      builder: buildPaymentRequestLargeTextUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'RTL mirror',
                      builder: buildPaymentRequestRtlUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Mobile payment request card',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Full',
                      builder: buildMobilePaymentRequestFullUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Pasted link',
                      builder: buildMobilePaymentRequestPastedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Scanned QR - matches link',
                      builder:
                          buildMobilePaymentRequestScannedMatchesLinkUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Scanned QR - link differs',
                      builder:
                          buildMobilePaymentRequestScannedDiffersFromLinkUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Minimal',
                      builder: buildMobilePaymentRequestMinimalUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Long values',
                      builder: buildMobilePaymentRequestLongValuesUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Long values - message expanded',
                      builder:
                          buildMobilePaymentRequestLongValuesExpandedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Address expanded',
                      builder: buildMobilePaymentRequestAddressExpandedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Checking',
                      builder: buildMobilePaymentRequestCheckingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Error - address',
                      builder: buildMobilePaymentRequestInvalidAddressUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Error - not enough ZEC',
                      builder: buildMobilePaymentRequestInsufficientUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Error - syncing',
                      builder: buildMobilePaymentRequestSyncingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Error - check failed',
                      builder: buildMobilePaymentRequestFailedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Replaced notice',
                      builder: buildMobilePaymentRequestReplacedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Transparent recipient',
                      builder: buildMobilePaymentRequestTransparentUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Saved contact recipient',
                      builder: buildMobilePaymentRequestContactUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Own account recipient',
                      builder: buildMobilePaymentRequestOwnAccountUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Own account, address expanded',
                      builder:
                          buildMobilePaymentRequestOwnAccountExpandedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Note without message',
                      builder: buildMobilePaymentRequestNoteOnlyUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'No amount',
                      builder: buildMobilePaymentRequestNoAmountUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Text scale 1.5x',
                      builder: buildMobilePaymentRequestLargeTextUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'RTL mirror',
                      builder: buildMobilePaymentRequestRtlUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Mobile send',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Recipient empty',
                      builder: buildMobileSendRecipientEmptyUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Recipient focused',
                      builder: buildMobileSendRecipientFocusedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Recipient contacts',
                      builder: buildMobileSendRecipientContactsUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Recipient recents',
                      builder: buildMobileSendRecipientRecentsUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Recipient filled',
                      builder: buildMobileSendRecipientFilledUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Amount empty',
                      builder: buildMobileSendAmountEmptyUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Amount error',
                      builder: buildMobileSendAmountErrorUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Amount ready',
                      builder: buildMobileSendAmountReadyUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Amount USD input',
                      builder: buildMobileSendAmountUsdUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Review default',
                      builder: buildMobileSendReviewDefaultUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Review with memo',
                      builder: buildMobileSendReviewWithMemoUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'QR scan',
                      builder: buildMobileSendQrScanUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'QR scan - loading',
                      builder: buildMobileSendQrScanLoadingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'QR scan - requesting',
                      builder: buildMobileSendQrScanRequestingUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'QR scan - denied',
                      builder: buildMobileSendQrScanDeniedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'QR scan - restricted',
                      builder: buildMobileSendQrScanRestrictedUseCase,
                    ),
                  ],
                ),
              ],
            ),
            WidgetbookFolder(
              name: 'Address book',
              children: [
                WidgetbookComponent(
                  name: 'Page',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Contacts list',
                      builder: buildAddressBookContactsListUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Contacts list - Solana menu',
                      builder: buildAddressBookSolanaMenuUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'No contacts',
                      builder: buildAddressBookNoContactsUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Empty search',
                      builder: buildAddressBookEmptySearchUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Modals',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Add contact',
                      builder: buildAddressBookAddContactModalUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Avatar picker',
                      builder: buildAddressBookAvatarModalUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Network selector',
                      builder: buildAddressBookNetworkModalUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Network selector - Empty',
                      builder: buildAddressBookNetworkModalEmptyUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Edit contact',
                      builder: buildAddressBookEditContactModalUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Remove contact',
                      builder: buildAddressBookRemoveContactModalUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Contact picker',
                      builder: buildAddressBookContactPickerModalUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Mobile',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Contacts list',
                      builder: buildMobileContactsListUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'No contacts',
                      builder: buildMobileContactsNoContactsUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Empty search',
                      builder: buildMobileContactsEmptySearchUseCase,
                    ),
                  ],
                ),
              ],
            ),
            WidgetbookFolder(
              name: 'Activity',
              children: [
                WidgetbookComponent(
                  name: 'Page',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Default with batch',
                      builder: buildActivityPageUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Swap receive absorb',
                      builder: buildSwapReceiveAbsorbUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Confidential swap and pay',
                      builder: buildConfidentialActivityPageUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Received receipt',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Transparent to transparent',
                      builder:
                          buildReceivedReceiptTransparentToTransparentUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Transparent to shielded',
                      builder: buildReceivedReceiptTransparentToShieldedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Shielded to shielded',
                      builder: buildReceivedReceiptShieldedToShieldedUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Known sender',
                      builder: buildReceivedReceiptKnownSenderUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Default',
                      builder: buildReceivedReceiptUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'In progress',
                      builder: buildReceivedReceiptInProgressUseCase,
                    ),
                  ],
                ),
                WidgetbookComponent(
                  name: 'Gift Card detail',
                  useCases: [
                    WidgetbookUseCase(
                      name: 'Created batch',
                      builder: buildGiftCardBatchActivityDetailUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Created',
                      builder: buildCreatedGiftCardActivityDetailUseCase,
                    ),
                    WidgetbookUseCase(
                      name: 'Redeemed',
                      builder: buildRedeemedGiftCardActivityDetailUseCase,
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
        WidgetbookFolder(
          name: 'Tokens',
          children: [
            WidgetbookComponent(
              name: 'Typography',
              useCases: [
                WidgetbookUseCase(
                  name: 'All',
                  builder: buildTypographyAllUseCase,
                ),
              ],
            ),
            WidgetbookComponent(
              name: 'Spacing',
              useCases: [
                WidgetbookUseCase(name: 'All', builder: buildSpacingUseCase),
              ],
            ),
            WidgetbookComponent(
              name: 'Icons',
              useCases: [
                WidgetbookUseCase(name: 'All', builder: buildIconsAllUseCase),
              ],
            ),
            WidgetbookComponent(
              name: 'Icon Size',
              useCases: [
                WidgetbookUseCase(name: 'All', builder: buildIconSizeUseCase),
              ],
            ),
            WidgetbookComponent(
              name: 'Radii',
              useCases: [
                WidgetbookUseCase(name: 'All', builder: buildRadiiUseCase),
              ],
            ),
          ],
        ),
        WidgetbookFolder(
          name: 'Components',
          children: [
            WidgetbookComponent(
              name: 'Carousel',
              useCases: [
                WidgetbookUseCase(
                  name: 'Preparation / Interactive',
                  builder: buildCarouselPreparationInteractiveUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Preparation / Card 1',
                  builder: buildCarouselPreparationCardOneUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Preparation / Card 2',
                  builder: buildCarouselPreparationCardTwoUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Preparation / Card 3',
                  builder: buildCarouselPreparationCardThreeUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Migration / Interactive',
                  builder: buildCarouselMigrationInteractiveUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Migration / Card 1',
                  builder: buildCarouselMigrationCardOneUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Migration / Card 2',
                  builder: buildCarouselMigrationCardTwoUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Migration / Card 3',
                  builder: buildCarouselMigrationCardThreeUseCase,
                ),
              ],
            ),
            WidgetbookComponent(
              name: 'Button',
              useCases: [
                WidgetbookUseCase(
                  name: 'Matrix',
                  builder: buildButtonMatrixUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Interactive',
                  builder: buildButtonInteractiveUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Primary / Large',
                  builder: buildButtonPrimaryLargeUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Primary / Medium',
                  builder: buildButtonPrimaryMediumUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Primary / Small',
                  builder: buildButtonPrimarySmallUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Secondary / Large',
                  builder: buildButtonSecondaryLargeUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Secondary / Medium',
                  builder: buildButtonSecondaryMediumUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Secondary / Small',
                  builder: buildButtonSecondarySmallUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Ghost / Large',
                  builder: buildButtonGhostLargeUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Ghost / Medium',
                  builder: buildButtonGhostMediumUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Ghost / Small',
                  builder: buildButtonGhostSmallUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Destructive / Large',
                  builder: buildButtonDestructiveLargeUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Destructive / Medium',
                  builder: buildButtonDestructiveMediumUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Destructive / Small',
                  builder: buildButtonDestructiveSmallUseCase,
                ),
              ],
            ),
            WidgetbookComponent(
              name: 'Chip',
              useCases: [
                WidgetbookUseCase(name: 'All', builder: buildChipUseCase),
              ],
            ),
            WidgetbookComponent(
              name: 'Context Menu',
              useCases: [
                WidgetbookUseCase(
                  name: 'Gallery',
                  builder: buildContextMenuGalleryUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Contact actions',
                  builder: buildContextMenuContactUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Account actions',
                  builder: buildContextMenuAccountUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Narrow width',
                  builder: buildContextMenuNarrowUseCase,
                ),
              ],
            ),
            WidgetbookComponent(
              name: 'Mobile Shell',
              useCases: [
                WidgetbookUseCase(
                  name: 'Top nav variants',
                  builder: buildMobileTopNavVariantsUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Tab bar',
                  builder: buildMobileTabBarUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Shell',
                  builder: buildMobileShellUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Sheet',
                  builder: buildMobileSheetUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Surface card and rows',
                  builder: buildMobileSurfaceCardUseCase,
                ),
              ],
            ),
            WidgetbookComponent(
              name: 'Loading Icon',
              useCases: [
                WidgetbookUseCase(
                  name: 'Animated',
                  builder: buildLoadingIconAnimatedUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Static',
                  builder: buildLoadingIconStaticUseCase,
                ),
              ],
            ),
            WidgetbookComponent(
              name: 'Text Field',
              useCases: [
                WidgetbookUseCase(
                  name: 'Gallery',
                  builder: buildTextFieldGalleryUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Interactive',
                  builder: buildTextFieldInteractiveUseCase,
                ),
              ],
            ),
            WidgetbookComponent(
              name: 'Toast',
              useCases: [
                WidgetbookUseCase(name: 'All', builder: buildToastUseCase),
              ],
            ),
            WidgetbookComponent(
              name: 'Review components',
              useCases: [
                WidgetbookUseCase(
                  name: 'Info rows',
                  builder: buildReviewInfoRowGalleryUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Wrap card - Completed',
                  builder: buildReviewWrapCardCompletedUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Wrap card - Failed (fixed dark)',
                  builder: buildReviewWrapCardFailedUseCase,
                ),
                WidgetbookUseCase(
                  name: 'List rows',
                  builder: buildReviewListRowGalleryUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Buttons stack',
                  builder: buildReviewButtonsStackUseCase,
                ),
              ],
            ),
            WidgetbookComponent(
              name: 'Swap Widget',
              useCases: [
                WidgetbookUseCase(
                  name: 'Input active - Pay amount',
                  builder: buildSwapWidgetFigmaNode1UseCase,
                ),
                WidgetbookUseCase(
                  name: 'Input active - Receive amount',
                  builder: buildSwapWidgetFigmaNode2UseCase,
                ),
                WidgetbookUseCase(
                  name: 'Amount entered',
                  builder: buildSwapWidgetFigmaNode3UseCase,
                ),
                WidgetbookUseCase(
                  name: 'Direction switched',
                  builder: buildSwapWidgetFigmaNode5UseCase,
                ),
                WidgetbookUseCase(
                  name: 'Fiat value input',
                  builder: buildSwapWidgetFigmaNode6UseCase,
                ),
                WidgetbookUseCase(
                  name: 'Unsupported fiat price',
                  builder: buildSwapWidgetUnsupportedFiatUseCase,
                ),
              ],
            ),
          ],
        ),
        WidgetbookFolder(
          name: 'Colors',
          children: [
            WidgetbookComponent(
              name: 'Primitives',
              useCases: [
                WidgetbookUseCase(
                  name: 'Neutral',
                  builder: buildPrimitivesNeutralUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Crimson',
                  builder: buildPrimitivesCrimsonUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Plum',
                  builder: buildPrimitivesPlumUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Gold',
                  builder: buildPrimitivesGoldUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Green',
                  builder: buildPrimitivesGreenUseCase,
                ),
              ],
            ),
            WidgetbookComponent(
              name: 'Background',
              useCases: [
                WidgetbookUseCase(name: 'All', builder: buildBackgroundUseCase),
              ],
            ),
            WidgetbookComponent(
              name: 'Surface',
              useCases: [
                WidgetbookUseCase(name: 'All', builder: buildSurfaceUseCase),
              ],
            ),
            WidgetbookComponent(
              name: 'Border',
              useCases: [
                WidgetbookUseCase(name: 'All', builder: buildBorderUseCase),
              ],
            ),
            WidgetbookComponent(
              name: 'Text',
              useCases: [
                WidgetbookUseCase(name: 'All', builder: buildTextUseCase),
              ],
            ),
            WidgetbookComponent(
              name: 'Icon',
              useCases: [
                WidgetbookUseCase(name: 'All', builder: buildIconUseCase),
              ],
            ),
            WidgetbookComponent(
              name: 'Button',
              useCases: [
                WidgetbookUseCase(
                  name: 'Primary',
                  builder: buildButtonPrimaryUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Secondary',
                  builder: buildButtonSecondaryUseCase,
                ),
                WidgetbookUseCase(
                  name: 'Ghost & Destructive',
                  builder: buildButtonGhostDestructiveUseCase,
                ),
              ],
            ),
            WidgetbookComponent(
              name: 'State',
              useCases: [
                WidgetbookUseCase(name: 'All', builder: buildStateUseCase),
              ],
            ),
            WidgetbookComponent(
              name: 'Fade',
              useCases: [
                WidgetbookUseCase(name: 'All', builder: buildFadeUseCase),
              ],
            ),
          ],
        ),
      ],
    );
  }
}
