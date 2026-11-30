import 'endpoint_selection_capture.dart';
import 'deferred_creation_capture.dart';
import 'near_intents_service_notice_capture.dart';
import 'activity_pagination_capture.dart';
import 'mobile_shield_capture.dart';
import 'mobile_passcode_capture.dart';
import 'mobile_receive_capture.dart';
import '../src/features/ledger/services/ledger_failure_guidance.dart';
import 'desktop_welcome_capture.dart';
import 'language_settings_capture.dart';
import '../widgetbook/desktop_gift_onboarding_use_cases.dart';
import '../widgetbook/desktop_gift_import_use_cases.dart';
import 'desktop_onboarding_intro_capture.dart';
import 'desktop_onboarding_recovery_capture.dart';
import 'desktop_backup_capture.dart';
import 'desktop_onboarding_selection_capture.dart';
import 'mobile_welcome_capture.dart';
import 'mobile_swap_address_capture.dart';
import 'scaled_mobile_rows_capture.dart';
import '../src/features/payment_links/widgets/payment_link_gift_card.dart';
import 'ledger_pairing_capture.dart';
import 'caps_lock_capture.dart';
// ignore_for_file: depend_on_referenced_packages
// Figma comparison tooling is dev-only and may reuse Widgetbook fixtures.

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../src/app_bootstrap.dart';
import '../src/core/layout/app_form_factor.dart';
import '../src/features/ledger/services/ledger_signing_progress.dart';
import '../src/features/ledger/widgets/ledger_signing_modal.dart';
import '../widgetbook/ledger_use_cases.dart';
import '../src/features/onboarding/ledger/ledger_connect_screen.dart';

import '../widgetbook/activity_use_cases.dart';
import '../widgetbook/received_receipt_use_cases.dart';
import '../widgetbook/keystone_use_cases.dart';
import '../widgetbook/payment_link_claim_outcome_use_cases.dart';
import '../widgetbook/home_use_cases.dart';
import '../widgetbook/donation_use_cases.dart';
import '../widgetbook/mobile_donation_use_cases.dart';
import '../widgetbook/mobile_pay_use_cases.dart';
import '../widgetbook/mobile_gift_onboarding_use_cases.dart';
import '../widgetbook/pay_use_cases.dart';
import '../widgetbook/payment_link_mobile_use_cases.dart';
import '../widgetbook/payment_link_amount_currency_use_cases.dart';
import '../widgetbook/payment_link_use_cases.dart';
import '../widgetbook/payment_request_use_cases.dart';
import '../widgetbook/receive_use_cases.dart';
import '../widgetbook/request_amount_use_cases.dart';
import '../widgetbook/send_review_status_use_cases.dart';
import '../widgetbook/send_use_cases.dart';
import '../widgetbook/carousel_use_cases.dart';
import '../widgetbook/screen_use_cases.dart';
import '../widgetbook/mobile_welcome_network_use_cases.dart';
import '../widgetbook/swap_use_cases.dart';
import '../widgetbook/voting_use_cases.dart';
import '../widgetbook/address_book_use_cases.dart';
import '../widgetbook/address_verify_use_cases.dart';
import '../widgetbook/wallet_pir_server_use_cases.dart';
import 'zip321_prefill_use_cases.dart';
import 'gift_card_usage_use_cases.dart';
import 'gift_card_artwork_capture.dart';
import 'mobile_method_selection_capture.dart';
import 'mobile_hardware_selection_capture.dart';
import 'mobile_onboarding_intro_capture.dart';
import 'ledger_recovery_capture.dart';
import 'ledger_onboarding_guidance_capture.dart';
import 'review_info_capture.dart';
import 'slippage_ux_capture.dart';
import 'swap_asset_icons_capture.dart';
import 'swap_activity_capture.dart';
import 'swap_unused_zec_capture.dart';

typedef FigmaCompareScenarioBuilder = Widget Function(BuildContext context);

@immutable
class FigmaCompareScenario {
  const FigmaCompareScenario({
    required this.id,
    required this.description,
    required this.builder,
    this.desktop = true,
    this.mobile = false,
    this.scrollToEnd = false,
    this.allowFocus = false,
    this.allowPointer = false,
    this.renderShadows = false,
    this.outsideScaffold = false,
    this.platform,
  });

  final String id;
  final String description;
  final FigmaCompareScenarioBuilder builder;
  final bool desktop;
  final bool mobile;
  final bool scrollToEnd;
  final bool allowFocus;
  final bool allowPointer;
  final bool renderShadows;

  /// App-level surfaces must receive the same fallback text style as the
  /// production MaterialApp.builder, without a capture-only Material ancestor.
  final bool outsideScaffold;
  final TargetPlatform? platform;
}

/// Deterministic previews for the screens changed on the current branch.
///
/// Add a scenario here only when its builder is isolated from production
/// storage, network, wallet, and Rust state. Widgetbook fixtures are preferred
/// because they are already used to review the same UI states.
const figmaCompareScenarios = <FigmaCompareScenario>[
  FigmaCompareScenario(
    id: 'copy-desktop-reset-countdown',
    description: 'Localized reset button before the safety delay expires',
    builder: buildLostPasswordCountdownUseCase,
  ),
  FigmaCompareScenario(
    id: 'copy-desktop-seed-auth',
    description: 'Localized password instruction before showing recovery words',
    builder: buildSettingsSecretPassphraseGateUseCase,
  ),
  FigmaCompareScenario(
    id: 'copy-desktop-viewing-key-auth',
    description: 'Localized password instruction before showing viewing keys',
    builder: buildSettingsViewingKeyGateUseCase,
  ),
  FigmaCompareScenario(
    id: 'copy-desktop-wallet-link-auth',
    description: 'Localized password instruction before linking a phone',
    builder: buildSettingsWalletLinkConfirmAccessUseCase,
  ),
  FigmaCompareScenario(
    id: 'copy-mobile-reset-final',
    description: 'Localized final reset confirmation and safety countdown',
    builder: buildMobileForgotPasscodeLastWarningUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'copy-mobile-seed-screenshot-warning',
    description: 'Localized recovery word screenshot warning in context',
    builder: buildMobileSecretPassphraseScreenshotWarningUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'desktop-language-welcome',
    description: 'Desktop Welcome language entry and interactive picker',
    builder: buildDesktopWelcomeCapture,
    allowPointer: true,
    renderShadows: true,
  ),
  FigmaCompareScenario(
    id: 'desktop-language-settings',
    description: 'Desktop settings language entry and interactive picker',
    builder: buildSettingsMainUseCase,
    allowPointer: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-language-welcome',
    description: 'Mobile Welcome language entry and interactive sheet',
    builder: buildMobileLanguageWelcomeCapture,
    desktop: false,
    mobile: true,
    allowPointer: true,
    renderShadows: true,
    outsideScaffold: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-language-settings',
    description: 'Mobile settings language entry and interactive sheet',
    builder: buildMobileLanguageSettingsCapture,
    desktop: false,
    mobile: true,
    allowPointer: true,
    outsideScaffold: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-contact-chain-scale-review',
    description: 'Contact chain row with deterministic contact artwork',
    builder: buildMobileContactChainCapture,
    desktop: false,
    mobile: true,
    allowFocus: true,
    allowPointer: true,
    outsideScaffold: true,
    platform: TargetPlatform.android,
  ),
  FigmaCompareScenario(
    id: 'mobile-contact-long-chain-scale-review',
    description: 'Contact chain row with a long network name',
    builder: buildMobileLongContactChainCapture,
    desktop: false,
    mobile: true,
    allowFocus: true,
    allowPointer: true,
    outsideScaffold: true,
    platform: TargetPlatform.android,
  ),
  FigmaCompareScenario(
    id: 'mobile-swap-status-row-scale-review',
    description: 'Swap completed status row at accessibility text sizes',
    builder: buildMobileSwapStatusRowCapture,
    desktop: false,
    mobile: true,
    outsideScaffold: true,
    platform: TargetPlatform.android,
  ),
  FigmaCompareScenario(
    id: 'mobile-warning-status-row-scale-review',
    description: 'Swap warning status row at accessibility text sizes',
    builder: buildMobileWarningStatusRowCapture,
    desktop: false,
    mobile: true,
    outsideScaffold: true,
    platform: TargetPlatform.android,
  ),
  FigmaCompareScenario(
    id: 'mobile-pay-status-row-scale-review',
    description: 'Pay completed details status row at accessibility text sizes',
    builder: buildMobilePayStatusRowCapture,
    desktop: false,
    mobile: true,
    outsideScaffold: true,
    platform: TargetPlatform.android,
  ),
  FigmaCompareScenario(
    id: 'mobile-swap-address-scale-review',
    description: 'Swap recipient address feedback at accessibility text sizes',
    builder: buildMobileSwapAddressCapture,
    desktop: false,
    mobile: true,
    allowFocus: true,
    allowPointer: true,
    outsideScaffold: true,
    platform: TargetPlatform.android,
  ),
  FigmaCompareScenario(
    id: 'mobile-swap-refund-address-scale-review',
    description: 'Swap refund address feedback at accessibility text sizes',
    builder: buildMobileSwapRefundAddressCapture,
    desktop: false,
    mobile: true,
    allowFocus: true,
    allowPointer: true,
    outsideScaffold: true,
    platform: TargetPlatform.android,
  ),
  FigmaCompareScenario(
    id: 'mobile-account-edit-scale-review',
    description: 'Account edit sheet for localized validation and text scaling',
    builder: buildMobileAccountsEditAccountUseCase,
    desktop: false,
    mobile: true,
    allowFocus: true,
    allowPointer: true,
    outsideScaffold: true,
    platform: TargetPlatform.android,
  ),
  FigmaCompareScenario(
    id: 'mobile-account-removal-passcode',
    description: 'Passcode confirmation before account removal',
    builder: buildMobilePasscodeAccountRemovalCapture,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-account-removal-passcode-face-id',
    description: 'Account removal passcode with the Face ID retry action',
    builder: buildMobilePasscodeAccountRemovalFaceIdCapture,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'desktop-endpoint-selection',
    description: 'Desktop endpoint list with Automatic selected',
    builder: buildDesktopEndpointSelectionCapture,
  ),
  FigmaCompareScenario(
    id: 'mobile-endpoint-selection',
    description: 'Mobile endpoint list with Automatic selected',
    builder: buildMobileEndpointSelectionCapture,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'near-intents-service-current',
    description: 'Current NEAR Intents maintenance modal with affected chains',
    builder: buildCurrentServiceNoticeCapture,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'near-intents-service-all-chains',
    description: 'Current NEAR Intents maintenance modal for all chains',
    builder: buildAllChainsServiceNoticeCapture,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'near-intents-service-pay',
    description: 'Current NEAR Intents service modal on Pay',
    builder: buildPayServiceNoticeCapture,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'activity-swap-failed-support',
    description: 'Existing refund support modal or sheet on failed swap',
    builder: buildSwapActivityFailedSupportCapture,
    mobile: true,
    outsideScaffold: true,
    allowPointer: true,
  ),
  FigmaCompareScenario(
    id: 'activity-pay-failed-support',
    description: 'Existing refund support modal or sheet on failed pay',
    builder: buildPayActivityFailedSupportCapture,
    mobile: true,
    outsideScaffold: true,
    allowPointer: true,
  ),
  FigmaCompareScenario(
    id: 'activity-swap-failed',
    description: 'Failed Swap with the support prompt',
    builder: buildSwapActivityFailedCapture,
    mobile: true,
    allowPointer: true,
  ),
  FigmaCompareScenario(
    id: 'activity-pay-failed',
    description: 'Failed Pay with the support prompt',
    builder: buildPayActivityFailedCapture,
    mobile: true,
    allowPointer: true,
  ),
  FigmaCompareScenario(
    id: 'activity-swap-expired',
    description: 'Expired Swap with deposit support guidance',
    builder: buildSwapActivityExpiredCapture,
    mobile: true,
    allowPointer: true,
  ),
  FigmaCompareScenario(
    id: 'activity-swap-unused-zec',
    description: 'Completed exact-output Swap with its unused ZEC returned',
    builder: buildSwapUnusedZecCapture,
    mobile: true,
    allowPointer: true,
  ),
  FigmaCompareScenario(
    id: 'activity-pay-unused-zec',
    description: 'Completed Pay with its unused ZEC returned',
    builder: buildPayUnusedZecCapture,
    mobile: true,
    allowPointer: true,
  ),
  FigmaCompareScenario(
    id: 'activity-feed-unused-zec',
    description: 'Completed Swap and Pay rows with their unused ZEC folded in',
    builder: buildSwapUnusedZecActivityCapture,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'activity-swap-refunded',
    description: 'Refunded Swap without failure support notice',
    builder: buildSwapActivityRefundedCapture,
    mobile: true,
    allowPointer: true,
  ),
  FigmaCompareScenario(
    id: 'activity-swap-deposit-recovery',
    description: 'External deposit with the incorrect deposit help closed',
    builder: buildSwapDepositRecoveryCapture,
    mobile: true,
    outsideScaffold: true,
    allowPointer: true,
  ),
  FigmaCompareScenario(
    id: 'activity-swap-deposit-recovery-open',
    description: 'Incorrect deposit recovery help opened from Activity',
    builder: buildSwapDepositRecoveryCapture,
    mobile: true,
    outsideScaffold: true,
    allowPointer: true,
  ),
  FigmaCompareScenario(
    id: 'activity-swap-processing',
    description: 'Production Activity swap detail while processing',
    builder: buildSwapActivityProcessingCapture,
    mobile: true,
    allowPointer: true,
  ),
  FigmaCompareScenario(
    id: 'activity-pay-processing',
    description: 'Production Activity Pay detail while processing',
    builder: buildPayActivityProcessingCapture,
    mobile: true,
    allowPointer: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-shield-ledger-connection-help',
    description: 'Ledger pairing recovery inside the mobile shielding scene',
    builder: buildLedgerInlineConnectionHelpUseCase,
    desktop: false,
    mobile: true,
    allowPointer: true,
    platform: TargetPlatform.iOS,
  ),
  FigmaCompareScenario(
    id: 'ledger-mobile-connection-help-ios',
    description: 'Mobile Ledger discovery and manual pairing recovery on iOS',
    builder: buildLedgerMobileConnectionHelpUseCase,
    desktop: false,
    mobile: true,
    allowPointer: true,
    platform: TargetPlatform.iOS,
  ),
  FigmaCompareScenario(
    id: 'ledger-mobile-connection-help-android',
    description:
        'Mobile Ledger discovery and manual pairing recovery on Android',
    builder: buildLedgerMobileConnectionHelpUseCase,
    desktop: false,
    mobile: true,
    allowPointer: true,
    platform: TargetPlatform.android,
  ),
  FigmaCompareScenario(
    id: 'pay-confidential-amount',
    description: 'Confidential pay prototype: standard mode on the amount step',
    builder: buildConfidentialPayAmountUseCase,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'pay-confidential-amount-on',
    description:
        'Confidential pay prototype: confidential mode on the amount step',
    builder: buildConfidentialPayAmountOnUseCase,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'pay-confidential-liquidity',
    description:
        'Confidential pay prototype: no standard quote on the recipient step',
    builder: buildConfidentialPayLiquidityUseCase,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'pay-confidential-review',
    description: 'Confidential pay prototype: confidential review',
    builder: buildConfidentialPayReviewUseCase,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'pay-confidential-in-progress',
    description: 'Confidential pay prototype: confidential payment in progress',
    builder: buildConfidentialPayInProgressUseCase,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'pay-confidential-completed',
    description: 'Confidential pay prototype: confidential payment completed',
    builder: buildConfidentialPayCompletedUseCase,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'swap-confidential-standard',
    description: 'Confidential swap prototype: standard quote ready',
    builder: buildConfidentialSwapStandardUseCase,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'swap-confidential-settings',
    description: 'Confidential swap prototype: settings',
    builder: buildConfidentialSwapSettingsUseCase,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'swap-confidential-settings-on',
    description: 'Confidential swap prototype: settings-on',
    builder: buildConfidentialSwapSettingsOnUseCase,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'swap-confidential-liquidity',
    description: 'Confidential swap prototype: liquidity',
    builder: buildConfidentialSwapLiquidityUseCase,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'swap-confidential-minimum',
    description: 'Confidential swap prototype: minimum',
    builder: buildConfidentialSwapMinimumUseCase,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'swap-confidential-network',
    description: 'Confidential swap prototype: network',
    builder: buildConfidentialSwapNetworkUseCase,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'swap-confidential-ready',
    description: 'Confidential swap prototype: ready',
    builder: buildConfidentialSwapReadyUseCase,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'swap-confidential-loading',
    description: 'Confidential swap prototype: loading',
    builder: buildConfidentialSwapLoadingUseCase,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'swap-confidential-review',
    description: 'Confidential swap prototype: review',
    builder: buildConfidentialSwapReviewUseCase,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'swap-confidential-status',
    description: 'Confidential swap prototype: status',
    builder: buildConfidentialSwapStatusUseCase,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'swap-confidential-completed',
    description: 'Confidential swap prototype: completed',
    builder: buildConfidentialSwapCompletedUseCase,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'ledger-onboarding-access-preparing',
    description: 'Ledger onboarding: Bluetooth access check before discovery',
    builder: buildLedgerOnboardingAccessPreparation,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'ledger-onboarding-access-restricted',
    description: 'Ledger onboarding: restricted access with close and settings',
    builder: buildLedgerOnboardingAccessRestricted,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'ledger-onboarding-viewing-key-approval',
    description: 'Ledger onboarding: viewing-key approval names the account',
    builder: buildLedgerOnboardingViewingKeyApproval,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'ledger-onboarding-usb-error',
    description: 'Ledger onboarding: USB account export recovery',
    builder: buildLedgerOnboardingUsbError,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'ledger-recovery-restricted-android',
    description: 'Ledger recovery: Android nearby devices restricted',
    builder: buildLedgerPermissionRestrictedCapture,
    desktop: false,
    mobile: true,
    platform: TargetPlatform.android,
  ),
  FigmaCompareScenario(
    id: 'ledger-recovery-restricted-location',
    description: 'Ledger recovery: legacy Android location restricted',
    builder: buildLedgerLocationRestrictedCapture,
    desktop: false,
    mobile: true,
    platform: TargetPlatform.android,
  ),
  FigmaCompareScenario(
    id: 'mobile-passcode-change',
    description: 'Responsive mobile passcode change',
    builder: buildMobilePasscodeChangeCapture,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-passcode-create',
    description: 'Responsive mobile passcode create',
    builder: buildMobilePasscodeCreateCapture,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-passcode-unlock',
    description: 'Responsive mobile passcode unlock',
    builder: buildMobilePasscodeUnlockCapture,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-passcode-viewing-key',
    description: 'Responsive mobile passcode viewing-key',
    builder: buildMobilePasscodeViewingKeyCapture,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-passcode-seed-phrase',
    description: 'Responsive mobile passcode seed-phrase',
    builder: buildMobilePasscodeSeedPhraseCapture,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-adaptive-home-wide',
    description:
        'Wide mobile window with persistent mobile sidebar and sync footer',
    builder: buildMobileAdaptiveHomeUseCase,
    desktop: false,
    mobile: true,
    outsideScaffold: true,
    platform: TargetPlatform.iOS,
  ),
  FigmaCompareScenario(
    id: 'mobile-adaptive-home-locked',
    description: 'Fully locked mobile sidebar with unobscured live sync footer',
    builder: buildMobileAdaptiveHomeLockedUseCase,
    desktop: false,
    mobile: true,
    allowPointer: true,
    allowFocus: true,
    renderShadows: true,
    outsideScaffold: true,
    platform: TargetPlatform.iOS,
  ),
  FigmaCompareScenario(
    id: 'mobile-adaptive-home-locked-synced',
    description: 'Locked mobile sidebar with a bright completed sync indicator',
    builder: buildMobileAdaptiveHomeLockedSyncedUseCase,
    desktop: false,
    mobile: true,
    allowPointer: true,
    allowFocus: true,
    renderShadows: true,
    outsideScaffold: true,
    platform: TargetPlatform.iOS,
  ),
  FigmaCompareScenario(
    id: 'mobile-adaptive-accounts-modal',
    description: 'Full-window accounts modal over the adaptive mobile shell',
    builder: buildMobileAdaptiveAccountsModalUseCase,
    desktop: false,
    mobile: true,
    outsideScaffold: true,
    platform: TargetPlatform.iOS,
  ),
  FigmaCompareScenario(
    id: 'mobile-adaptive-home-closed',
    description:
        'Closed system-side layout preserving the existing mobile Home',
    builder: buildMobileAdaptiveHomeClosedUseCase,
    desktop: false,
    mobile: true,
    outsideScaffold: true,
    platform: TargetPlatform.iOS,
  ),
  FigmaCompareScenario(
    id: 'mobile-ledger-shield-home-flow',
    description: 'Ledger shielding stages and continuous particle resolution',
    allowPointer: true,
    builder: buildMobileLedgerShieldHomeFlowUseCase,
    desktop: false,
    mobile: true,
    renderShadows: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-keystone-shield-home-flow',
    description: 'Keystone shielding: QR and camera particle transitions',
    allowPointer: true,
    builder: buildMobileKeystoneShieldHomeFlowUseCase,
    desktop: false,
    mobile: true,
    renderShadows: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-shield-home-flow',
    description: 'Mobile home to shielding with a frozen blurred backdrop',
    builder: buildMobileShieldHomeFlowUseCase,
    desktop: false,
    mobile: true,
    allowPointer: true,
    renderShadows: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-shield-reference-review',
    description: 'Original video: Transparent Balance',
    builder: buildMobileShieldReferenceReview,
    desktop: false,
    mobile: true,
    renderShadows: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-shield-reference-result',
    description: 'Original video: Shielded successfully',
    builder: buildMobileShieldReferenceResult,
    desktop: false,
    mobile: true,
    renderShadows: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-shield-review',
    description: 'Mobile shielding: Review',
    builder: buildMobileShieldReview,
    desktop: false,
    mobile: true,
    renderShadows: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-shield-cloud',
    description: 'Mobile shielding: Processing cloud',
    builder: buildMobileShieldCloud,
    desktop: false,
    mobile: true,
    renderShadows: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-shield-result',
    description: 'Mobile shielding: Submitted result',
    builder: buildMobileShieldResult,
    desktop: false,
    mobile: true,
    renderShadows: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-shield-keystone',
    description: 'Mobile shielding: Keystone approval',
    builder: buildMobileShieldKeystone,
    desktop: false,
    mobile: true,
    renderShadows: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-shield-ledger',
    description: 'Mobile shielding: Ledger approval',
    builder: buildMobileShieldLedger,
    desktop: false,
    mobile: true,
    renderShadows: true,
  ),
  FigmaCompareScenario(
    id: 'ironwood-label-audit-desktop-activity',
    description:
        'Ordinary Ironwood sends and receives in desktop Home activity',
    builder: buildDesktopIronwoodLabelAuditActivityUseCase,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'ironwood-label-audit-mobile-activity',
    description: 'Ordinary Ironwood sends and receives in mobile Activity',
    builder: buildMobileIronwoodLabelAuditActivityUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'ironwood-label-audit-mobile-sent',
    description:
        'Mobile sent receipt with raw Ironwood transaction pool values',
    builder: buildMobileIronwoodLabelAuditSentUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'swap-asset-icons',
    description: 'Bundled swap token logos and chain badges',
    builder: buildSwapAssetIconsCapture,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'desktop-home-setup',
    description: 'Desktop Home backup and education reminders',
    builder: buildDesktopHomeSetupUseCase,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-home-cached-balance',
    description: 'Home and sidebar show cached balance before history loads',
    builder: buildDesktopHomeCachedBalanceUseCase,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-home-activity-skeleton',
    description: 'Home Activity skeleton with five rows',
    builder: buildDesktopHomeActivitySkeletonUseCase,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-home-five-activities',
    description: 'Same Home layout with five loaded Activity rows',
    builder: buildDesktopHomeFiveActivitiesUseCase,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'mobile-home-activity-skeleton',
    description: 'Mobile Home Activity skeleton with five rows',
    builder: buildMobileHomeActivitySkeletonUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-home-five-activities',
    description: 'Same mobile Home layout with five loaded Activity rows',
    builder: buildMobileHomeFiveActivitiesUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'desktop-home-unknown-balance',
    description: 'Home and sidebar do not turn an unknown balance into zero',
    builder: buildDesktopHomeUnknownBalanceUseCase,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-home-initial-scan',
    description: 'Home and sidebar keep the actual initial scan presentation',
    builder: buildDesktopHomeInitialScanUseCase,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-home-activity-error',
    description: 'Activity error message centered below the desktop balance',
    builder: buildDesktopHomeActivityErrorUseCase,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-home-empty-activity',
    description: 'Existing illustrated empty activity state on desktop Home',
    builder: buildDesktopHomeEmptyActivityUseCase,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-home-setup-importing',
    description: 'Desktop setup reminders during the initial scan',
    builder: buildDesktopHomeSetupImportingUseCase,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'address-book-no-contacts',
    description: 'Desktop address book with no saved contacts',
    builder: buildAddressBookNoContactsUseCase,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'address-book-empty-search',
    description: 'Desktop address book with no search results',
    builder: buildAddressBookEmptySearchUseCase,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'mobile-address-book-no-contacts',
    description: 'Mobile address book with no saved contacts',
    builder: buildMobileContactsNoContactsUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-address-book-empty-search',
    description: 'Mobile address book with no search results',
    builder: buildMobileContactsEmptySearchUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'desktop-gift-education',
    description: 'Desktop post-setup Zcash introduction',
    builder: buildDesktopZcashEducationIntroUseCase,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-gift-education-address-types',
    description: 'Desktop post-setup address types',
    builder: buildDesktopZcashEducationAddressTypesUseCase,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-gift-education-things-to-know',
    description: 'Desktop post-setup things to know',
    builder: buildDesktopZcashEducationThingsToKnowUseCase,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-gift-entry',
    description: 'Gift Card entry',
    builder: buildDesktopGiftEntryUseCase,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-gift-scan-active',
    description:
        'Gift Card desktop scan page with a deterministic camera preview',
    builder: buildDesktopGiftScanActiveUseCase,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-gift-scan-denied',
    description: 'Gift Card desktop scan page camera permission recovery',
    builder: buildDesktopGiftScanDeniedUseCase,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-gift-additional-entry',
    description: 'Gift Card entry for an additional account',
    builder: buildDesktopGiftAdditionalEntryUseCase,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-gift-checking',
    description: 'Gift Card inspection pending',
    builder: buildDesktopGiftCheckingUseCase,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-gift-inspected',
    description: 'Gift Card ready for new wallet setup',
    builder: buildDesktopGiftInspectedUseCase,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-gift-receiving-account',
    description: 'Gift imported receiving account choice',
    builder: buildDesktopGiftReceivingAccountUseCase,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-gift-receiving-many',
    description: 'Gift imported account list scrolling',
    builder: buildDesktopGiftReceivingManyAccountsUseCase,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-gift-receiving-pending',
    description: 'Gift recipient confirmation pending',
    builder: buildDesktopGiftReceivingPendingUseCase,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-gift-receiving-error',
    description: 'Gift recipient confirmation failure and retry',
    builder: buildDesktopGiftReceivingErrorUseCase,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-gift-password',
    description: 'Gift Card first-wallet password',
    builder: buildDesktopGiftPasswordUseCase,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-gift-check-error',
    description: 'Gift Card inspection failure and retry',
    builder: buildDesktopGiftCheckErrorUseCase,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-gift-already-received',
    description: 'Gift Card check for a card this wallet already received',
    builder: buildDesktopGiftAlreadyReceivedUseCase,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-gift-received-by-removed-account',
    description: 'Gift Card check for a card a removed account received',
    builder: buildDesktopGiftReceivedByRemovedAccountUseCase,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-gift-long-scan',
    description: 'Gift Card long scan consent',
    builder: buildDesktopGiftLongScanUseCase,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-backup-intro',
    description: 'Desktop backup warning and reminder actions',
    builder: buildDesktopBackupIntroCapture,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-backup-gate',
    description: 'Desktop backup password confirmation',
    builder: buildDesktopBackupGateCapture,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-backup-reveal',
    description: 'Desktop masked phrase, birthday and backup completion',
    builder: buildDesktopBackupRevealCapture,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-backup-reveal-bip39',
    description:
        'Desktop backup with a masked phrase and extra BIP39 passphrase',
    builder: buildDesktopBackupRevealBip39Capture,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-backup-reveal-bip39-end',
    description: 'Desktop backup with BIP39 scrolled to the birthday card',
    builder: buildDesktopBackupRevealBip39Capture,
    scrollToEnd: true,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-backup-save-error-bip39',
    description: 'Desktop backup with BIP39 after storage failure',
    builder: buildDesktopBackupSaveErrorBip39Capture,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-backup-save-error-bip39-end',
    description:
        'Desktop BIP39 save failure scrolled to the full birthday card',
    builder: buildDesktopBackupSaveErrorBip39Capture,
    scrollToEnd: true,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-backup-save-error',
    description: 'Desktop backup completion after storage failure',
    builder: buildDesktopBackupSaveErrorCapture,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-backup-save-pending',
    description: 'Desktop backup completion waiting for persistence',
    builder: buildDesktopBackupSavePendingCapture,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-backup-defer-error',
    description: 'Desktop reminder deferral after storage failure',
    builder: buildDesktopBackupDeferErrorCapture,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-backup-defer-pending',
    description: 'Desktop reminder deferral waiting for persistence',
    builder: buildDesktopBackupDeferPendingCapture,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-settings-phrase',
    description: 'Existing desktop Settings reveal with no pending backup',
    builder: buildDesktopSettingsPhraseCapture,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-onboarding-create-password',
    description:
        'First account password with backup and education deferred to Home',
    builder: buildDeferredCreationPasswordCapture,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-onboarding-recovery',
    description: 'Desktop interrupted account persistence and retry action',
    builder: buildDesktopSetupInterruptedCapture,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-onboarding-recovery-uncertain',
    description: 'Desktop unconfirmed wallet DB state and recovery action',
    builder: buildDesktopSetupUncertainCapture,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-onboarding-recovery-retry-error',
    description: 'Desktop interrupted setup after a bootstrap retry failure',
    builder: buildDesktopSetupRetryErrorCapture,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-onboarding-recovery-pending',
    description: 'Desktop interrupted setup while reloading bootstrap',
    builder: buildDesktopSetupPendingCapture,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-onboarding-ledger-recovery',
    description: 'Desktop Ledger interrupted account persistence',
    builder: buildDesktopLedgerSetupInterruptedCapture,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-onboarding-submit-error',
    description: 'Desktop ordinary setup error remains editable and retryable',
    builder: buildDesktopSetupOrdinaryErrorCapture,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-gift-card-claim-checking',
    description: 'Discovered Gift Card on the checking surface at 50%',
    builder: buildPaymentLinkReceivedCheckingUseCase,
  ),
  FigmaCompareScenario(
    id: 'mobile-gift-card-claim-checking',
    description: 'Discovered Gift Card on the checking surface at 50%',
    builder: buildMobilePaymentLinkReceivedCheckingUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-gift-onboarding-funding-found',
    description: 'Walletless Gift Card with funding found and 50% progress',
    builder: buildMobileGiftOnboardingFundingFound,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'gift-card-amount-zec',
    description: 'Gift card amount in ZEC with its USD estimate',
    builder: buildGiftCardZecAmountUseCase,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'gift-card-rogue-cat-amount',
    description: 'Rogue cat gift card amount and artwork selector',
    builder: buildRogueCatGiftCardAmountCapture,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'gift-card-rogue-cat-qr',
    description: 'Rogue cat gift card QR share artwork',
    builder: buildRogueCatGiftCardQrCapture,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'gift-card-amount-usd',
    description: 'Gift card amount in USD with its canonical ZEC value',
    builder: buildGiftCardUsdAmountUseCase,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'gift-card-amount-empty',
    description: 'Gift card input unit selector before entering an amount',
    builder: buildGiftCardEmptyAmountUseCase,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'gift-card-amount-price-loading',
    description: 'ZEC entry with a pending USD price and disabled USD selector',
    builder: buildGiftCardAmountPriceLoadingUseCase,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'gift-card-amount-price-unavailable',
    description: 'ZEC entry remains available without a live USD price',
    builder: buildGiftCardAmountPriceUnavailableUseCase,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'desktop-onboarding-welcome',
    description: 'Desktop initial Welcome with deterministic video poster',
    builder: buildDesktopWelcomeCapture,
    renderShadows: true,
  ),
  FigmaCompareScenario(
    id: 'desktop-onboarding-welcome-hover',
    description: 'Desktop Welcome gift activation with a mouse hover',
    builder: buildDesktopWelcomeCapture,
    allowPointer: true,
    renderShadows: true,
  ),
  FigmaCompareScenario(
    id: 'desktop-onboarding-add-account-welcome',
    description: 'Desktop additional-account Welcome with deterministic poster',
    builder: buildDesktopAddAccountWelcomeCapture,
    renderShadows: true,
  ),
  FigmaCompareScenario(
    id: 'desktop-onboarding-intro',
    description: 'Desktop onboarding introduction and sidebar spacing',
    builder: buildDesktopOnboardingIntroCapture,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-onboarding-customise',
    description:
        'Desktop imported-account name and profile picture customisation',
    builder: buildCustomiseAccountUseCase,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-onboarding-import-customise',
    description: 'Desktop imported-account sidebar spacing',
    builder: buildImportCustomiseAccountUseCase,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-onboarding-ledger-sidebar',
    description: 'Desktop Ledger sidebar spacing without device state',
    builder: _buildLedgerOnboardingSidebar,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-onboarding-keystone-sidebar',
    description: 'Desktop Keystone sidebar spacing without camera state',
    builder: buildDesktopKeystoneSidebarCapture,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-onboarding-import',
    description: 'Desktop onboarding import method selection',
    builder: buildDesktopOnboardingImportCapture,
  ),
  FigmaCompareScenario(
    id: 'desktop-onboarding-hardware',
    description: 'Desktop onboarding hardware wallet selection',
    builder: buildDesktopOnboardingHardwareCapture,
  ),
  FigmaCompareScenario(
    id: 'settings-uninstall-confirm',
    description: 'Desktop uninstall confirmation with wallet data warning',
    builder: buildSettingsUninstallConfirmUseCase,
  ),
  FigmaCompareScenario(
    id: 'settings-wallet-link-success',
    description: 'Desktop WalletLink completion with imported item counts',
    builder: buildSettingsWalletLinkSuccessUseCase,
  ),
  FigmaCompareScenario(
    id: 'settings-wallet-link-expired',
    description: 'Desktop WalletLink expired code recovery',
    builder: buildSettingsWalletLinkExpiredUseCase,
  ),
  FigmaCompareScenario(
    id: 'gift-card-value',
    description: 'Gift card value typography and optional fiat amount',
    builder: _giftCardValueCapture,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-forgot-passcode-warning',
    description: 'Reset confirmation including unbacked account warning',
    builder: buildMobileForgotPasscodeSheetUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-accounts-unbacked-removal',
    description: 'Unbacked software account removal warning',
    builder: buildMobileAccountsUnbackedUpRemoveCapture,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-accounts-unbacked-reset',
    description: 'Last unbacked software account resets the wallet',
    builder: buildMobileAccountsUnbackedUpResetCapture,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-gift-onboarding-inspected',
    description: 'Checked Gift Card and new/import wallet actions',
    builder: buildMobileGiftOnboardingInspected,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-gift-onboarding-entry',
    description: 'Walletless Gift Card entry',
    builder: buildMobileGiftOnboardingEntry,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-gift-add-account-entry',
    description: 'Existing wallet Gift Card entry for a new account',
    builder: buildMobileGiftAddAccountEntry,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-gift-add-account-inspected',
    description: 'Checked Gift Card with account-oriented actions',
    builder: buildMobileGiftAddAccountInspected,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-gift-onboarding-checking',
    description: 'Gift Card inspection skeleton without amount or artwork',
    builder: buildMobileGiftOnboardingChecking,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-gift-onboarding-passcode',
    description:
        'Gift Card passcode setup with an automatically generated persona',
    builder: buildMobileGiftOnboardingPasscode,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-welcome-network-off',
    description: 'Mobile welcome network settings: off',
    builder: buildMobileWelcomeNetworkOff,
    renderShadows: true,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-welcome-private-queries-enabled',
    description: 'Mobile welcome network settings with private queries on',
    builder: buildMobileWelcomePrivateQueriesEnabled,
    renderShadows: true,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-welcome-private-queries-changing',
    description: 'Mobile welcome network settings while saving private queries',
    builder: buildMobileWelcomePrivateQueriesChanging,
    renderShadows: true,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-welcome-private-queries-failed',
    description:
        'Mobile welcome network settings after private queries save fails',
    builder: buildMobileWelcomePrivateQueriesFailed,
    renderShadows: true,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-welcome-network-connecting',
    description: 'Mobile welcome network settings: connecting',
    builder: buildMobileWelcomeNetworkConnecting,
    renderShadows: true,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-welcome-network-connected',
    description: 'Mobile welcome network settings: connected',
    builder: buildMobileWelcomeNetworkConnected,
    renderShadows: true,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-welcome-network-switching',
    description: 'Mobile welcome network settings: switching',
    builder: buildMobileWelcomeNetworkSwitching,
    renderShadows: true,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-welcome-network-failed',
    description: 'Mobile welcome network settings: failed',
    builder: buildMobileWelcomeNetworkFailed,
    renderShadows: true,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-welcome-network-save-failed',
    description: 'Mobile welcome network settings: save-failed',
    builder: buildMobileWelcomeNetworkSaveFailed,
    renderShadows: true,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-welcome-network-rpc-wrong-network',
    description: 'Mobile welcome network settings: rpc-wrong-network',
    builder: buildMobileWelcomeNetworkWrongChain,
    renderShadows: true,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-welcome-network-rpc-save-failed',
    description: 'Mobile welcome network settings: rpc-save-failed',
    builder: buildMobileWelcomeNetworkRpcSaveFailed,
    renderShadows: true,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-welcome-network-rpc-checking',
    description: 'Mobile welcome network settings: rpc-checking',
    builder: buildMobileWelcomeNetworkRpcPending,
    renderShadows: true,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-onboarding-welcome',
    description: 'Mobile initial Welcome with deterministic video poster',
    builder: buildMobileWelcomeCapture,
    renderShadows: true,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-onboarding-add-account-welcome',
    description: 'Mobile Welcome without Gift Card activation',
    builder: buildMobileAddAccountWelcomeCapture,
    renderShadows: true,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-onboarding-intro',
    description: 'Mobile Introduction: About Zcash',
    builder: buildMobileOnboardingIntroCapture,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-onboarding-hardware',
    description: 'Mobile hardware wallet selection with Ledger available',
    builder: buildMobileHardwareSelectionCapture,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'caps-lock-unlock',
    description: 'Unlock screen with Caps Lock warning',
    builder: buildCapsLockUnlockCapture,
    allowFocus: true,
  ),
  FigmaCompareScenario(
    id: 'caps-lock-set-password',
    description: 'Set password screen with Caps Lock warning',
    builder: buildCapsLockSetPasswordCapture,
    allowFocus: true,
  ),
  FigmaCompareScenario(
    id: 'caps-lock-confirm-password',
    description: 'Set password confirmation field with Caps Lock warning',
    builder: buildCapsLockConfirmPasswordCapture,
    allowFocus: true,
  ),
  FigmaCompareScenario(
    id: 'caps-lock-settings',
    description: 'Change password access gate with Caps Lock warning',
    builder: buildCapsLockSettingsCapture,
    allowFocus: true,
  ),
  FigmaCompareScenario(
    id: 'caps-lock-remove-account',
    description: 'Account removal modal with Caps Lock warning',
    builder: buildCapsLockRemoveAccountCapture,
    allowFocus: true,
  ),

  FigmaCompareScenario(
    id: 'ledger-recovery-picker-permission',
    description: 'Ledger onboarding: permission recovery',
    builder: buildLedgerPickerPermissionCapture,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'ledger-recovery-permission-restored',
    description: 'Ledger recovery: permission restored, manual retry',
    builder: buildLedgerPermissionRestoredCapture,
    desktop: true,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'ledger-recovery-location-permission',
    description: 'Ledger recovery: legacy Android location permission',
    builder: buildLedgerLocationPermissionCapture,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'ledger-recovery-permission-request',
    description: 'Ledger recovery: request permission',
    builder: buildLedgerPermissionRequestCapture,
    desktop: true,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'ledger-recovery-permission-restricted',
    description: 'Ledger recovery: restricted permission',
    builder: buildLedgerPermissionRestrictedCapture,
    desktop: true,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'ledger-recovery-permission',
    description: 'Ledger recovery: permission',
    builder: buildLedgerPermissionCapture,
    desktop: true,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'ledger-mobile-large-text',
    description: 'Mobile Ledger picker with large text',
    builder: buildLedgerMobileLargeTextCapture,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'ledger-searching',
    description: 'Ledger discovery in progress',
    builder: buildLedgerSearchingCapture,
    desktop: true,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'ledger-searching-devices',
    description: 'Ledger discovery with selectable devices',
    builder: buildLedgerSearchingDevicesCapture,
    allowPointer: true,
    desktop: true,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'ledger-device-selection',
    description: 'Ledger select before Bluetooth interaction',
    builder: buildLedgerDeviceSelectionCapture,
    allowPointer: true,
    desktop: true,
    mobile: true,
  ),

  FigmaCompareScenario(
    id: 'ledger-saved',
    description: 'Save another Ledger, then wait for manual rediscovery',
    builder: buildLedgerDeviceSelectionCapture,
    desktop: true,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'ledger-known-device-connecting',
    description: 'Saved Ledger connection without viewing-key approval',
    builder: buildLedgerKnownDeviceConnectingCapture,
    allowPointer: true,
    desktop: true,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'ledger-android-pairing-invalid',
    description: 'Android confirmed key loss recovery',
    builder: buildLedgerAndroidInvalidPairingCapture,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'ledger-request-declined',
    description: 'Request declined after selecting the saved Ledger',
    builder: buildLedgerRequestDeclinedCapture,
    allowPointer: true,
    desktop: true,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'ledger-request-failed',
    description: 'General request failure after selecting the saved Ledger',
    builder: buildLedgerRequestFailedCapture,
    desktop: true,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'ledger-pairing-invalid',
    description: 'Confirmed invalid Bluetooth pairing',
    builder: buildLedgerInvalidPairingCapture,
    desktop: true,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'ledger-repairing',
    description: 'Ledger verified re-pairing',
    builder: buildLedgerRePairingCapture,
    desktop: true,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'ledger-recovery-pairing',
    description: 'Ledger recovery: pairing',
    builder: buildLedgerPairingCapture,
    desktop: true,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'ledger-recovery-bluetooth-off',
    description: 'Ledger recovery: bluetooth-off',
    builder: buildLedgerBluetoothOffCapture,
    desktop: true,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'ledger-recovery-disconnected',
    description: 'Ledger recovery: disconnected',
    builder: buildLedgerDisconnectedCapture,
    desktop: true,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'ledger-recovery-busy',
    description: 'Ledger recovery: busy',
    builder: buildLedgerBusyCapture,
    desktop: true,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'ledger-recovery-location',
    description: 'Ledger recovery: location',
    builder: buildLedgerLocationCapture,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'ledger-recovery-picker-pairing',
    description: 'Ledger recovery: picker-pairing',
    builder: buildLedgerPickerPairingCapture,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'ledger-recovery-picker-location',
    description: 'Ledger recovery: picker-location',
    builder: buildLedgerPickerLocationCapture,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'ledger-signing-preparing',
    description: 'Ledger signing: preparing',
    builder: _buildLedgerSigningPreparing,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'ledger-signing-processing',
    description: 'Ledger signing: processing',
    builder: _buildLedgerSigningProcessing,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'ledger-signing-processing-nano',
    description: 'Ledger signing: Nano X preparation time guidance',
    builder: _buildLedgerSigningProcessingNano,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'ledger-signing-checking',
    description: 'Ledger signing: checking device readiness',
    builder: _buildLedgerSigningChecking,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'ledger-signing-opening',
    description: 'Ledger signing: confirm opening Zcash',
    builder: _buildLedgerSigningOpening,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'ledger-signing-processing-multiple',
    description: 'Ledger signing: processing transaction one of two',
    builder: _buildLedgerSigningProcessingMultiple,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'ledger-signing-reviewing',
    description: 'Ledger signing: reviewing',
    builder: _buildLedgerSigningReviewing,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'ledger-signing-finishing',
    description: 'Ledger signing: finishing',
    builder: _buildLedgerSigningFinishing,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'ledger-signing-proofs-pending',
    description: 'Ledger signing: approved while Vizor finishes preparation',
    builder: _buildLedgerSigningProofsPending,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'ledger-signing-declined',
    description: 'Desktop Ledger rejection retains completed preparation',
    builder: _buildLedgerSigningDeclined,
  ),
  FigmaCompareScenario(
    id: 'ledger-signing-tex-declined',
    description: 'Desktop Ledger rejection retains TEX approval one',
    builder: _buildLedgerSigningTexDeclined,
  ),
  FigmaCompareScenario(
    id: 'ledger-signing-save-failed',
    description: 'Desktop Ledger checkpoint retry without approval',
    builder: _buildLedgerSigningSaveFailed,
  ),
  FigmaCompareScenario(
    id: 'ledger-signing-cancelling',
    description: 'Desktop Ledger cancellation drains pending device work',
    builder: _buildLedgerSigningCancelling,
  ),
  FigmaCompareScenario(
    id: 'ledger-signing-memo-hash-update',
    description: 'Ledger signing: memo needs a newer Zcash app',
    builder: _buildLedgerSigningMemoHashUpdate,
  ),
  FigmaCompareScenario(
    id: 'ledger-signing-app-update',
    description: 'Ledger signing: transaction needs Zcash app 3.10.0',
    builder: _buildLedgerSigningAppUpdate,
  ),
  FigmaCompareScenario(
    id: 'ledger-signing-voting-processing',
    description: 'Ledger voting: processing panel without caller background',
    builder: _buildLedgerVotingProcessing,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-onboarding-import',
    description: 'Mobile import method selection',
    builder: buildMobileMethodSelectionCapture,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'ledger-onboarding-sidebar',
    description: 'Desktop Ledger import sidebar illustration',
    builder: _buildLedgerOnboardingSidebar,
  ),
  FigmaCompareScenario(
    id: 'gift-card-usage-checking',
    description: 'Inline Gift Card usage states',
    builder: buildGiftCardUsageCheckingCapture,
    desktop: true,
    mobile: false,
  ),
  FigmaCompareScenario(
    id: 'mobile-gift-card-usage-list',
    description: 'Inline Gift Card usage states',
    builder: buildMobileGiftCardUsageListCapture,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-gift-card-usage-checking',
    description: 'Inline Gift Card usage states',
    builder: buildMobileGiftCardUsageCheckingCapture,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'gift-card-usage-list',
    description: 'Gift Card sender usage preview',
    builder: buildGiftCardUsageListCapture,
    desktop: true,
    mobile: false,
  ),
  FigmaCompareScenario(
    id: 'gift-card-usage-share',
    description: 'Gift Card sender usage preview',
    builder: buildGiftCardUsageShareCapture,
    desktop: true,
    mobile: false,
  ),
  FigmaCompareScenario(
    id: 'gift-card-usage-activity',
    description: 'Gift Card sender usage preview',
    builder: buildGiftCardUsageActivityCapture,
    desktop: true,
    mobile: false,
  ),
  FigmaCompareScenario(
    id: 'mobile-gift-card-usage-ready',
    description: 'Gift Card sender usage preview',
    builder: buildGiftCardUsageReadyCapture,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-send-recipient-recents',
    description: 'Mobile recipient step with recents and contacts',
    builder: buildMobileSendRecipientRecentsUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-send-amount-contact',
    description: 'Mobile amount screen resolving a saved contact (4479:47503)',
    builder: buildMobileSendAmountContactUseCase,
    desktop: false,
    mobile: true,
    allowFocus: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-home-received-waiting',
    description: 'Mobile Home with a receipt that cannot be spent yet',
    builder: buildMobileHomeReceivedWaitingUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'desktop-home-received-waiting',
    description: 'Home with a receipt that cannot be spent yet',
    builder: buildDesktopHomeReceivedWaitingUseCase,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-send-amount-waiting',
    description: 'Desktop Send while received funds are confirming',
    builder: buildDesktopSendAmountWaitingUseCase,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'mobile-receipt-spendable-wait',
    description: 'Mobile receipt whose funds cannot be spent yet',
    builder: buildMobileReceiptSpendableWaitUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-send-status-send-again',
    description: 'Mobile send success saying when the account can send again',
    builder: buildMobileSendStatusSendAgainUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-send-amount-waiting',
    description: 'Mobile amount step while received funds are confirming',
    builder: buildMobileSendAmountWaitingUseCase,
    desktop: false,
    mobile: true,
    allowFocus: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-send-amount-waiting-long',
    description: 'Mobile amount step while a long amount is confirming',
    builder: buildMobileSendAmountWaitingLongUseCase,
    desktop: false,
    mobile: true,
    allowFocus: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-send-available-sheet',
    description: 'Sheet listing what can be sent now and what is waiting',
    builder: buildMobileSpendableWaitSheetUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-send-available-sheet-long',
    description: 'Sheet listing what is waiting while a long amount confirms',
    builder: buildMobileSpendableWaitSheetLongUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'send-spendable-wait-popover',
    description: 'Desktop popover listing what can be sent now',
    builder: buildSendSpendableWaitPopoverUseCase,
    renderShadows: true,
  ),
  FigmaCompareScenario(
    id: 'send-spendable-wait-popover-long',
    description: 'Desktop popover while a long amount is confirming',
    builder: buildSendSpendableWaitPopoverLongUseCase,
    renderShadows: true,
  ),
  FigmaCompareScenario(
    id: 'received-receipt-spendable-wait',
    description: 'Received receipt whose funds cannot be spent yet',
    builder: buildReceivedReceiptSpendableWaitUseCase,
  ),
  FigmaCompareScenario(
    id: 'mobile-send-amount-own-account',
    description: 'Mobile amount screen resolving a local account',
    builder: buildMobileSendAmountOwnAccountUseCase,
    desktop: false,
    mobile: true,
    allowFocus: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-gift-card-keystone-loading',
    description: 'Shared Keystone signing loading',
    builder: buildMobileKeystoneSigningLoadingUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-gift-card-keystone-ready',
    description: 'Shared Keystone signing ready',
    builder: buildMobileKeystoneSigningReadyUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-gift-card-keystone-scanner',
    description: 'Shared Keystone signing scanner',
    builder: buildMobileKeystoneSigningScannerUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'gift-card-claim-rejected',
    description: 'gift-card-claim-rejected',
    builder: buildClaimRejectedUseCase,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'gift-card-claim-busy',
    description: 'gift-card-claim-busy',
    builder: buildClaimBusyUseCase,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'gift-card-archived-outcome',
    description: 'gift-card-archived-outcome',
    builder: buildClaimArchivedUseCase,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'gift-card-outcome-list',
    description: 'gift-card-outcome-list',
    builder: buildClaimOutcomeListUseCase,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'gift-card-archive-closed',
    description: 'gift-card-archive-closed',
    builder: buildClaimArchiveClosedUseCase,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'gift-card-archive-open',
    description: 'gift-card-archive-open',
    builder: buildClaimArchiveOpenUseCase,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'gift-card-claimed-elsewhere',
    description: 'Gift Card claimed elsewhere outcome',
    builder: buildClaimedElsewhereUseCase,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'gift-card-already-received',
    description: 'Gift Card another account in this wallet already received',
    builder: buildClaimAlreadyReceivedUseCase,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'gift-card-received-by-removed-account',
    description: 'Gift Card a since-removed account already received',
    builder: buildClaimReceivedByRemovedAccountUseCase,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'gift-card-claim-failed',
    description: 'Gift Card failed claim outcome',
    builder: buildClaimFailedUseCase,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'gift-card-claim-checking',
    description: 'Gift Card uncertain claim outcome',
    builder: buildClaimCheckingUseCase,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-unlock-opt-in-face-id',
    description: 'Mobile unlock offering Face ID for the next unlock',
    builder: buildMobileUnlockFaceIdOptInUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-unlock-opt-in-touch-id',
    description: 'Mobile unlock offering Touch ID for the next unlock',
    builder: buildMobileUnlockTouchIdOptInUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-unlock-opt-in-fingerprint',
    description: 'Mobile unlock offering fingerprint for the next unlock',
    builder: buildMobileUnlockFingerprintOptInUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-unlock-face-id',
    description: 'Mobile unlock with face-id',
    builder: buildMobileUnlockFaceIdUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-biometrics-face-id',
    description: 'Mobile biometrics with face-id',
    builder: buildMobileFaceIdOptInUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-unlock-touch-id',
    description: 'Mobile unlock with touch-id',
    builder: buildMobileUnlockTouchIdUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-biometrics-touch-id',
    description: 'Mobile biometrics with touch-id',
    builder: buildMobileTouchIdOptInUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-unlock-fingerprint',
    description: 'Mobile unlock with fingerprint',
    builder: buildMobileUnlockFingerprintUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-biometrics-fingerprint',
    description: 'Mobile biometrics with fingerprint',
    builder: buildMobileFingerprintOptInUseCase,
    desktop: false,
    mobile: true,
  ),

  FigmaCompareScenario(
    id: 'voting-participation-unavailable',
    description: 'Desktop ballot with participation already used',
    builder: buildVotingUnavailableUseCase,
  ),
  FigmaCompareScenario(
    id: 'mobile-voting-participation-unavailable',
    description: 'Mobile ballot with participation already used',
    builder: buildVotingUnavailableUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'voting-retroactive-q3',
    description: 'Published Q3 2026 retroactive grants ballot',
    builder: buildRetroactiveVotingUseCase,
  ),
  FigmaCompareScenario(
    id: 'mobile-voting-retroactive-q3',
    description: 'Published Q3 2026 retroactive grants ballot on mobile',
    builder: buildRetroactiveVotingUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'voting-retroactive-q3-partial',
    description: 'Q3 2026 ballot with three unanswered questions',
    builder: buildRetroactiveVotingPartialUseCase,
  ),
  FigmaCompareScenario(
    id: 'voting-retroactive-q3-complete',
    description: 'Q3 2026 ballot with all questions answered',
    builder: buildRetroactiveVotingCompleteUseCase,
  ),
  FigmaCompareScenario(
    id: 'mobile-voting-retroactive-q3-partial',
    description: 'Mobile Q3 2026 ballot with three unanswered questions',
    builder: buildRetroactiveVotingPartialUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-voting-retroactive-q3-complete',
    description: 'Mobile Q3 2026 ballot with all questions answered',
    builder: buildRetroactiveVotingCompleteUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'voting-share-status',
    description: 'Desktop completed vote with shares still submitting',
    builder: buildDesktopVotingVotedUseCase,
    scrollToEnd: true,
  ),
  FigmaCompareScenario(
    id: 'donation-zec-empty',
    description: 'Desktop donation composer with an empty ZEC amount',
    builder: buildDonationZecEmptyUseCase,
  ),
  FigmaCompareScenario(
    id: 'mobile-donation-empty',
    description: 'Mobile donation empty amount',
    builder: buildMobileDonationEmptyUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-donation-amount',
    description: 'Mobile donation ZEC preset',
    builder: buildMobileDonationAmountUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-donation-usd',
    description: 'Mobile donation USD preset',
    builder: buildMobileDonationUsdUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-donation-insufficient',
    description: 'Mobile donation insufficient funds',
    builder: buildMobileDonationInsufficientUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-donation-review',
    description: 'Mobile donation review',
    builder: buildMobileDonationReviewUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-donation-sending',
    description: 'Mobile donation broadcast in progress',
    builder: buildMobileDonationSendingUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-donation-success',
    description: 'Mobile donation thank you',
    builder: buildMobileDonationSuccessUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-donation-pending',
    description: 'Mobile donation queued broadcast',
    builder: buildMobileDonationPendingUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-donation-failure',
    description: 'Mobile donation failed broadcast',
    builder: buildMobileDonationFailureUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-donation-review-large-text',
    description: 'Mobile donation review with 200 percent text',
    builder: buildMobileDonationReviewLargeTextUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-donation-success-large-text',
    description: 'Mobile donation thank you with 200 percent text',
    builder: buildMobileDonationSuccessLargeTextUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'donation-zec-selected',
    description: 'Desktop donation composer with 0.02 ZEC selected',
    builder: buildDonationZecSelectedUseCase,
  ),
  FigmaCompareScenario(
    id: 'donation-zec-middle-cursor',
    description: 'Desktop donation amount with a middle text cursor',
    builder: buildDonationZecMiddleCursorUseCase,
    allowFocus: true,
  ),
  FigmaCompareScenario(
    id: 'donation-usd-selected',
    description: 'Desktop donation composer with 15 USD selected',
    builder: buildDonationUsdSelectedUseCase,
  ),
  FigmaCompareScenario(
    id: 'donation-review',
    description: 'Desktop donation review',
    builder: buildDonationReviewUseCase,
  ),
  FigmaCompareScenario(
    id: 'send-review-address',
    description: 'Desktop send review with an address recipient',
    builder: buildSendReviewAddressUseCase,
  ),
  FigmaCompareScenario(
    id: 'send-status-in-progress',
    description: 'Desktop send status in progress',
    builder: buildSendStatusInProgressUseCase,
  ),
  FigmaCompareScenario(
    id: 'donation-status-in-progress',
    description: 'Desktop donation status in progress',
    builder: buildDonationStatusInProgressUseCase,
  ),
  FigmaCompareScenario(
    id: 'donation-success',
    description: 'Desktop donation thank-you screen',
    builder: buildDonationSuccessUseCase,
  ),
  FigmaCompareScenario(
    id: 'settings-secret-passphrase-reveal',
    description: 'Desktop secret passphrase recovery with BIP39 passphrase',
    builder: buildSettingsSecretPassphraseRevealUseCase,
  ),
  FigmaCompareScenario(
    id: 'mobile-home-backup-and-education',
    description: 'Home manual backup and Zcash education carousel',
    builder: buildMobileHomeBackupAndEducationUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-home-education-only',
    description: 'Home education after backup completes',
    builder: buildMobileHomeEducationOnlyUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-zcash-education-intro',
    description: 'Home Zcash introduction without setup progress',
    builder: buildMobileZcashEducationIntroUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-zcash-education-address-types',
    description: 'Home Zcash address types without setup progress',
    builder: buildMobileZcashEducationAddressTypesUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-zcash-education-things-to-know',
    description: 'Home Zcash final introduction page',
    builder: buildMobileZcashEducationThingsToKnowUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-backup-intro',
    description: 'Mobile Home backup warning and reminder',
    builder: buildMobileBackupIntroUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-backup-completion',
    description: 'Mobile backup reveal with completion action',
    builder: buildMobileBackupCompletionUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-home-backup-reminder',
    description: 'Mobile Home backup entry',
    builder: buildMobileHomeBackupReminderUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-settings-secret-passphrase-gate',
    description: 'Mobile recovery passcode confirmation',
    builder: buildMobileSettingsSecretPassphraseGateUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-settings-secret-passphrase-reveal',
    description: 'Mobile recovery with BIP39 passphrase and birthday',
    builder: buildMobileSettingsSecretPassphraseRevealUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-settings-secret-passphrase-gate-large-text',
    description: 'Mobile recovery confirmation at 200 percent text size',
    builder: buildMobileSettingsSecretPassphraseGateLargeTextUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-settings-secret-passphrase-reveal-large-text',
    description: 'Mobile recovery information at 200 percent text size',
    builder: buildMobileSettingsSecretPassphraseRevealLargeTextUseCase,
    scrollToEnd: true,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'settings-secret-passphrase-reveal-without-bip39',
    description: 'Desktop secret passphrase recovery without BIP39 section',
    builder: buildSettingsSecretPassphraseRevealWithoutBip39UseCase,
  ),
  FigmaCompareScenario(
    id: 'settings-viewing-key-choice',
    description: 'Choose incoming-only or full viewing access',
    builder: buildSettingsViewingKeyChoiceUseCase,
  ),
  FigmaCompareScenario(
    id: 'mobile-settings-viewing-key-choice',
    description: 'Choose incoming-only or full viewing access',
    builder: buildMobileSettingsViewingKeyChoiceUseCase,
    mobile: true,
    desktop: false,
  ),
  FigmaCompareScenario(
    id: 'settings-viewing-key-text',
    description: 'Desktop full viewing key text',
    builder: buildSettingsViewingKeyTextUseCase,
  ),
  FigmaCompareScenario(
    id: 'mobile-settings-viewing-key-text',
    description: 'Mobile full viewing key text',
    builder: buildMobileSettingsViewingKeyTextUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'settings-viewing-key-qr',
    description: 'viewing key qr display',
    builder: buildSettingsViewingKeyQrUseCase,
  ),
  FigmaCompareScenario(
    id: 'settings-viewing-key-incoming',
    description: 'viewing key incoming display',
    builder: buildSettingsIncomingViewingKeyUseCase,
  ),
  FigmaCompareScenario(
    id: 'settings-viewing-key-incoming-qr',
    description: 'viewing key incoming-qr display',
    builder: buildSettingsIncomingViewingKeyQrUseCase,
  ),
  FigmaCompareScenario(
    id: 'mobile-settings-viewing-key-qr',
    description: 'mobile-viewing key qr display',
    builder: buildMobileSettingsViewingKeyQrUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-settings-viewing-key-incoming',
    description: 'mobile-viewing key incoming display',
    builder: buildMobileSettingsIncomingViewingKeyUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-settings-viewing-key-incoming-qr',
    description: 'mobile-viewing key incoming-qr display',
    builder: buildMobileSettingsIncomingViewingKeyQrUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'settings-viewing-key-reveal',
    description: 'Desktop viewing key reveal with privacy guidance',
    builder: buildSettingsViewingKeyRevealUseCase,
  ),
  FigmaCompareScenario(
    id: 'mobile-settings-viewing-key-reveal',
    description: 'Mobile viewing key reveal with privacy guidance',
    builder: buildMobileSettingsViewingKeyRevealUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'import-secret-passphrase-empty',
    description: 'Desktop wallet import with empty mnemonic fields',
    builder: buildImportSecretPassphraseUseCase,
  ),
  FigmaCompareScenario(
    id: 'import-secret-passphrase-populated',
    description: 'Desktop wallet import with mnemonic and BIP39 passphrase',
    builder: buildImportSecretPassphrasePopulatedUseCase,
  ),
  FigmaCompareScenario(
    id: 'import-secret-passphrase-invalid-word',
    description: 'Desktop wallet import with an invalid mnemonic word',
    builder: buildImportSecretPassphraseInvalidWordUseCase,
  ),
  FigmaCompareScenario(
    id: 'import-secret-passphrase-modal',
    description: 'Desktop wallet import BIP39 passphrase modal',
    builder: buildImportSecretPassphraseModalUseCase,
  ),
  FigmaCompareScenario(
    id: 'app-carousel-preparation-card-1',
    description: 'Preparation information carousel with card 1 selected',
    builder: buildCarouselPreparationCardOneUseCase,
  ),
  FigmaCompareScenario(
    id: 'app-carousel-preparation-card-2',
    description: 'Preparation information carousel with card 2 selected',
    builder: buildCarouselPreparationCardTwoUseCase,
  ),
  FigmaCompareScenario(
    id: 'app-carousel-preparation-card-3',
    description: 'Preparation information carousel with card 3 selected',
    builder: buildCarouselPreparationCardThreeUseCase,
  ),
  FigmaCompareScenario(
    id: 'app-carousel-migration-card-1',
    description: 'Migration information carousel with card 1 selected',
    builder: buildCarouselMigrationCardOneUseCase,
  ),
  FigmaCompareScenario(
    id: 'app-carousel-migration-card-2',
    description: 'Migration information carousel with card 2 selected',
    builder: buildCarouselMigrationCardTwoUseCase,
  ),
  FigmaCompareScenario(
    id: 'app-carousel-migration-card-3',
    description: 'Migration information carousel with card 3 selected',
    builder: buildCarouselMigrationCardThreeUseCase,
  ),
  FigmaCompareScenario(
    id: 'pay-recipient',
    description: 'Pay recipient selection with recent contacts',
    builder: buildPayRecipientUseCase,
  ),
  FigmaCompareScenario(
    id: 'pay-amount-empty-focused',
    description: 'Desktop Pay amount with empty focused input',
    builder: buildPayAmountUseCase,
    allowFocus: true,
  ),
  FigmaCompareScenario(
    id: 'pay-amount-empty-unfocused',
    description: 'Desktop Pay amount with empty unfocused input',
    builder: buildPayAmountEmptyUnfocusedUseCase,
  ),
  FigmaCompareScenario(
    id: 'pay-amount-value-focused',
    description: 'Desktop Pay amount with a focused value',
    builder: buildPayAmountValueFocusedUseCase,
    allowFocus: true,
  ),
  FigmaCompareScenario(
    id: 'pay-amount-value-unfocused',
    description: 'Desktop Pay amount with an unfocused value',
    builder: buildPayAmountValueUnfocusedUseCase,
  ),
  FigmaCompareScenario(
    id: 'pay-recipient-new-address',
    description: 'Pay recipient with a valid newly typed address',
    builder: buildPayRecipientNewAddressUseCase,
  ),
  FigmaCompareScenario(
    id: 'mobile-pay-amount',
    description: 'Mobile Pay amount entry with a filled amount',
    builder: buildMobilePayAmountUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-ui-scale-review-pay',
    description: 'Pay amount at a 360 by 800 Android viewport for scale review',
    builder: buildMobilePayAmountScaleReviewUseCase,
    desktop: false,
    mobile: true,
    platform: TargetPlatform.android,
  ),
  FigmaCompareScenario(
    id: 'mobile-ui-scale-review-request',
    description: 'Request amount at a 360 by 800 viewport for scale review',
    builder: buildRequestMobileAmountScaleReviewUseCase,
    desktop: false,
    mobile: true,
    platform: TargetPlatform.android,
  ),
  FigmaCompareScenario(
    id: 'mobile-ui-scale-review-memo',
    description: 'Shared memo sheet with scrollable text for scale review',
    builder: buildRequestMobileMemoScaleReviewUseCase,
    desktop: false,
    mobile: true,
    platform: TargetPlatform.android,
  ),
  FigmaCompareScenario(
    id: 'mobile-pay-recipient',
    description: 'Mobile Pay recipient selection with recent contacts',
    builder: buildMobilePayRecipientUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'pay-in-progress',
    description: 'Pay activity in-progress state',
    builder: buildPayInProgressUseCase,
  ),
  FigmaCompareScenario(
    id: 'pay-completed',
    description: 'Pay activity completed state',
    builder: buildPayCompletedUseCase,
  ),
  FigmaCompareScenario(
    id: 'swap-review-default',
    description: 'Desktop swap review summary',
    builder: buildSwapReviewDefaultUseCase,
  ),
  FigmaCompareScenario(
    id: 'swap-rate-composer-zec-btc',
    description: 'Desktop Swap rate line selling ZEC for BTC',
    builder: buildSwapRateComposerZecToBtcUseCase,
  ),
  FigmaCompareScenario(
    id: 'swap-rate-composer-usdc-zec',
    description: 'Desktop Swap rate line buying ZEC with USDC',
    builder: buildSwapRateComposerUsdcToZecUseCase,
  ),
  FigmaCompareScenario(
    id: 'swap-rate-composer-pepe-zec',
    description: 'Desktop Swap rate line buying ZEC with PEPE',
    builder: buildSwapRateComposerPepeToZecUseCase,
  ),
  FigmaCompareScenario(
    id: 'swap-rate-composer-doge-zec',
    description: 'Desktop Swap rate line buying ZEC with DOGE',
    builder: buildSwapRateComposerDogeToZecUseCase,
  ),
  FigmaCompareScenario(
    id: 'activity-pay-rate-usdc',
    description: 'Incomplete-deposit Pay record rate row paying USDC',
    builder: buildPayActivityRateUsdcCapture,
  ),
  FigmaCompareScenario(
    id: 'activity-pay-rate-doge',
    description: 'Incomplete-deposit Pay record rate row paying DOGE',
    builder: buildPayActivityRateDogeCapture,
  ),
  FigmaCompareScenario(
    id: 'swap-status-completed',
    description: 'Desktop swap completed status',
    builder: buildSwapStatusCompletedUseCase,
  ),
  FigmaCompareScenario(
    id: 'mobile-pay-review',
    description: 'Mobile Pay review cards',
    builder: buildMobilePayReviewUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-review-info-headers',
    description: 'Mobile swap and Pay status review headers',
    builder: buildMobileReviewInfoHeadersCapture,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'activity-list-skeleton',
    description: 'Activity list skeleton, desktop',
    builder: activitySkeletonCapture,
    desktop: true,
    mobile: false,
  ),
  FigmaCompareScenario(
    id: 'activity-list-loaded',
    description: 'Activity list loaded, desktop',
    builder: activityLoadedCapture,
    desktop: true,
    mobile: false,
  ),
  FigmaCompareScenario(
    id: 'activity-list-append',
    description: 'Activity list append, desktop',
    builder: activityAppendCapture,
    desktop: true,
    mobile: false,
  ),
  FigmaCompareScenario(
    id: 'mobile-activity-list-skeleton',
    description: 'Activity list skeleton, mobile',
    builder: activitySkeletonCapture,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-activity-list-loaded',
    description: 'Activity list loaded, mobile',
    builder: activityLoadedCapture,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-activity-list-append',
    description: 'Activity list append, mobile',
    builder: activityAppendCapture,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'activity-gift-cards',
    description: 'Desktop Activity with Gift Card creation and redemption',
    builder: buildActivityPageUseCase,
  ),
  FigmaCompareScenario(
    id: 'activity-confidential-rows',
    description: 'Desktop Activity with confidential swap and pay rows',
    builder: buildConfidentialActivityPageUseCase,
  ),
  FigmaCompareScenario(
    id: 'activity-gift-card-created-detail',
    description: 'Desktop created Gift Card activity detail',
    builder: buildCreatedGiftCardActivityDetailUseCase,
  ),
  FigmaCompareScenario(
    id: 'activity-received-detail',
    description: 'Desktop received transaction receipt from a saved contact',
    builder: buildReceivedReceiptKnownSenderUseCase,
  ),
  FigmaCompareScenario(
    id: 'activity-received-detail-shielded',
    description: 'Desktop memo-less shielded received transaction receipt',
    builder: buildReceivedReceiptShieldedToShieldedUseCase,
  ),
  FigmaCompareScenario(
    id: 'activity-received-detail-in-progress',
    description: 'Desktop unconfirmed received transaction receipt',
    builder: buildReceivedReceiptInProgressUseCase,
  ),
  FigmaCompareScenario(
    id: 'activity-gift-card-redeemed-detail',
    description: 'Desktop redeemed Gift Card activity detail',
    builder: buildRedeemedGiftCardActivityDetailUseCase,
  ),
  FigmaCompareScenario(
    id: 'activity-gift-card-batch-detail',
    description: 'Desktop created Gift Card batch activity detail',
    builder: buildGiftCardBatchActivityDetailUseCase,
  ),
  FigmaCompareScenario(
    id: 'home-activity-eta',
    description: 'Home pending activity with estimate, unknown and longer wait',
    builder: buildHomeActivityEtaUseCase,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'activities-eta',
    description: 'Activity pending rows with estimate, unknown and longer wait',
    builder: buildActivitiesEtaUseCase,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'activity-zero-value',
    description: 'Desktop home activity with zero-value memo payments',
    builder: buildDesktopZeroValueActivityUseCase,
  ),
  FigmaCompareScenario(
    id: 'activity-zero-value-received-detail',
    description: 'Desktop receipt for a zero-value receive with its memo',
    builder: buildDesktopZeroValueReceiptUseCase,
  ),
  FigmaCompareScenario(
    id: 'activity-zero-value-sent-detail',
    description: 'Desktop receipt for a zero-value send with its memo',
    builder: buildDesktopZeroValueSendUseCase,
  ),
  FigmaCompareScenario(
    id: 'activity-transparent-received-public',
    description: 'Desktop transparent receive receipt, public queries',
    builder: _desktopTransparentReceivedPublic,
  ),
  FigmaCompareScenario(
    id: 'activity-transparent-received-private',
    description: 'Desktop transparent receive receipt, private queries',
    builder: _desktopTransparentReceivedPrivate,
  ),
  FigmaCompareScenario(
    id: 'activity-transparent-sent-public',
    description: 'Desktop transparent send receipt, public queries',
    builder: _desktopTransparentSentPublic,
  ),
  FigmaCompareScenario(
    id: 'activity-transparent-sent-private',
    description:
        'Desktop transparent send receipt, private queries, no recorded '
        'recipient',
    builder: _desktopTransparentSentPrivate,
  ),
  FigmaCompareScenario(
    id: 'activity-transparent-sent-private-recorded',
    description:
        'Desktop transparent send receipt, private queries, recorded '
        'recipient',
    builder: _desktopTransparentSentPrivateRecorded,
  ),
  FigmaCompareScenario(
    id: 'payment-link-empty',
    description: 'Desktop Gift Cards empty state',
    builder: buildPaymentLinkEmptyUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-help',
    description: 'Desktop Gift Cards help modal',
    builder: buildPaymentLinkHelpUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-create-empty',
    description: 'Desktop Gift Card amount step without an amount',
    builder: buildPaymentLinkCreateEmptyUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-create-focused',
    description: 'Desktop Gift Card amount step with focused input',
    builder: buildPaymentLinkCreateFocusedUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-create-amount',
    description: 'Desktop Gift Card amount step with ZEC value',
    builder: buildPaymentLinkCreateAmountUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-create-amount-editor',
    description: 'Desktop Gift Card focused amount editor with ZEC value',
    builder: buildPaymentLinkInteractiveFocusedUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-create-insufficient',
    description: 'Desktop Gift Card amount step with insufficient balance',
    builder: buildPaymentLinkCreateInsufficientUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-create-syncing',
    description: 'Desktop Gift Card amount step waiting for wallet sync',
    builder: buildPaymentLinkCreateSyncingUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-create-fiat-loading',
    description: 'Desktop Gift Card amount step while fiat price loads',
    builder: buildPaymentLinkCreateFiatLoadingUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-create-fiat',
    description: 'Desktop Gift Card amount step with fiat value',
    builder: buildPaymentLinkCreateFiatUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-message-empty',
    description: 'Desktop Gift Card empty optional-message step',
    builder: buildPaymentLinkMessageEmptyUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-message-filled',
    description: 'Desktop Gift Card filled optional-message step',
    builder: buildPaymentLinkMessageFilledUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-message-editing',
    description: 'Desktop Gift Card focused empty message editor',
    builder: buildPaymentLinkMessageEditingUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-message-too-large',
    description: 'Desktop Gift Card message exceeding its UTF-8 byte limit',
    builder: buildPaymentLinkMessageTooLargeUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-review',
    description: 'Desktop Gift Card review fixture',
    builder: buildPaymentLinkReviewUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-review-message',
    description: 'Desktop Gift Card review with its message revealed',
    builder: buildPaymentLinkReviewMessageUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-ready-waiting',
    description: 'Desktop Gift Card waiting for confirmations',
    builder: buildPaymentLinkReadyWaitingUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-ready',
    description: 'Desktop Gift Card ready state',
    builder: buildPaymentLinkReadyUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-batch-review',
    description: 'Desktop Gift Card 20-card batch review',
    builder: buildPaymentLinkBatchReviewUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-batch-amount',
    description: 'Desktop Gift Card bulk configuration and cost summary',
    builder: buildPaymentLinkBatchAmountUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-ledger-entry',
    description: 'Ledger Gift Cards entry with its four-card limit',
    builder: buildPaymentLinkLedgerEntryUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-ledger-batch',
    description: 'Ledger four-card configuration with the shared count stepper',
    builder: buildPaymentLinkLedgerBatchUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-ledger-batch-empty',
    description: 'Ledger batch before entering an amount',
    builder: buildPaymentLinkLedgerBatchEmptyUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-ledger-batch-preparing',
    description: 'Ledger batch while its fee is being calculated',
    builder: buildPaymentLinkLedgerBatchPreparingUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-ledger-batch-error',
    description: 'Ledger batch with a recoverable fee error',
    builder: buildPaymentLinkLedgerBatchErrorUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-batch-empty',
    description: 'Desktop Gift Card bulk configuration before amount entry',
    builder: buildPaymentLinkBatchEmptyUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-batch-calculating',
    description: 'Desktop Gift Card bulk quote in progress',
    builder: buildPaymentLinkBatchCalculatingUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-batch-minimum',
    description: 'Desktop Gift Card two-card configuration and thin deck',
    builder: buildPaymentLinkBatchMinimumUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-batch-maximum',
    description: 'Desktop Gift Card fifty-card configuration and full deck',
    builder: buildPaymentLinkBatchMaximumUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-batch-ready',
    description: 'Desktop Gift Card settled batch reveal',
    builder: buildPaymentLinkBatchReadyUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-batch-detail',
    description: 'Desktop Gift Card batch management',
    builder: buildPaymentLinkBatchDetailUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-batch-mixed',
    description: 'Desktop Gift Card group configuration with mixed designs',
    builder: buildPaymentLinkBatchMixedUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-batch-detail-mixed',
    description: 'Desktop Gift Card group with mixed designs',
    builder: buildPaymentLinkBatchDetailMixedUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-batch-export',
    description: 'Desktop Gift Card group CSV save confirmation',
    builder: buildPaymentLinkBatchExportUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-batch-pending',
    description: 'Desktop Gift Card batch with unconfirmed broadcast status',
    builder: buildPaymentLinkBatchPendingUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-motion-handoff',
    description: 'Desktop Gift Card motion handoff playground',
    builder: buildPaymentLinkMotionHandoffUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-cards-list',
    description: 'Desktop created Gift Cards list fixture',
    builder: buildPaymentLinkCardsListUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-cards-list-batch',
    description: 'Desktop created Gift Card batch row',
    builder: buildPaymentLinkCardsListBatchUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-share-qr',
    description: 'Desktop selected-artwork Gift Card QR export',
    builder: buildPaymentLinkShareQrUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-redeem-paste',
    description: 'Desktop Gift Card redeem paste state',
    builder: buildPaymentLinkRedeemPasteUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-redeem-long-sync-warning',
    description: 'Desktop Gift Card long-sync warning',
    builder: buildPaymentLinkRedeemLongSyncWarningUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-redeem-loading',
    description: 'Desktop Gift Card redeem loading state',
    builder: buildPaymentLinkRedeemLoadingUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-redeem-invalid',
    description: 'Desktop Gift Card redeem invalid-link state',
    builder: buildPaymentLinkRedeemInvalidUseCase,
  ),
  FigmaCompareScenario(
    id: 'gift-card-no-balance',
    description: 'Gift Card no-balance outcome',
    builder: buildClaimNoBalanceUseCase,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'payment-link-received-waiting',
    description: 'Desktop received Gift Card waiting for confirmations',
    builder: buildPaymentLinkReceivedWaitingUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-received',
    description: 'Desktop received Gift Card preview',
    builder: buildPaymentLinkReceivedUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-link-received-message',
    description: 'Desktop received Gift Card message preview',
    builder: buildPaymentLinkReceivedMessageUseCase,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-link-home-empty',
    description: 'Mobile Gift Cards empty state',
    builder: buildMobilePaymentLinkHomeEmptyUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-links-home-cards',
    description: 'Mobile Gift Card list with created and received cards',
    builder: buildMobilePaymentLinkHomeCardsUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-link-amount-empty',
    description: 'Mobile Gift Card amount step without an amount',
    builder: buildMobilePaymentLinkAmountEmptyUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-link-amount-filled',
    description: 'Mobile Gift Card amount step with a ZEC value',
    builder: buildMobilePaymentLinkAmountFilledUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-link-amount-focused',
    description: 'Mobile Gift Card focused amount editor without OS keyboard',
    builder: buildMobilePaymentLinkAmountFocusedUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-link-message-empty',
    description: 'Mobile Gift Card optional-message step without a message',
    builder: buildMobilePaymentLinkMessageEmptyUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-link-message-filled',
    description: 'Mobile Gift Card optional-message step with a message',
    builder: buildMobilePaymentLinkMessageFilledUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-link-message-focused',
    description: 'Mobile Gift Card focused empty message editor',
    builder: buildMobilePaymentLinkMessageFocusedUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-link-review',
    description: 'Mobile Gift Card fee review fixture',
    builder: buildMobilePaymentLinkReviewUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-link-review-wrapped-fee',
    description: 'Mobile Gift Card review with a wrapping fee label',
    builder: buildMobilePaymentLinkReviewWrappedFeeUseCase,
    scrollToEnd: true,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-link-review-large-text',
    description:
        'Mobile Gift Card review with enlarged text, scrolled to action',
    builder: buildMobilePaymentLinkReviewLargeTextUseCase,
    scrollToEnd: true,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-link-ready-celebrating',
    description: 'Mobile Gift Card deposited celebration state',
    builder: buildMobilePaymentLinkReadyCelebratingUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-link-ready-shareable',
    description: 'Mobile Gift Card shareable state',
    builder: buildMobilePaymentLinkReadyUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-link-redeem-paste',
    description: 'Mobile Gift Card redeem paste state',
    builder: buildMobilePaymentLinkRedeemPasteUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-link-scan-qr',
    description: 'Mobile Gift Card QR scanner',
    builder: buildMobilePaymentLinkScanUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-link-scan-invalid',
    description: 'Mobile Gift Card scanner rejects another QR type',
    builder: buildMobilePaymentLinkScanInvalidUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-link-scan-denied',
    description: 'Mobile Gift Card camera permission denied',
    builder: buildMobilePaymentLinkScanDeniedUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-link-redeem-long-sync-warning',
    description: 'Mobile Gift Card long-sync warning',
    builder: buildMobilePaymentLinkRedeemLongSyncWarningUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-link-redeem-loading',
    description: 'Mobile Gift Card redeem checking state',
    builder: buildMobilePaymentLinkRedeemLoadingUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-link-redeem-invalid',
    description: 'Mobile Gift Card invalid-link state',
    builder: buildMobilePaymentLinkRedeemInvalidUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-link-received-waiting',
    description: 'Mobile received Gift Card waiting for confirmations',
    builder: buildMobilePaymentLinkReceivedWaitingUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-link-received',
    description: 'Mobile received Gift Card claim state',
    builder: buildMobilePaymentLinkReceivedUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-link-claim-account',
    description: 'Mobile Gift Card receiving account confirmation',
    builder: buildMobilePaymentLinkClaimAccountUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-link-share-qr',
    description: 'Mobile Gift Card QR sharing sheet',
    builder: buildMobilePaymentLinkShareQrUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-link-qr-fullscreen',
    description: 'Mobile Gift Card full-screen QR viewer',
    builder: buildMobilePaymentLinkQrFullscreenUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-link-claim-many-accounts',
    description: 'Mobile Gift Card confirmation with a scrolling account list',
    builder: buildMobilePaymentLinkClaimManyAccountsUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'customise-account',
    description: 'Desktop account personalisation onboarding screen',
    builder: buildCustomiseAccountUseCase,
  ),
  FigmaCompareScenario(
    id: 'import-customise-account',
    description: 'Desktop imported-account personalisation screen',
    builder: buildImportCustomiseAccountUseCase,
  ),
  FigmaCompareScenario(
    id: 'settings-recovery',
    description: 'Private recovery setting at rest',
    builder: buildSettingsRecoveryUseCase,
  ),
  FigmaCompareScenario(
    id: 'settings-recovery-changing',
    description: 'Private recovery setting transition',
    builder: buildSettingsRecoveryChangingUseCase,
  ),
  FigmaCompareScenario(
    id: 'mobile-settings-recovery-changing',
    description: 'Mobile private recovery setting transition',
    builder: buildMobileSettingsRecoveryChangingUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'settings-hide-balance',
    description: 'Desktop hide balance on unlock preference enabled',
    builder: buildSettingsHideBalanceUseCase,
  ),
  FigmaCompareScenario(
    id: 'mobile-settings-hide-balance',
    description:
        'Mobile balance hiding preferences with hide on unlock enabled',
    builder: buildMobileSettingsHideBalanceUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'settings-main',
    description: 'Desktop settings with Tor privacy control',
    builder: buildSettingsMainUseCase,
  ),
  FigmaCompareScenario(
    id: 'mobile-settings-main',
    description: 'Mobile settings at the Account group',
    builder: buildMobileSettingsMainUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'settings-support-vizor',
    description: 'Desktop settings scrolled to Support Vizor',
    builder: buildSettingsSupportVizorUseCase,
  ),
  FigmaCompareScenario(
    id: 'settings-explorer',
    description: 'Desktop explorer settings with ZecBlock selected',
    builder: buildSettingsExplorerUseCase,
  ),
  FigmaCompareScenario(
    id: 'settings-explorer-custom',
    description: 'Desktop explorer settings with a custom URL template',
    builder: buildSettingsExplorerCustomUseCase,
  ),
  FigmaCompareScenario(
    id: 'settings-explorer-private',
    description: 'Desktop explorer settings with ZecBlock Private selected',
    builder: buildSettingsExplorerPrivateUseCase,
  ),
  FigmaCompareScenario(
    id: 'mobile-settings-explorer',
    description: 'Mobile settings scrolled to the Explorer row',
    builder: buildMobileSettingsExplorerUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-explorer',
    description: 'Mobile explorer settings with ZecBlock selected',
    builder: buildMobileExplorerUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-explorer-private',
    description: 'Mobile explorer settings with ZecBlock Private selected',
    builder: buildMobileExplorerPrivateUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-explorer-custom',
    description: 'Mobile explorer settings with a custom URL template',
    builder: buildMobileExplorerCustomUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-settings-footer',
    description: 'Mobile settings scrolled to the branded version footer',
    builder: buildMobileSettingsFooterUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'settings-tor-connecting',
    description: 'Desktop settings while Tor is connecting',
    builder: buildSettingsTorConnectingUseCase,
  ),
  FigmaCompareScenario(
    id: 'settings-tor-connected',
    description: 'Desktop settings with Tor connected',
    builder: buildSettingsTorConnectedUseCase,
  ),
  FigmaCompareScenario(
    id: 'settings-tor-switching-direct',
    description: 'Desktop settings while switching from Tor to direct',
    builder: buildSettingsTorSwitchingToDirectUseCase,
  ),
  FigmaCompareScenario(
    id: 'settings-tor-updates-unavailable',
    description: 'Desktop settings when Tor updates are unavailable',
    builder: buildSettingsTorUpdatesUnavailableUseCase,
  ),
  FigmaCompareScenario(
    id: 'settings-tor-failed',
    description: 'Desktop settings after Tor connection failure',
    builder: buildSettingsTorFailedUseCase,
  ),
  FigmaCompareScenario(
    id: 'welcome-large',
    description: 'Desktop first-wallet welcome screen',
    builder: buildWelcomeLargeUseCase,
  ),
  FigmaCompareScenario(
    id: 'welcome-network-settings',
    description:
        'Desktop first-wallet network settings with Tor and private queries',
    builder: buildWelcomeNetworkSettingsUseCase,
  ),
  FigmaCompareScenario(
    id: 'welcome-private-queries-enabled',
    description: 'Desktop onboarding with private queries enabled',
    builder: buildWelcomePrivateQueriesEnabledUseCase,
  ),
  FigmaCompareScenario(
    id: 'welcome-private-queries-changing',
    description: 'Desktop onboarding while private queries are being saved',
    builder: buildWelcomePrivateQueriesChangingUseCase,
  ),
  FigmaCompareScenario(
    id: 'welcome-network-settings-tor-connected',
    description: 'Desktop first-wallet network settings with Tor connected',
    builder: buildWelcomeNetworkSettingsTorConnectedUseCase,
  ),
  FigmaCompareScenario(
    id: 'swap-tor-blocked',
    description: 'Desktop swap when the provider blocks a Tor exit',
    builder: buildSwapPageTorBlockedUseCase,
  ),
  FigmaCompareScenario(
    id: 'swap-deposit-timeout',
    description: 'Desktop swap after the deposit window expires',
    builder: buildSwapDepositTimeoutUseCase,
  ),
  FigmaCompareScenario(
    id: 'swap-guidance-deposit-desktop',
    description: 'Desktop deposit token and network guidance',
    builder: buildSwapGuidanceDepositDesktopUseCase,
  ),
  FigmaCompareScenario(
    id: 'swap-guidance-slippage-desktop',
    description: 'Desktop Swap slippage modal at 0.5% with refund guidance',
    builder: buildSwapSlippageLowDesktopCapture,
  ),
  FigmaCompareScenario(
    id: 'swap-slippage-default-desktop',
    description: 'Desktop Swap slippage modal at the 2% default',
    builder: buildSwapSlippageDefaultDesktopCapture,
  ),
  FigmaCompareScenario(
    id: 'swap-slippage-invalid-desktop',
    description: 'Desktop custom slippage with an out-of-range error',
    builder: buildSwapSlippageModalInvalidUseCase,
  ),
  FigmaCompareScenario(
    id: 'pay-slippage-low-desktop',
    description: 'Desktop Pay slippage modal at 0.5% with refund guidance',
    builder: buildPaySlippageLowDesktopCapture,
  ),
  FigmaCompareScenario(
    id: 'pay-slippage-default-desktop',
    description: 'Desktop Pay slippage modal at the 2% default',
    builder: buildPaySlippageDefaultDesktopCapture,
  ),
  FigmaCompareScenario(
    id: 'swap-slippage-low-text-scale-2-desktop',
    description: 'Desktop low-slippage modal at 200% text scaling',
    builder: buildSwapSlippageLowDesktopTextScale2Capture,
  ),
  FigmaCompareScenario(
    id: 'swap-guidance-failed-desktop',
    description: 'Failed swap with no recorded refund',
    builder: buildSwapStatusFailedCaptureUseCase,
  ),
  FigmaCompareScenario(
    id: 'swap-guidance-refunded-desktop',
    description: 'Swap with a recorded refund amount and fee',
    builder: buildSwapStatusRefundedCaptureUseCase,
  ),
  FigmaCompareScenario(
    id: 'pay-guidance-failed-desktop',
    description: 'Failed Pay retains payment asset and recipient',
    builder: buildPayFailedCaptureUseCase,
  ),
  FigmaCompareScenario(
    id: 'pay-guidance-refunded-desktop',
    description: 'Refunded Pay shows recorded refund amount and fee',
    builder: buildPayRefundedCaptureUseCase,
  ),
  FigmaCompareScenario(
    id: 'swap-guidance-deposit-mobile',
    description: 'Mobile deposit token and network guidance',
    builder: buildSwapGuidanceDepositMobileUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'swap-slippage-low-mobile',
    description: 'Mobile Swap slippage sheet at 0.5% with refund guidance',
    builder: buildSwapSlippageLowMobileCapture,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'swap-slippage-default-mobile',
    description: 'Mobile Swap slippage sheet at the 2% default',
    builder: buildSwapSlippageDefaultMobileCapture,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'swap-slippage-low-text-scale-2-mobile',
    description: 'Mobile low-slippage sheet at 200% text scaling',
    builder: buildSwapSlippageLowMobileTextScale2Capture,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'pay-slippage-low-mobile',
    description: 'Mobile Pay slippage sheet at 0.5% with refund guidance',
    builder: buildPaySlippageLowMobileCapture,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'pay-slippage-default-mobile',
    description: 'Mobile Pay slippage sheet at the 2% default',
    builder: buildPaySlippageDefaultMobileCapture,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'pay-slippage-low-text-scale-2-mobile',
    description: 'Mobile Pay low-slippage sheet at 200% text scaling',
    builder: buildPaySlippageLowMobileTextScale2Capture,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-customise-account',
    description: 'Mobile imported-account personalisation screen',
    builder: buildMobileCustomiseAccountUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-home-voting-hidden',
    description: 'Home after no usable voting rights remain',
    builder: buildMobileHomeVotingHiddenUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-voting-previously-used-list',
    description: 'Voting list with previously used snapshot rights',
    builder: buildMobileVotingPreviouslyUsedListUseCase,
    desktop: false,
    mobile: true,
    renderShadows: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-voting-previously-used-detail',
    description: 'Unavailable voting detail with explicit retry',
    builder: buildMobileVotingPreviouslyUsedDetailUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-voting-previously-used-actions',
    description: 'Unavailable voting detail scrolled to disabled actions',
    builder: buildMobileVotingPreviouslyUsedDetailUseCase,
    desktop: false,
    mobile: true,
    scrollToEnd: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-home-default',
    description: 'Mobile home with deterministic balance and activity',
    builder: buildMobileHomeDefaultUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-home-checking',
    description: 'Mobile home with additional sync work at 75% checking',
    builder: buildMobileHomeCheckingUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-home-tor-connecting',
    description: 'Mobile home while the Tor route is still connecting',
    builder: buildMobileHomeTorConnectingUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-home-tor-failed',
    description: 'Mobile home after the Tor bootstrap failed',
    builder: buildMobileHomeTorFailedUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-voting-polls',
    description: 'Mobile coinholder voting poll list with mock rounds',
    builder: buildMobileVotingPollsUseCase,
    desktop: false,
    mobile: true,
    renderShadows: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-voting-polls-eligibility',
    description: 'Mobile voting list: ineligible, active, voted, closed',
    builder: buildMobileVotingPollsEligibilityUseCase,
    desktop: false,
    mobile: true,
    renderShadows: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-voting-config-default',
    description: 'Mobile voting config matching Figma 8048:71604',
    builder: buildMobileVotingConfigDefaultUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-voting-config',
    description: 'Mobile voting config source modal',
    builder: buildMobileVotingConfigUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-voting-source',
    description: 'Mobile voting Source sheet under Vote config',
    builder: buildMobileVotingSourceUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-voting-custom-source',
    description: 'Mobile voting custom source sheet editing a saved source',
    builder: buildMobileVotingCustomSourceUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-voting-voted',
    description: 'Mobile completed vote detail with shares still submitting',
    builder: buildMobileVotingVotedUseCase,
    desktop: false,
    mobile: true,
    scrollToEnd: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-voting-voted-complete',
    description: 'Mobile completed vote detail with every share submitted',
    builder: buildMobileVotingVotedCompleteUseCase,
    desktop: false,
    mobile: true,
    scrollToEnd: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-voting-proposal-default',
    description: 'Mobile coinholder voting proposal with no selected choice',
    builder: buildMobileVotingProposalDefaultUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-voting-ineligible-modal',
    description: 'Mobile voting eligibility dialog matching Figma 8048:71300',
    builder: buildMobileVotingIneligibleModalUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-voting-eligible',
    description:
        'Mobile eligible voting detail with round timing and voting power',
    builder: buildMobileVotingEligibleUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-voting-privacy-trim',
    description: 'Mobile voting detail with the excluded voting power notice',
    builder: buildMobileVotingPrivacyTrimUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-voting-eligibility-error',
    description: 'Mobile voting detail with an eligibility lookup error',
    builder: buildMobileVotingEligibilityErrorUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-voting-ineligible',
    description: 'Mobile ineligible voting detail matching Figma 8048:35024',
    builder: buildMobileVotingIneligibleUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-voting-proposal-selected',
    description: 'Mobile coinholder voting proposal with a selected choice',
    builder: buildMobileVotingProposalSelectedUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-voting-results-full',
    description:
        'Mobile voting results with round summary and full option states',
    builder: buildMobileVotingResultsFullUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-voting-results-winner',
    description: 'Mobile voting results with the selected winning option',
    builder: buildMobileVotingResultsWinnerUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-voting-results',
    description: 'Mobile coinholder voting proposal result card',
    builder: buildMobileVotingResultsUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-voting-submission-delegating',
    description: 'Mobile voting submission with delegation at 25 percent',
    builder: buildMobileVotingSubmissionDelegatingUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-voting-submission-casting',
    description: 'Mobile voting submission while casting votes',
    builder: buildMobileVotingSubmissionCastingUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-voting-submission-casting-compact',
    description: 'Compact mobile voting submission while casting votes',
    builder: buildMobileVotingSubmissionCastingCompactUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-voting-submission-finalizing',
    description: 'Mobile voting submission while finalizing',
    builder: buildMobileVotingSubmissionFinalizingUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-voting-submitted',
    description: 'Mobile completed voting submission',
    builder: buildMobileVotingSubmittedUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'desktop-voting-keystone-request',
    description: 'Desktop coinholder voting Keystone request QR',
    builder: buildDesktopVotingKeystoneRequestUseCase,
  ),
  FigmaCompareScenario(
    id: 'desktop-voting-review',
    description: 'Desktop voting review before Keystone approval',
    builder: buildDesktopVotingReviewUseCase,
  ),
  FigmaCompareScenario(
    id: 'desktop-voting-ballot',
    description: 'Desktop ballot preceding review and Keystone approval',
    builder: buildDesktopVotingBallotUseCase,
  ),
  FigmaCompareScenario(
    id: 'desktop-voting-keystone-enlarged',
    description: 'Desktop voting enlarged Keystone QR',
    builder: buildDesktopVotingKeystoneRequestUseCase,
    allowFocus: true,
    allowPointer: true,
  ),
  FigmaCompareScenario(
    id: 'desktop-voting-keystone-scan',
    description: 'Desktop voting signed-response scan with a mock camera',
    builder: buildDesktopVotingKeystoneScanUseCase,
  ),
  FigmaCompareScenario(
    id: 'desktop-voting-keystone-progress',
    description: 'Desktop voting proof progress after Keystone approval',
    builder: buildDesktopVotingKeystoneProgressUseCase,
  ),
  FigmaCompareScenario(
    id: 'mobile-voting-keystone-request',
    description: 'Mobile voting Keystone request QR step',
    builder: buildMobileVotingKeystoneRequestUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-voting-keystone-scanner',
    description: 'Mobile voting Keystone signed-result scanner step',
    builder: buildMobileVotingKeystoneScannerUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-activity-default',
    description: 'Mobile Activity screen with deterministic transactions',
    builder: buildMobileActivityDefaultUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-activity-zero-value',
    description: 'Mobile Activity with zero-value memo payments',
    builder: buildMobileZeroValueActivityUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-activity-transparent-received-public',
    description: 'Mobile transparent receive receipt, public queries',
    builder: _mobileTransparentReceivedPublic,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-activity-transparent-received-private',
    description: 'Mobile transparent receive receipt, private queries',
    builder: _mobileTransparentReceivedPrivate,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-activity-transparent-sent-public',
    description: 'Mobile transparent send receipt, public queries',
    builder: _mobileTransparentSentPublic,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-activity-transparent-sent-private',
    description:
        'Mobile transparent send receipt, private queries, no recorded '
        'recipient',
    builder: _mobileTransparentSentPrivate,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-activity-transparent-sent-private-recorded',
    description:
        'Mobile transparent send receipt, private queries, recorded recipient',
    builder: _mobileTransparentSentPrivateRecorded,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-activity-zero-value-received-detail',
    description: 'Mobile receipt for a zero-value receive with its memo',
    builder: buildMobileZeroValueReceiptUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-activity-zero-value-sent-detail',
    description: 'Mobile receipt for a zero-value send with its memo',
    builder: buildMobileZeroValueSendUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-home-importing',
    description: 'Mobile home while the initial wallet import is syncing',
    builder: buildMobileHomeImportingResponsiveUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-home-no-balance',
    description: 'Mobile home with no balance or activity',
    builder: buildMobileHomeNoBalanceUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-home-ironwood-migration-required',
    description:
        'Mobile home balance card in Ironwood migration-required state',
    builder: buildMobileHomeIronwoodMigrationRequiredUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-home-ironwood-migration-in-progress',
    description: 'Mobile home while an Ironwood migration is running',
    builder: buildMobileHomeIronwoodMigrationInProgressUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-home-ironwood-announcement',
    description: 'Mobile Ironwood migration announcement sheet',
    builder: buildMobileHomeIronwoodAnnouncementUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-home-nu7-announcement',
    description: 'Mobile NU7 announcement sheet',
    builder: buildMobileHomeNu7AnnouncementUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'desktop-home-nu7-announcement',
    description: 'Desktop NU7 announcement modal',
    builder: buildDesktopHomeNu7AnnouncementUseCase,
  ),
  FigmaCompareScenario(
    id: 'ironwood-migration-announcement-modal',
    description: 'Ironwood migration announcement modal',
    builder: buildIronwoodMigrationAnnouncementModalUseCase,
  ),
  FigmaCompareScenario(
    id: 'ironwood-migration-privacy-lock',
    description: 'Desktop virtual unlock shown during Ironwood migration',
    builder: buildIronwoodMigrationPrivacyLockUseCase,
  ),
  FigmaCompareScenario(
    id: 'desktop-home-ironwood-migration-required',
    description:
        'Desktop home balance card in Ironwood migration-required state',
    builder: buildDesktopHomeIronwoodMigrationRequiredUseCase,
  ),
  FigmaCompareScenario(
    id: 'desktop-home-ironwood-migration-in-progress',
    description:
        'Desktop home showing spendable Ironwood balance during migration',
    builder: buildDesktopHomeIronwoodMigrationInProgressUseCase,
  ),
  FigmaCompareScenario(
    id: 'desktop-home-ironwood-upgrade-stopped',
    description: 'Desktop home CTA for an upgrade-stopped migration',
    builder: buildDesktopHomeIronwoodMigrationUpgradeStoppedUseCase,
  ),
  FigmaCompareScenario(
    id: 'desktop-home-sidebar-compact-balances',
    description: 'Desktop home sidebar with compact K balance labels',
    builder: buildDesktopHomeSidebarCompactBalancesUseCase,
  ),
  FigmaCompareScenario(
    id: 'desktop-home-sidebar-sync-network-error',
    description: 'Desktop home sidebar with a network sync failure',
    builder: buildDesktopHomeSidebarSyncNetworkErrorUseCase,
  ),
  FigmaCompareScenario(
    id: 'desktop-home-checking',
    description: 'Desktop home with additional sync work at 75% checking',
    builder: buildDesktopHomeCheckingUseCase,
    platform: TargetPlatform.macOS,
  ),
  FigmaCompareScenario(
    id: 'desktop-home-tor-connecting',
    description: 'Desktop home while the Tor route is still connecting',
    builder: buildDesktopHomeTorConnectingUseCase,
  ),
  FigmaCompareScenario(
    id: 'desktop-home-tor-failed',
    description: 'Desktop home after the Tor bootstrap failed',
    builder: buildDesktopHomeTorFailedUseCase,
  ),
  FigmaCompareScenario(
    id: 'ironwood-migration-intro',
    description: 'Ironwood migration intro screen',
    builder: buildIronwoodMigrationIntroUseCase,
  ),
  FigmaCompareScenario(
    id: 'ironwood-migration-how-it-works',
    description: 'Ironwood migration explanation screen',
    builder: buildIronwoodMigrationHowItWorksUseCase,
  ),
  FigmaCompareScenario(
    id: 'ironwood-migration-what-to-expect',
    description: 'Ironwood migration expectations screen',
    builder: buildIronwoodMigrationWhatToExpectUseCase,
  ),
  FigmaCompareScenario(
    id: 'ironwood-migration-options',
    description: 'Ironwood migration option selection screen',
    builder: buildIronwoodMigrationOptionsUseCase,
  ),
  FigmaCompareScenario(
    id: 'ironwood-migration-private-review',
    description: 'Ironwood private migration review screen',
    builder: buildIronwoodMigrationPrivateReviewUseCase,
  ),
  FigmaCompareScenario(
    id: 'ironwood-migration-immediate-review',
    description: 'Ironwood immediate migration review screen',
    builder: buildIronwoodMigrationImmediateReviewUseCase,
  ),
  FigmaCompareScenario(
    id: 'ironwood-migration-immediate-keystone-request',
    description: 'Immediate migration Keystone request modal',
    builder: buildIronwoodMigrationImmediateKeystoneRequestUseCase,
  ),
  FigmaCompareScenario(
    id: 'ironwood-migration-immediate-keystone-scanner',
    description: 'Immediate migration Keystone signature scanner',
    builder: buildIronwoodMigrationImmediateKeystoneScannerUseCase,
  ),
  FigmaCompareScenario(
    id: 'ironwood-migration-private-keystone-request',
    description: 'Private migration Keystone request QR',
    builder: buildIronwoodMigrationPrivateKeystoneRequestUseCase,
  ),
  FigmaCompareScenario(
    id: 'ironwood-migration-analyzing',
    description: 'Ironwood migration balance analysis loader',
    builder: buildIronwoodMigrationAnalyzingUseCase,
  ),
  FigmaCompareScenario(
    id: 'ironwood-migration-shuffle-review',
    description: 'Ironwood private migration shuffled review screen',
    builder: buildIronwoodMigrationShuffleReviewUseCase,
  ),
  FigmaCompareScenario(
    id: 'ironwood-migration-private-status-waiting',
    description: 'Ironwood private migration waiting status screen',
    builder: buildIronwoodMigrationPrivateStatusWaitingUseCase,
  ),
  FigmaCompareScenario(
    id: 'ironwood-migration-private-status-migrating',
    description: 'Ironwood private migration transfer status screen',
    builder: buildIronwoodMigrationPrivateStatusMigratingUseCase,
  ),
  FigmaCompareScenario(
    id: 'ironwood-migration-private-status-needs-input',
    description: 'Ironwood Keystone migration status requiring a signature',
    builder: buildIronwoodMigrationPrivateStatusNeedsInputUseCase,
  ),
  FigmaCompareScenario(
    id: 'ironwood-migration-post-prepare-waiting',
    description: 'Ironwood migration waiting for the next signing window',
    builder: buildIronwoodMigrationPostPrepareWaitingUseCase,
  ),
  FigmaCompareScenario(
    id: 'ironwood-migration-post-prepare-signing',
    description: 'Ironwood Keystone migration batch ready to sign',
    builder: buildIronwoodMigrationPostPrepareSigningUseCase,
  ),
  FigmaCompareScenario(
    id: 'ironwood-migration-post-prepare-progressed',
    description: 'Ironwood migration after the first batch is available',
    builder: buildIronwoodMigrationPostPrepareProgressedUseCase,
  ),
  FigmaCompareScenario(
    id: 'ironwood-migration-post-prepare-active',
    description: 'Ironwood migration with a later batch in progress',
    builder: buildIronwoodMigrationPostPrepareActiveUseCase,
  ),
  FigmaCompareScenario(
    id: 'ironwood-migration-schedule',
    description: 'Ironwood migration schedule',
    builder: buildIronwoodMigrationScheduleUseCase,
  ),
  FigmaCompareScenario(
    id: 'ironwood-migration-preparation-schedule',
    description: 'Ironwood migration preparation schedule',
    builder: buildIronwoodMigrationPreparationScheduleUseCase,
  ),
  FigmaCompareScenario(
    id: 'ironwood-migration-manage-schedule',
    description: 'Ironwood migration schedule management choices',
    builder: buildIronwoodMigrationManageScheduleUseCase,
  ),
  FigmaCompareScenario(
    id: 'ironwood-migration-immediate-confirmation',
    description: 'Ironwood immediate migration final confirmation',
    builder: buildIronwoodMigrationImmediateConfirmationUseCase,
  ),
  FigmaCompareScenario(
    id: 'ironwood-migration-stop-confirmation',
    description: 'Ironwood migration cancellation final confirmation',
    builder: buildIronwoodMigrationStopConfirmationUseCase,
  ),
  FigmaCompareScenario(
    id: 'ironwood-migration-upgrade-stopped',
    description: 'Desktop migration stopped by the network upgrade',
    builder: buildIronwoodMigrationUpgradeStoppedUseCase,
  ),
  FigmaCompareScenario(
    id: 'ironwood-migration-complete',
    description: 'Ironwood migration completion',
    builder: buildIronwoodMigrationCompleteUseCase,
  ),
  FigmaCompareScenario(
    id: 'mobile-ironwood-migration-intro',
    description: 'Mobile About Ironwood migration screen',
    builder: buildMobileIronwoodMigrationIntroUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-ironwood-migration-how-it-works',
    description: 'Mobile Ironwood migration steps screen',
    builder: buildMobileIronwoodMigrationHowItWorksUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-ironwood-migration-options',
    description: 'Mobile Ironwood migration type screen',
    builder: buildMobileIronwoodMigrationOptionsUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-ironwood-migration-android-options',
    description: 'Android Ironwood migration type screen',
    builder: buildMobileIronwoodMigrationAndroidOptionsUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-ironwood-migration-fast-review',
    description: 'Mobile immediate Ironwood migration review screen',
    builder: buildMobileIronwoodMigrationFastReviewUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-ironwood-migration-notifications',
    description: 'Mobile private migration notification opt-in screen',
    builder: buildMobileIronwoodMigrationNotificationsPromptUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-ironwood-migration-notifications-confirmation',
    description: 'Mobile notification opt-out confirmation modal',
    builder: buildMobileIronwoodMigrationNotificationsConfirmationUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-ironwood-migration-start-loading',
    description: 'Mobile private migration start loading screen',
    builder: buildMobileIronwoodMigrationStartLoadingUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-ironwood-migration-start-keystone-ready',
    description: 'Mobile private migration ready for Keystone signing',
    builder: buildMobileIronwoodMigrationStartKeystoneReadyUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-ironwood-migration-preparation-active',
    description: 'Mobile private migration preparation in progress',
    builder: buildMobileIronwoodMigrationPreparationActiveUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-ironwood-migration-preparation-paused',
    description: 'Mobile private migration preparation continuation',
    builder: buildMobileIronwoodMigrationPreparationPausedUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-ironwood-migration-preparation-paused-keystone',
    description: 'Mobile Keystone migration preparation continuation',
    builder: buildMobileIronwoodMigrationPreparationPausedKeystoneUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-ironwood-migration-preparation-syncing',
    description:
        'Mobile foreground sync reconstructed from the preparation surface',
    builder: buildMobileIronwoodMigrationPreparationSyncingUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-ironwood-migration-syncing',
    description: 'Mobile migration foreground sync state',
    builder: buildMobileIronwoodMigrationSyncingUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-ironwood-migration-preparation-complete',
    description: 'Mobile migration preparation complete modal',
    builder: buildMobileIronwoodMigrationPreparationCompleteCaptureUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-ironwood-migration-waiting-notifications-on',
    description: 'Mobile migration waiting with notifications enabled',
    builder: buildMobileIronwoodMigrationWaitingNotificationsOnUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-ironwood-migration-waiting-notifications-off',
    description: 'Mobile migration waiting with notifications disabled',
    builder: buildMobileIronwoodMigrationWaitingNotificationsOffUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-ironwood-migration-needs-input',
    description: 'Mobile migration batch ready for signature',
    builder: buildMobileIronwoodMigrationNeedsInputUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-ironwood-migration-schedule',
    description: 'Mobile Ironwood migration schedule',
    builder: buildMobileIronwoodMigrationScheduleUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-ironwood-migration-schedule-pending',
    description:
        'Mobile Ironwood migration schedule with parts Rust has not assigned '
        'a height to yet',
    builder: buildMobileIronwoodMigrationSchedulePendingUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-ironwood-migration-preparation-schedule',
    description: 'Mobile Ironwood preparation transaction schedule',
    builder: buildMobileIronwoodMigrationPreparationScheduleUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-ironwood-migration-keystone-sign-all',
    description: 'Mobile Keystone migration signing all child transactions',
    builder: buildMobileIronwoodMigrationKeystoneSignAllUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-ironwood-migration-broadcasting',
    description: 'Mobile migration batch broadcasting',
    builder: buildMobileIronwoodMigrationBroadcastingUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-ironwood-migration-complete',
    description: 'Mobile migration completion screen',
    builder: buildMobileIronwoodMigrationCompleteUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-home-ironwood-migration-attention',
    description: 'Mobile home migration signature attention card',
    builder: buildMobileIronwoodMigrationHomeAttentionUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-ironwood-migration-upgrade-stopped',
    description: 'Mobile migration stopped by the network upgrade',
    builder: buildMobileIronwoodMigrationUpgradeStoppedUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-home-ironwood-upgrade-stopped',
    description: 'Mobile home banner for an upgrade-stopped migration',
    builder: buildMobileIronwoodMigrationHomeUpgradeStoppedUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-home-ironwood-upgrade-stopped-modal',
    description: 'Mobile home sheet for an upgrade-stopped migration',
    builder: buildMobileIronwoodMigrationHomeUpgradeStoppedModalUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-home-ironwood-migration-attention-modal',
    description: 'Mobile home migration signature attention modal',
    builder: buildMobileIronwoodMigrationHomeAttentionModalUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-ironwood-migration-keystone-scan-help',
    description: 'Mobile Keystone QR scan help modal',
    builder: buildMobileIronwoodMigrationKeystoneHelpUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-ironwood-migration-keystone-loading',
    description: 'Mobile Ironwood Keystone request loading screen',
    builder: buildMobileIronwoodMigrationKeystoneLoadingUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-ironwood-migration-keystone-ready',
    description: 'Mobile Ironwood Keystone request QR screen',
    builder: buildMobileIronwoodMigrationKeystoneReadyUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-ironwood-migration-keystone-scanner',
    description: 'Mobile Ironwood Keystone signature scanner screen',
    builder: buildMobileIronwoodMigrationKeystoneScannerUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'zip321-desktop-send-prefill',
    description: 'Desktop /send opened from a ZIP-321 payment link',
    builder: buildZip321DesktopSendPrefillUseCase,
  ),
  FigmaCompareScenario(
    id: 'zip321-desktop-send-prefill-no-memo',
    description: 'Desktop /send from a ZIP-321 link without a memo',
    builder: buildZip321DesktopSendPrefillNoMemoUseCase,
  ),
  FigmaCompareScenario(
    id: 'zip321-mobile-send-amount-step',
    description: 'Mobile /send jumped to the amount step from a payment link',
    builder: buildZip321MobileSendAmountStepUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'zip321-mobile-send-recipient-fallback',
    description: 'Mobile /send bounced back to the recipient step',
    builder: buildZip321MobileSendRecipientFallbackUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'send-review-payment-request-contact',
    description:
        'Desktop review of a payment request paying a saved contact, with '
        'the link label on its own row',
    builder: buildSendReviewPaymentRequestContactUseCase,
  ),
  FigmaCompareScenario(
    id: 'send-review-payment-request-address',
    description:
        'Desktop review of a payment request paying a raw address, with the '
        'link label on its own row',
    builder: buildSendReviewPaymentRequestAddressUseCase,
  ),
  FigmaCompareScenario(
    id: 'mobile-send-review-payment-request',
    description: 'Mobile review of a payment request with the link label row',
    builder: buildZip321MobileSendReviewRequestUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'payment-request-scanned',
    description: 'Desktop payment request replaced by the original QR',
    builder: buildPaymentRequestScannedUseCase,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-request-scanned',
    description: 'Mobile payment request replaced by the original QR',
    builder: buildMobilePaymentRequestScannedUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'payment-request-scanned-matches-link',
    description: 'Desktop original QR that matches the link',
    builder: buildPaymentRequestScannedMatchesLinkUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-request-scanned-link-differs',
    description: 'Desktop original QR whose link had a different address',
    builder: buildPaymentRequestScannedDiffersFromLinkUseCase,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-request-scanned-matches-link',
    description: 'Mobile original QR that matches the link',
    builder: buildMobilePaymentRequestScannedMatchesLinkUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-request-scanned-link-differs',
    description: 'Mobile original QR whose link had a different address',
    builder: buildMobilePaymentRequestScannedDiffersFromLinkUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'payment-request-link-details',
    description:
        'Parsed external payment request before the final payment review',
    builder: buildPaymentRequestLinkDetailsUseCase,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-request-link-details',
    description:
        'Parsed external payment request before the final payment review',
    builder: buildMobilePaymentRequestLinkDetailsUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'payment-request-review',
    description:
        'Final desktop payment review after the parsed details or a QR scan',
    builder: buildPaymentRequestReviewUseCase,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-request-review',
    description:
        'Final mobile payment review after the parsed details or a QR scan',
    builder: buildMobilePaymentRequestReviewUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'payment-request-full',
    description: 'Desktop external-request introduction with a compact summary',
    builder: buildPaymentRequestFullUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-request-pasted',
    description: 'Desktop introduction for a link pasted into Send',
    builder: buildPaymentRequestPastedUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-request-minimal',
    description: 'Desktop payment request card with amount and address only',
    builder: buildPaymentRequestMinimalUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-request-long-values',
    description:
        'Desktop payment request card with 80-char label and 512-byte message',
    builder: buildPaymentRequestLongValuesUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-request-long-values-expanded',
    description: 'Desktop payment request card with the long message expanded',
    builder: buildPaymentRequestLongValuesExpandedUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-request-address-expanded',
    description: 'Desktop payment request card with the full address open',
    builder: buildPaymentRequestAddressExpandedUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-request-checking',
    description: 'Desktop payment request card while checks are running',
    builder: buildPaymentRequestCheckingUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-request-error',
    description: 'Desktop payment request card with an invalid address',
    builder: buildPaymentRequestInvalidAddressUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-request-insufficient',
    description: 'Desktop payment request card with not enough ZEC',
    builder: buildPaymentRequestInsufficientUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-request-syncing',
    description: 'Desktop payment request card while the wallet is syncing',
    builder: buildPaymentRequestSyncingUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-request-sync-stalled',
    description:
        'Desktop payment request card once the sync re-check budget is spent',
    builder: buildPaymentRequestSyncStalledUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-request-failed',
    description: 'Desktop payment request with a retryable check failure',
    builder: buildPaymentRequestFailedUseCase,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-request-failed',
    description: 'Mobile payment request with a retryable check failure',
    builder: buildMobilePaymentRequestFailedUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'payment-request-replaced',
    description: 'Desktop payment request card with the replaced-link notice',
    builder: buildPaymentRequestReplacedUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-request-transparent',
    description: 'Desktop payment request card paying a transparent address',
    builder: buildPaymentRequestTransparentUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-request-contact',
    description: 'Desktop payment request card paying a saved contact',
    builder: buildPaymentRequestContactUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-request-own-account',
    description: "Desktop payment request card paying the user's own account",
    builder: buildPaymentRequestOwnAccountUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-request-own-account-expanded',
    description: 'Desktop payment request card, own account, address open',
    builder: buildPaymentRequestOwnAccountExpandedUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-request-note-only',
    description: 'Desktop payment request card with a note and no message',
    builder: buildPaymentRequestNoteOnlyUseCase,
  ),
  FigmaCompareScenario(
    id: 'payment-request-no-amount',
    description: 'Desktop payment request card for a link with no amount',
    builder: buildPaymentRequestNoAmountUseCase,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-request-full',
    description: 'Mobile external-request introduction with a compact summary',
    builder: buildMobilePaymentRequestFullUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-request-pasted',
    description: 'Mobile introduction for a link pasted into Send',
    builder: buildMobilePaymentRequestPastedUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-request-minimal',
    description: 'Mobile payment request sheet with amount and address only',
    builder: buildMobilePaymentRequestMinimalUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-request-long-values',
    description:
        'Mobile payment request sheet with 80-char label and 512-byte message',
    builder: buildMobilePaymentRequestLongValuesUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-request-long-values-expanded',
    description: 'Mobile payment request sheet with the long message expanded',
    builder: buildMobilePaymentRequestLongValuesExpandedUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-request-address-expanded',
    description: 'Mobile payment request sheet with the full address open',
    builder: buildMobilePaymentRequestAddressExpandedUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-request-checking',
    description: 'Mobile payment request sheet while checks are running',
    builder: buildMobilePaymentRequestCheckingUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-request-error',
    description: 'Mobile payment request sheet with an invalid address',
    builder: buildMobilePaymentRequestInvalidAddressUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-request-insufficient',
    description: 'Mobile payment request sheet with not enough ZEC',
    builder: buildMobilePaymentRequestInsufficientUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-request-syncing',
    description: 'Mobile payment request sheet while the wallet is syncing',
    builder: buildMobilePaymentRequestSyncingUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-request-replaced',
    description: 'Mobile payment request sheet with the replaced-link notice',
    builder: buildMobilePaymentRequestReplacedUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-request-transparent',
    description: 'Mobile payment request sheet paying a transparent address',
    builder: buildMobilePaymentRequestTransparentUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-request-contact',
    description: 'Mobile payment request sheet paying a saved contact',
    builder: buildMobilePaymentRequestContactUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-request-own-account',
    description: "Mobile payment request sheet paying the user's own account",
    builder: buildMobilePaymentRequestOwnAccountUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-request-own-account-expanded',
    description: 'Mobile payment request sheet, own account, address open',
    builder: buildMobilePaymentRequestOwnAccountExpandedUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-request-no-amount',
    description: 'Mobile payment request sheet for a link with no amount',
    builder: buildMobilePaymentRequestNoAmountUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-payment-request-note-only',
    description: 'Mobile payment request sheet with a note and no message',
    builder: buildMobilePaymentRequestNoteOnlyUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'receive-request-modal-step-1',
    description: 'Desktop request modal step one with an open message',
    builder: buildRequestModalStepOneMessageUseCase,
  ),
  FigmaCompareScenario(
    id: 'receive-request-modal-step-2',
    description: 'Desktop request modal step two with the request QR',
    builder: buildRequestModalStepTwoShieldedUseCase,
  ),
  FigmaCompareScenario(
    id: 'receive-request-modal-step-2-dense',
    description: 'Desktop request modal step two with a 512-byte message',
    builder: buildRequestModalStepTwoDenseUseCase,
  ),
  FigmaCompareScenario(
    id: 'mobile-receive-shielded',
    description: 'Mobile receive screen with the request entry beside share',
    builder: buildReceiveMobileShieldedUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-wallet-pir-server-sheet',
    description: 'Mobile private query server sheet with two servers',
    builder: buildWalletPirServerMobileSheetUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-receive-options-sheet',
    description: 'Mobile Home Receive sheet with address and gift card options',
    builder: buildReceiveMobileOptionsSheetUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-home-receive-options-sheet',
    description: 'Mobile Home with the Receive sheet open',
    builder: buildMobileHomeDefaultUseCase,
    desktop: false,
    mobile: true,
    allowPointer: true,
    renderShadows: true,
    outsideScaffold: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-receive-transparent',
    description: 'Mobile receive screen on the transparent pool',
    builder: buildReceiveMobileTransparentUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-receive-wide',
    description:
        'Adaptive receive with safe pane geometry and a deterministic wallet',
    builder: buildMobileReceiveWideCapture,
    desktop: false,
    mobile: true,
    allowPointer: true,
  ),
  FigmaCompareScenario(
    id: 'receive-request-compose-no-price',
    description: 'Desktop request modal step one with no live price',
    builder: buildRequestModalStepOnePriceUnavailableUseCase,
    desktop: true,
    mobile: false,
  ),
  FigmaCompareScenario(
    id: 'mobile-receive-request-compose-no-price',
    description: 'Mobile request page step one with no live price',
    builder: buildRequestMobileComposePriceUnavailableUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-receive-request-compose',
    description: 'Mobile request page step one with an amount and a message',
    builder: buildRequestMobileComposeMessageUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-receive-request-message-sheet',
    description: 'Mobile request page with the message sheet open',
    builder: buildRequestMobileMessageSheetUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'mobile-receive-request-message-sheet-keyboard',
    description:
        'Mobile request message sheet with Gboard-sized keyboard insets',
    builder: buildRequestMobileMessageSheetKeyboardUseCase,
    desktop: false,
    mobile: true,
    platform: TargetPlatform.android,
  ),
  FigmaCompareScenario(
    id: 'mobile-receive-request-compose-error',
    description: 'Mobile request page step one with an invalid amount',
    builder: buildRequestMobileComposeAmountErrorUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'receive-desktop-live-shielded',
    description: 'Production desktop receive pane with a shielded address',
    builder: buildReceiveDesktopLiveShieldedUseCase,
  ),
  FigmaCompareScenario(
    id: 'receive-desktop-live-transparent',
    description: 'Production desktop receive pane with a transparent address',
    builder: buildReceiveDesktopLiveTransparentUseCase,
  ),
  FigmaCompareScenario(
    id: 'receive-desktop-shielded',
    description: 'Desktop receive pane with copy/share and a labelled request',
    builder: buildReceiveDesktopRequestEntryUseCase,
    desktop: true,
    mobile: false,
  ),
  FigmaCompareScenario(
    id: 'receive-desktop-transparent',
    description:
        'Desktop transparent receive with copy/share and a text request',
    builder: buildReceiveDesktopTransparentRequestEntryUseCase,
    desktop: true,
    mobile: false,
  ),
  FigmaCompareScenario(
    id: 'receive-request-result',
    description: 'Desktop request modal step two with the shielded request QR',
    builder: buildRequestModalStepTwoShieldedUseCase,
    desktop: true,
    mobile: false,
  ),
  FigmaCompareScenario(
    id: 'mobile-receive-request-result',
    description: 'Mobile request page step two with the shielded request QR',
    builder: buildRequestMobileResultShieldedUseCase,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'activity-gift-card-created-detail-mobile',
    description: 'Mobile created card with saved fiat and combined card fee',
    builder: buildGiftCardCreatedDetailPreview,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'activity-gift-card-redeemed-detail-mobile',
    description: 'Mobile redeemed card with saved fiat',
    builder: buildGiftCardRedeemedDetailPreview,
    desktop: false,
    mobile: true,
  ),
  FigmaCompareScenario(
    id: 'verify-address-action-footer',
    description:
        'Desktop full-address viewer: wrapping address with Copy action',
    builder: buildVerifyAddressActionFooterUseCase,
  ),
  FigmaCompareScenario(
    id: 'verify-address-transparent',
    description:
        'Desktop full-address viewer with a wrapping transparent header',
    builder: buildVerifyAddressUnknownTransparentUseCase,
  ),
  FigmaCompareScenario(
    id: 'verify-address-contact',
    description:
        'Desktop full-address viewer with contact and transaction history',
    builder: buildVerifyAddressKnownContactUseCase,
  ),
  FigmaCompareScenario(
    id: 'mobile-verify-address-action-footer',
    description:
        'Mobile full-address sheet: wrapping address with Copy address CTA',
    builder: buildMobileVerifyAddressActionFooterUseCase,
    desktop: false,
    mobile: true,
  ),
];

Widget _buildLedgerOnboardingSidebar(BuildContext context) => ProviderScope(
  overrides: [appBootstrapProvider.overrideWithValue(AppBootstrapState.empty)],
  child: const LedgerOnboardingShell(
    activeStep: LedgerOnboardingStep.birthday,
    backTarget: null,
    child: SizedBox.shrink(),
  ),
);

FigmaCompareScenario? findFigmaCompareScenario(String id) {
  for (final scenario in figmaCompareScenarios) {
    if (scenario.id == id) return scenario;
  }
  return null;
}

Widget _buildLedgerSigningPreparing(BuildContext context) =>
    buildLedgerSigningPreview(
      phase: LedgerSigningModalPhase.awaitingDevice,
      signingStage: LedgerSigningStage.preparing,
      mobile: kAppFormFactor == AppFormFactor.mobile,
    );

Widget _buildLedgerSigningProcessing(BuildContext context) =>
    buildLedgerSigningPreview(
      phase: LedgerSigningModalPhase.awaitingDevice,
      signingStage: LedgerSigningStage.sending,
      mobile: kAppFormFactor == AppFormFactor.mobile,
    );

Widget _buildLedgerSigningProcessingNano(BuildContext context) =>
    buildLedgerSigningPreview(
      phase: LedgerSigningModalPhase.awaitingDevice,
      signingStage: LedgerSigningStage.sending,
      deviceModel: 'Ledger Nano X',
      mobile: kAppFormFactor == AppFormFactor.mobile,
    );

Widget _buildLedgerSigningReviewing(BuildContext context) =>
    buildLedgerSigningPreview(
      phase: LedgerSigningModalPhase.awaitingDevice,
      signingStage: LedgerSigningStage.reviewing,
      mobile: kAppFormFactor == AppFormFactor.mobile,
    );

Widget _buildLedgerSigningChecking(BuildContext context) =>
    buildLedgerSigningPreview(
      phase: LedgerSigningModalPhase.awaitingDevice,
      readiness: LedgerSigningPlaygroundReadiness.checkingDevice,
      mobile: kAppFormFactor == AppFormFactor.mobile,
    );

Widget _buildLedgerSigningOpening(BuildContext context) =>
    buildLedgerSigningPreview(
      phase: LedgerSigningModalPhase.awaitingDevice,
      readiness: LedgerSigningPlaygroundReadiness.confirmOpening,
      mobile: kAppFormFactor == AppFormFactor.mobile,
    );

Widget _buildLedgerSigningProcessingMultiple(BuildContext context) =>
    buildLedgerSigningPreview(
      phase: LedgerSigningModalPhase.awaitingDevice,
      signingStage: LedgerSigningStage.sending,
      roundCount: 2,
      mobile: kAppFormFactor == AppFormFactor.mobile,
    );

Widget _buildLedgerSigningFinishing(BuildContext context) =>
    buildLedgerSigningPreview(
      phase: LedgerSigningModalPhase.saving,
      signingStage: LedgerSigningStage.finishing,
      mobile: kAppFormFactor == AppFormFactor.mobile,
    );

Widget _buildLedgerSigningProofsPending(BuildContext context) =>
    buildLedgerSigningPreview(
      phase: LedgerSigningModalPhase.finishing,
      signingStage: LedgerSigningStage.finishing,
      mobile: kAppFormFactor == AppFormFactor.mobile,
    );

Widget _buildLedgerSigningMemoHashUpdate(BuildContext context) =>
    buildLedgerSigningPreview(
      phase: LedgerSigningModalPhase.failed,
      failureMode: LedgerSigningPlaygroundFailure.memoHashUpdate,
    );

Widget _buildLedgerSigningAppUpdate(BuildContext context) =>
    buildLedgerSigningPreview(
      phase: LedgerSigningModalPhase.failed,
      failureMode: LedgerSigningPlaygroundFailure.appUpdate,
    );

Widget _buildLedgerVotingProcessing(BuildContext context) =>
    buildLedgerVotingProcessingPreview(
      mobile: kAppFormFactor == AppFormFactor.mobile,
    );

Widget _giftCardValueCapture(BuildContext context) => const Center(
  child: PaymentLinkGiftCard(
    artwork: PaymentLinkCardArtwork.knightMagic,
    cardWidth: 361,
    cardHeight: 225.625,
    amountText: '4.45',
    supportingText: r'$142.23',
    showCaret: false,
  ),
);

Widget _desktopTransparentReceivedPublic(BuildContext context) =>
    buildDesktopTransparentReceiptUseCase(kind: 'received', private: false);

Widget _desktopTransparentReceivedPrivate(BuildContext context) =>
    buildDesktopTransparentReceiptUseCase(kind: 'received', private: true);

Widget _desktopTransparentSentPublic(BuildContext context) =>
    buildDesktopTransparentReceiptUseCase(kind: 'sent', private: false);

Widget _desktopTransparentSentPrivate(BuildContext context) =>
    buildDesktopTransparentReceiptUseCase(kind: 'sent', private: true);

Widget _mobileTransparentReceivedPublic(BuildContext context) =>
    buildMobileTransparentReceiptUseCase(kind: 'received', private: false);

Widget _mobileTransparentReceivedPrivate(BuildContext context) =>
    buildMobileTransparentReceiptUseCase(kind: 'received', private: true);

Widget _mobileTransparentSentPublic(BuildContext context) =>
    buildMobileTransparentReceiptUseCase(kind: 'sent', private: false);

Widget _mobileTransparentSentPrivate(BuildContext context) =>
    buildMobileTransparentReceiptUseCase(kind: 'sent', private: true);

Widget _desktopTransparentSentPrivateRecorded(BuildContext context) =>
    buildDesktopTransparentReceiptUseCase(
      kind: 'sent',
      private: true,
      recordedSend: true,
    );

Widget _mobileTransparentSentPrivateRecorded(BuildContext context) =>
    buildMobileTransparentReceiptUseCase(
      kind: 'sent',
      private: true,
      recordedSend: true,
    );

Widget _buildLedgerSigningDeclined(BuildContext context) =>
    buildLedgerSigningPreview(
      phase: LedgerSigningModalPhase.failed,
      failureOverride: const LedgerSigningFailurePresentation(
        title: 'Ledger signing failed',
        statusLabel: 'Action needed',
        actionNeeded: true,
        message: 'Signing was declined on Ledger. Try again when you’re ready.',
        showDeviceAppPrompt: false,
        actionLabel: 'Try again',
        requestFailure: LedgerRequestFailure.declined,
      ),
    );
Widget _buildLedgerSigningTexDeclined(BuildContext context) =>
    buildLedgerSigningPreview(
      phase: LedgerSigningModalPhase.failed,
      roundNumber: 2,
      roundCount: 2,
      failureOverride: const LedgerSigningFailurePresentation(
        title: 'Ledger signing failed',
        statusLabel: 'Action needed',
        actionNeeded: true,
        message: 'Signing was declined on Ledger. Try again when you’re ready.',
        showDeviceAppPrompt: false,
        actionLabel: 'Try again',
        requestFailure: LedgerRequestFailure.declined,
      ),
    );
Widget _buildLedgerSigningSaveFailed(BuildContext context) =>
    buildLedgerSigningPreview(
      phase: LedgerSigningModalPhase.failed,
      canLeaveOverride: false,
      failureOverride: const LedgerSigningFailurePresentation(
        title: 'Could not save signed transaction',
        statusLabel: 'Signature preserved',
        actionNeeded: false,
        message:
            'Keep Vizor open and try again. No new Ledger approval needed.',
        showDeviceAppPrompt: false,
        actionLabel: 'Try again',
      ),
    );
Widget _buildLedgerSigningCancelling(BuildContext context) =>
    buildLedgerSigningPreview(
      phase: LedgerSigningModalPhase.awaitingDevice,
      cancelling: true,
      canLeaveOverride: false,
    );
