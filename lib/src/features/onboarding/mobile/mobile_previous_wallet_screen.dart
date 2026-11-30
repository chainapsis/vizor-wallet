import 'dart:async';

import 'package:flutter/material.dart' show Scaffold;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app_bootstrap.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/layout/mobile/app_mobile_sheet.dart';
import '../../../core/layout/mobile/mobile_sticky_bottom_action.dart';
import '../../../core/layout/mobile/mobile_top_nav.dart' show kMobilePageMargin;
import '../../../core/layout/mobile/mobile_window_policy.dart';
import '../../../core/navigation/external_action_guard_provider.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/biometric_unlock_provider.dart';
import '../../../providers/device_owner_auth_provider.dart';
import '../../../providers/network_privacy_provider.dart';
import '../../../providers/router_refresh_provider.dart';
import '../../../providers/sync_provider.dart';
import '../../../providers/wallet_mutation_guard.dart';
import '../../../services/device_owner_auth.dart';
import '../providers/welcome_network_settings_provider.dart';
import '../shared/onboarding_welcome_art.dart';
import '../shared/welcome_accent_button.dart';
import '../shared/welcome_button_tokens.dart';
import 'mobile_keychain_recovery_screen.dart';
import 'mobile_network_settings_sheet.dart';
import 'mobile_onboarding_progress_scope.dart';
import 'mobile_welcome_backdrop.dart';
import 'mobile_welcome_settings.dart';

class MobilePreviousWalletScreen extends ConsumerStatefulWidget {
  const MobilePreviousWalletScreen({super.key});

  @override
  ConsumerState<MobilePreviousWalletScreen> createState() =>
      _MobilePreviousWalletScreenState();
}

class _MobilePreviousWalletScreenState
    extends ConsumerState<MobilePreviousWalletScreen> {
  bool _discarding = false;
  String? _error;

  void _recover() {
    if (_discarding || ref.read(welcomeNetworkSettingsPresentedProvider)) {
      return;
    }
    if (!welcomeNetworkReady(ref.read(networkPrivacyProvider))) {
      showMobileWelcomeNetworkSettings(context, ref);
      return;
    }
    context.startOnboarding(MobileKeychainRecoveryScreen.path);
  }

  Future<void> _discard() async {
    if (_discarding || ref.read(welcomeNetworkSettingsPresentedProvider)) {
      return;
    }
    if (ref.read(networkPrivacyProvider).isBusy) {
      unawaited(showMobileWelcomeNetworkSettings(context, ref));
      return;
    }
    final lease = ref.read(externalActionGuardProvider.notifier).tryProtect();
    if (lease == null) return;
    try {
      final discard = await showAppMobileSheet<bool>(
        context: context,
        builder: (context) => const _DiscardPreviousWalletSheet(),
      );
      if (discard != true || !mounted) return;
      setState(() {
        _discarding = true;
        _error = null;
      });
      final verified = await verifyDeviceOwnerForWalletReset(ref, context.l10n);
      if (!mounted || !verified) return;
      final router = GoRouter.of(context);
      await ref.read(routerRefreshProvider).pauseWhile(() async {
        await ref.read(biometricUnlockProvider.notifier).disable();
        if (!mounted) return;
        await runWithSyncPausedForWalletReset(ref, () async {
          await ref.read(syncProvider.notifier).clearSensitiveStateForLock();
          await ref.read(accountProvider.notifier).discardIosKeychainWallet();
        });
        if (mounted) router.go('/welcome');
      });
    } on DeviceOwnerAuthException catch (error) {
      if (mounted) {
        _error = error.kind == DeviceOwnerAuthErrorKind.unavailable
            ? context.l10n.walletResetDeviceAuthRequired
            : context.l10n.walletResetDeviceAuthFailed;
      }
    } on WalletResetException catch (error) {
      if (!mounted) return;
      _error = context.l10n.onboardingResetAppFailed;
      if (error.dbDeleted) await ref.read(appBootstrapRetryProvider)();
    } catch (_) {
      if (mounted) _error = context.l10n.onboardingResetAppFailed;
    } finally {
      lease.release();
      if (mounted && _discarding) setState(() => _discarding = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    const foreground = Color(0xffffffff);
    return PopScope<void>(
      canPop: false,
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light,
        child: Scaffold(
          backgroundColor: const Color(0xff0f0f0f),
          body: Stack(
            fit: StackFit.expand,
            children: [
              MobileWelcomeBackdrop(
                animate: false,
                landscape: MobileWindowPolicyScope.of(context).usesWideLayout,
              ),
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Color(0x00000000),
                      Color(0xa0000000),
                      Color(0xff000000),
                    ],
                    stops: [0.23, 0.63, 1],
                  ),
                ),
              ),
              SafeArea(
                bottom: false,
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                        kMobilePageMargin,
                        AppSpacing.xs,
                        kMobilePageMargin,
                        0,
                      ),
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: MobileWelcomeSettings(enabled: !_discarding),
                      ),
                    ),
                    Expanded(
                      child: Align(
                        alignment: Alignment.bottomCenter,
                        child: SingleChildScrollView(
                          padding: EdgeInsets.fromLTRB(
                            kMobilePageMargin,
                            AppSpacing.lg,
                            kMobilePageMargin,
                            MediaQuery.paddingOf(context).bottom +
                                kMobileFooterGap,
                          ),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 360),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                const Center(
                                  child: VizorWordmark(
                                    width: 106,
                                    height: 40,
                                    color: foreground,
                                  ),
                                ),
                                const SizedBox(height: AppSpacing.md),
                                Text(
                                  l10n.onboardingKeychainPreviousWalletTitle,
                                  textAlign: TextAlign.center,
                                  style: AppTypography.displayLarge.copyWith(
                                    color: foreground,
                                  ),
                                ),
                                if (_error case final error?) ...[
                                  const SizedBox(height: AppSpacing.xs),
                                  Semantics(
                                    liveRegion: true,
                                    child: Text(
                                      error,
                                      textAlign: TextAlign.center,
                                      style: AppTypography.bodyMedium.copyWith(
                                        color: foreground,
                                      ),
                                    ),
                                  ),
                                ],
                                const SizedBox(height: AppSpacing.md),
                                WelcomeAccentButton(
                                  semanticKey: const ValueKey(
                                    'mobile_previous_wallet_recover',
                                  ),
                                  onPressed: _discarding ? null : _recover,
                                  label: l10n.onboardingKeychainRecover,
                                ),
                                const SizedBox(height: AppSpacing.sm),
                                AppButton(
                                  key: const ValueKey(
                                    'mobile_previous_wallet_start_fresh',
                                  ),
                                  expand: true,
                                  constrainContent: true,
                                  growWithContent: true,
                                  enabledBackgroundColor:
                                      WelcomeButtonTokens.secondaryBackground,
                                  pressedBackgroundColor: WelcomeButtonTokens
                                      .secondaryHighlightedBackground,
                                  enabledBorderColor:
                                      WelcomeButtonTokens.border,
                                  enabledLabelColor:
                                      WelcomeButtonTokens.secondaryLabel,
                                  pressedLabelColor:
                                      WelcomeButtonTokens.secondaryLabel,
                                  onPressed: _discarding
                                      ? null
                                      : () => unawaited(_discard()),
                                  child: Text(
                                    _discarding
                                        ? l10n.accountsResetting
                                        : l10n.onboardingKeychainStartFresh,
                                    textAlign: TextAlign.center,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DiscardPreviousWalletSheet extends StatelessWidget {
  const _DiscardPreviousWalletSheet();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return MobileModalScaffold(
      title: l10n.onboardingKeychainDiscardTitle,
      onClose: () => Navigator.of(context).pop(false),
      constrainBody: true,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(l10n.onboardingKeychainDiscardBody),
            const SizedBox(height: AppSpacing.md),
            AppButton(
              expand: true,
              constrainContent: true,
              growWithContent: true,
              variant: AppButtonVariant.destructive,
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(
                l10n.onboardingKeychainDiscard,
                textAlign: TextAlign.center,
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
            AppButton(
              expand: true,
              constrainContent: true,
              growWithContent: true,
              variant: AppButtonVariant.ghost,
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(l10n.commonCancel, textAlign: TextAlign.center),
            ),
          ],
        ),
      ),
    );
  }
}
