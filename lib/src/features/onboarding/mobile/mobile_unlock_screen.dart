import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart' show Scaffold;
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../main.dart' show log;
import '../../../core/l10n/l10n.dart';
import '../../../core/layout/mobile/app_mobile_sheet.dart';
import '../../../core/layout/mobile/mobile_top_nav.dart';
import '../../../core/navigation/payment_uri_unlock_claim.dart';
import '../../../core/navigation/app_route_predicates.dart';
import '../../../core/feedback/app_haptics.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/biometric_icon.dart';
import '../../../core/widgets/app_toast.dart';
import '../../payment_links/providers/payment_link_intake_provider.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/app_security_provider.dart';
import '../../../providers/biometric_unlock_provider.dart';
import '../../../providers/payment_request_flow_provider.dart';
import '../../../providers/router_refresh_provider.dart';
import '../../../providers/sync_provider.dart';
import '../../../services/biometric_unlock.dart';
import '../../../services/device_owner_auth.dart';
import '../shared/onboarding_error_messages.dart';
import 'forgot_passcode_sheet.dart';
import 'mobile_passcode_screen.dart' show kMobilePasscodeLength;
import 'passcode_widgets.dart';
import 'adaptive_passcode_layout.dart';

const mobileBiometricSignInBackgroundAsset =
    'assets/illustrations/mobile_onboarding_auth_background.webp';

/// Backdrop assets shared by [MobileBiometricSignInView] and the unlock
/// screen's precache, so the warmed [ImageCache] entries match the providers
/// painted behind the Face ID sheet (same key -> cache hit, no blank frame).
const _authBackgroundImage = AssetImage(mobileBiometricSignInBackgroundAsset);
const _welcomeBadgeImage = AssetImage(
  'assets/illustrations/welcome_badge_mobile.webp',
);
const _biometricBackdropMaxWait = Duration(milliseconds: 350);

/// Mobile unlock — Figma `Sign In Passcode` (4885:23041): "Welcome Back",
/// crimson-filling dots, round numpad keys, a bottom biometric retry action,
/// and the numpad's help action opening the Forgot Passcode reset sheet.
class MobileUnlockScreen extends ConsumerStatefulWidget {
  const MobileUnlockScreen({
    this.autoPromptBiometric = true,
    this.finishingIosRecovery = false,
    super.key,
  });

  /// Production unlock auto-prompts biometric escrow once on entry. Widgetbook
  /// disables this so Face ID / biometric states can be inspected without
  /// invoking platform APIs or immediately submitting the preview passcode.
  final bool autoPromptBiometric;
  final bool finishingIosRecovery;

  @override
  ConsumerState<MobileUnlockScreen> createState() => _MobileUnlockScreenState();
}

class _MobileUnlockScreenState extends ConsumerState<MobileUnlockScreen> {
  var _entry = '';
  var _submitting = false;
  var _enableBiometricOnUnlock = false;
  var _biometricPromptShown = false;
  var _biometricFallback = false;
  // True from a successful biometric read through unlock → navigation, so the
  // branded backdrop stays up across submit instead of flipping back to the
  // numpad while the Face ID sheet dismisses.
  var _biometricUnlocking = false;
  var _didPrecacheBackdrop = false;
  OnboardingSubmitError? _error;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didPrecacheBackdrop) return;
    _didPrecacheBackdrop = true;
    // Warm the backdrop assets opportunistically. The auto-prompt waits for
    // the backdrop shell frame, but image decode must not delay Face ID.
    unawaited(_precacheBiometricBackdrop());
  }

  Future<void> _precacheBiometricBackdrop() async {
    await Future.wait<void>([
      precacheImage(
        _authBackgroundImage,
        context,
        onError: (_, _) {},
      ).catchError((_) {}),
      precacheImage(
        _welcomeBadgeImage,
        context,
        onError: (_, _) {},
      ).catchError((_) {}),
    ]);
  }

  /// iOS presents no new frame until the app is active again, so a prompt
  /// raised while returning from the background covers the pre-background
  /// screen instead of this backdrop.
  Future<void> _waitUntilResumed() async {
    final state = WidgetsBinding.instance.lifecycleState;
    if (state == null || state == AppLifecycleState.resumed) return;
    final resumed = Completer<void>();
    final listener = AppLifecycleListener(
      onResume: () {
        if (!resumed.isCompleted) resumed.complete();
      },
    );
    await resumed.future;
    listener.dispose();
  }

  Future<void> _waitForBiometricBackdropFrame() async {
    await _waitForBackdropFrame().timeout(
      _biometricBackdropMaxWait,
      onTimeout: () {},
    );
  }

  Future<void> _waitForBackdropFrame() async {
    await SchedulerBinding.instance.endOfFrame;
    if (!mounted) return;

    final binding = WidgetsBinding.instance;
    if (!binding.firstFrameRasterized) {
      await binding.waitUntilFirstFrameRasterized;
    }
  }

  Future<void> _tryBiometricUnlock() async {
    if (_submitting) return;
    final biometric = await ref.read(biometricUnlockProvider.future);
    if (!mounted) return;
    if (widget.finishingIosRecovery) return;
    if (!biometric.usable) {
      setState(() => _biometricFallback = true);
      return;
    }

    final wasEnabled = biometric.enabled;
    final passcode = await ref
        .read(biometricUnlockProvider.notifier)
        .readPasscode(reason: context.l10n.onboardingUnlockBiometricReason);
    if (!mounted) return;
    if (passcode == null) {
      final now = ref.read(biometricUnlockProvider).value;
      var nextError = _error;
      if (wasEnabled && now != null && !now.enabled) {
        // The escrow was invalidated (biometric data changed) — explain
        // why the prompt stopped appearing.
        nextError = OnboardingSubmitError.text(
          biometric.availability.kind.changedMessage(context.l10n),
        );
      }
      setState(() {
        _biometricFallback = true;
        _error = nextError;
      });
      return;
    }
    setState(() {
      _biometricUnlocking = true;
      _entry = passcode;
      _error = null;
    });
    await _submit();
  }

  void _scheduleBiometricPrompt(BiometricUnlockState biometric) {
    if (!widget.autoPromptBiometric ||
        _biometricPromptShown ||
        _biometricFallback ||
        _submitting ||
        _entry.isNotEmpty ||
        !biometric.usable) {
      return;
    }
    _biometricPromptShown = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_tryBiometricUnlockAfterBackdropFrame());
    });
  }

  Future<void> _tryBiometricUnlockAfterBackdropFrame() async {
    await _waitUntilResumed();
    if (!mounted) return;
    await _waitForBiometricBackdropFrame();
    if (!mounted) return;

    final biometric = ref.read(biometricUnlockProvider).value;
    if (!widget.autoPromptBiometric ||
        _biometricFallback ||
        _submitting ||
        _entry.isNotEmpty ||
        biometric == null ||
        !biometric.usable) {
      return;
    }
    await _tryBiometricUnlock();
  }

  void _onDigit(int digit) {
    if (_submitting || _entry.length >= kMobilePasscodeLength) return;
    setState(() {
      _entry += '$digit';
      _error = null;
    });
    if (_entry.length == kMobilePasscodeLength) {
      _submit();
    }
  }

  void _onBackspace() {
    if (_submitting || _entry.isEmpty) return;
    setState(() => _entry = _entry.substring(0, _entry.length - 1));
  }

  /// Mirrors the desktop unlock sequence: validate, then rehydrate the
  /// account address and sync state before entering the app.
  Future<void> _submit() async {
    final fromBiometric = _biometricUnlocking;
    final enableBiometric = _enableBiometricOnUnlock && !fromBiometric;
    setState(() {
      _submitting = true;
      _error = null;
    });

    final securityNotifier = ref.read(appSecurityProvider.notifier);
    final accountNotifier = ref.read(accountProvider.notifier);
    final syncNotifier = ref.read(syncProvider.notifier);
    final routerRefresh = ref.read(routerRefreshProvider);
    var unlocked = false;

    try {
      await routerRefresh.pauseWhile(() async {
        final isValid = await securityNotifier.unlock(_entry);
        if (!isValid) return;

        unlocked = true;
        await accountNotifier.restoreAfterUnlock();
        await syncNotifier.refreshAfterUnlock();
        // Home does not wait for the sync, whose start can wait out a
        // cancelled one.
        unawaited(startSyncAfterUnlock(syncNotifier));
        if (!mounted) return;
        if (ref.read(appSecurityProvider).iosRecoveryBiometricsPending) {
          unawaited(AppHaptics.accessGranted());
          context.go(kMobileBiometricsPath);
          return;
        }
        if (enableBiometric) await _enableBiometricForNextUnlock();
        if (!mounted) return;
        // A native enrollment prompt can outlive the unlocked session (for
        // example, returning after the background auto-lock timeout).
        if (!ref.read(appSecurityProvider).isUnlocked) {
          setState(() {
            _submitting = false;
            _entry = '';
          });
          return;
        }
        // Claim the payment-URI prefill (parked while locked) only now, after
        // the post-unlock work has succeeded. Claiming earlier would drop the
        // payment if any of the awaits above threw or this screen unmounted —
        // the prefill would already be cleared with no way to recover it —
        // and the drain policy inside the claim reads state those awaits
        // settle.
        // Claim first, then pick the destination, then present. Both link
        // kinds can be waiting at once, and they do not compete: the Gift Card
        // owns the route, the ZIP-321 card is a route-agnostic overlay that
        // lands on top of whichever destination that picks.
        final claimed = claimParkedPaymentUriAfterUnlock(ref);
        final hasPendingPaymentLink =
            ref.read(paymentLinkIntakeProvider).pendingLink != null;
        unawaited(AppHaptics.accessGranted());
        context.go(hasPendingPaymentLink ? '/payment-links' : '/home');
        syncNotifier.refreshHomeInBackground();
        final pendingPrefill = claimed.prefill;
        final notice = claimed.notice;
        if (pendingPrefill != null) {
          // The link becomes a card over the wallet the user just unlocked,
          // not a jump into the composer.
          ref
              .read(paymentRequestFlowProvider.notifier)
              .present(pendingPrefill, source: pendingPrefill.requestSource);
        } else if (notice != null) {
          // The link outlived its park window while the user was finding their
          // passcode, or the wallet it landed on cannot open it. Landing with
          // no card and no word is the one silent loss of something the user
          // deliberately asked for. The toast is asked for before this screen
          // is torn down; `showAppToast` renders it on the app-level host,
          // which outlives the navigation.
          showAppToast(
            context,
            notice.text(context.l10n),
            duration: const Duration(seconds: 4),
            iconName: AppIcons.warning,
          );
        }
      });
    } catch (e, st) {
      log('MobileUnlockScreen._submit: ERROR: $e\n$st');
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _biometricUnlocking = false;
        // A biometric-initiated submit that fails drops to the numpad + retry.
        if (fromBiometric) _biometricFallback = true;
        _entry = '';
        _error = OnboardingSubmitError.localized(
          (l10n) => l10n.onboardingUnlockOpenFailed,
        );
      });
      return;
    }

    if (!unlocked && mounted) {
      unawaited(AppHaptics.error());
      setState(() {
        _submitting = false;
        _biometricUnlocking = false;
        if (fromBiometric) _biometricFallback = true;
        _entry = '';
        _error = OnboardingSubmitError.localized(
          (l10n) => l10n.passcodeIncorrect,
        );
      });
    }
  }

  Future<void> _enableBiometricForNextUnlock() async {
    final biometric = ref.read(biometricUnlockProvider).value;
    if (biometric == null ||
        !biometric.availability.usable ||
        biometric.enabled ||
        !ref.read(appSecurityProvider).isUnlocked) {
      return;
    }
    try {
      final passcode = ref
          .read(appSecurityProvider.notifier)
          .requireSessionPasswordForNativeSecretUse();
      await ref.read(biometricUnlockProvider.notifier).enable(passcode);
    } catch (e) {
      // Optional enrollment must not undo a successful wallet unlock or
      // consume a parked payment before its original destination is ready.
      if (e is BiometricUnlockException &&
          e.kind == BiometricUnlockErrorKind.cancelled) {
        return;
      }
      log('MobileUnlockScreen biometric enable failed: $e');
      if (!mounted || !ref.read(appSecurityProvider).isUnlocked) return;
      showAppToast(
        context,
        context.l10n.onboardingBiometricEnableFailed(
          biometric.availability.kind.inlineLabel(context.l10n),
        ),
      );
    }
  }

  Future<void> _showForgotPasscodeSheet() async {
    final confirmed = await showAppMobileSheet<bool>(
      context: context,
      builder: (sheetContext) => const ForgotPasscodeSheet(),
    );
    if (confirmed != true || !mounted) return;
    // Second, irreversible-action gate before the wallet is wiped.
    final lastWarningConfirmed = await showAppMobileSheet<bool>(
      context: context,
      builder: (sheetContext) => const ForgotPasscodeLastWarningSheet(),
    );
    if (lastWarningConfirmed != true || !mounted) return;
    await _resetWallet();
  }

  Future<void> _resetWallet() async {
    setState(() => _submitting = true);
    final router = GoRouter.of(context);
    try {
      final didReset = await resetWalletForForgottenPasscode(ref, context.l10n);
      if (!mounted) return;
      if (!didReset) {
        setState(() {
          _submitting = false;
          _error = null;
        });
        return;
      }
    } on DeviceOwnerAuthException catch (e, st) {
      log('MobileUnlockScreen._resetWallet auth failed: $e\n$st');
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = OnboardingSubmitError.text(
          e.kind == DeviceOwnerAuthErrorKind.unavailable
              ? context.l10n.walletResetDeviceAuthRequired
              : context.l10n.walletResetDeviceAuthFailed,
        );
      });
      return;
    } on WalletResetInFlightGiftCardClaimsException catch (e, st) {
      // Not a failed wipe: nothing was deleted, and the user only has to wait.
      log('MobileUnlockScreen._resetWallet held for claim: $e\n$st');
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = OnboardingSubmitError.localized(
          (l10n) => l10n.walletResetGiftCardInFlight,
        );
      });
      return;
    } catch (e, st) {
      log('MobileUnlockScreen._resetWallet: ERROR: $e\n$st');
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = OnboardingSubmitError.localized(
          (l10n) => l10n.onboardingResetAppFailed,
        );
      });
      return;
    }
    router.go('/welcome');
  }

  Widget _buildBiometricFooter(BiometricUnlockState biometric) {
    if (widget.finishingIosRecovery) {
      return const SizedBox.shrink();
    }
    if (biometric.availability.usable && !biometric.enabled) {
      return PasscodeBiometricOptIn(
        key: const ValueKey('mobile_unlock_biometric_opt_in'),
        label: biometric.availability.kind.useNextTimeLabel(context.l10n),
        selected: _enableBiometricOnUnlock,
        onChanged: _submitting
            ? null
            : (selected) => setState(() => _enableBiometricOnUnlock = selected),
      );
    }
    if (!biometric.usable) return const SizedBox.shrink();
    return SizedBox(
      height: 36,
      child: PasscodeBiometricButton(
        label: biometric.availability.kind.signInLabel(context.l10n),
        icon: Center(
          child: BiometricIcon(
            kind: biometric.availability.kind,
            size: 13.5,
            fingerprintSize: 16,
          ),
        ),
        onPressed: _submitting ? null : () => unawaited(_tryBiometricUnlock()),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final biometricAsync = ref.watch(biometricUnlockProvider);
    final biometric = biometricAsync.value ?? BiometricUnlockState.initial;
    // While the async availability probe is still resolving on cold launch,
    // trust the bootstrap snapshot's "enabled" hint so the branded backdrop
    // paints on the first frame instead of flashing the numpad before Face ID.
    final enabledHint = ref.watch(biometricUnlockEnabledHintProvider);
    final likelyUsable =
        biometric.usable || (biometricAsync.isLoading && enabledHint);
    final showBiometricSignIn =
        _biometricUnlocking ||
        (!widget.finishingIosRecovery &&
            widget.autoPromptBiometric &&
            !_biometricFallback &&
            !_submitting &&
            _entry.isEmpty &&
            likelyUsable);
    // Only schedule the real prompt once the probe confirms usability — the
    // hint paints the backdrop early but must not fire Face ID prematurely.
    if (showBiometricSignIn && !_biometricUnlocking) {
      _scheduleBiometricPrompt(biometric);
    }
    return Scaffold(
      backgroundColor: colors.background.window,
      body: showBiometricSignIn
          ? const MobileBiometricSignInView()
          : SafeArea(
              child: AdaptivePasscodeLayout(
                title: context.l10n.commonWelcomeBack,
                subtitle: _submitting
                    ? context.l10n.onboardingUnlockOpening
                    : context.l10n.onboardingUnlockEnterPasscode,
                prompt: PasscodePromptField(
                  length: kMobilePasscodeLength,
                  filled: _entry.length,
                  error: _error?.resolve(context.l10n),
                  minGap: 0,
                ),
                keypad: PasscodeNumpad(
                  onDigit: _onDigit,
                  onBackspace: _onBackspace,
                  canDelete: _entry.isNotEmpty,
                  enabled: !_submitting,
                  onHelp: _submitting ? null : _showForgotPasscodeSheet,
                ),
                legacyPadding: const EdgeInsets.symmetric(
                  horizontal: kMobilePageMargin,
                  vertical: AppSpacing.md,
                ),
                scaleLegacyKeypadToWidth: true,
                footerHeight: 44,
                footer: ConstrainedBox(
                  key: const ValueKey('mobile_unlock_biometric_footer'),
                  constraints: const BoxConstraints(minHeight: 44),
                  child: Center(child: _buildBiometricFooter(biometric)),
                ),
                legacy: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: kMobilePageMargin,
                    vertical: AppSpacing.md,
                  ),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final keypadScale = math.min(
                        1.0,
                        constraints.maxWidth / kPasscodeKeypadWidth,
                      );
                      return CustomScrollView(
                        slivers: [
                          SliverFillRemaining(
                            hasScrollBody: false,
                            child: Column(
                              children: [
                                Expanded(
                                  child: Center(
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          context.l10n.commonWelcomeBack,
                                          textAlign: TextAlign.center,
                                          style: AppTypography.displayLarge
                                              .copyWith(
                                                color: colors.text.accent,
                                              ),
                                        ),
                                        const SizedBox(height: AppSpacing.s),
                                        Text(
                                          _submitting
                                              ? context
                                                    .l10n
                                                    .onboardingUnlockOpening
                                              : context
                                                    .l10n
                                                    .onboardingUnlockEnterPasscode,
                                          textAlign: TextAlign.center,
                                          style: AppTypography.bodyMediumStrong
                                              .copyWith(
                                                color: colors.text.primary,
                                              ),
                                        ),
                                        const SizedBox(height: AppSpacing.md),
                                        SizedBox(
                                          height: kPasscodePromptDigitsHeight,
                                          child: PasscodePromptField(
                                            length: kMobilePasscodeLength,
                                            filled: _entry.length,
                                            error: _error?.resolve(
                                              context.l10n,
                                            ),
                                            minGap: 0,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                SizedBox(
                                  height: kPasscodeKeypadHeight * keypadScale,
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: SizedBox(
                                      width: kPasscodeKeypadWidth,
                                      height: kPasscodeKeypadHeight,
                                      child: PasscodeNumpad(
                                        onDigit: _onDigit,
                                        onBackspace: _onBackspace,
                                        canDelete: _entry.isNotEmpty,
                                        onHelp: _submitting
                                            ? null
                                            : _showForgotPasscodeSheet,
                                        enabled: !_submitting,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: AppSpacing.md),
                                ConstrainedBox(
                                  key: const ValueKey(
                                    'mobile_unlock_biometric_footer',
                                  ),
                                  constraints: const BoxConstraints(
                                    minHeight: 44,
                                  ),
                                  child: Center(
                                    child: _buildBiometricFooter(biometric),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
    );
  }
}

/// Biometric sign-in backdrop shown behind the native biometric prompt.
/// Figma `Sign In Face ID` (4596:50062 / 4596:50202) also shows iOS chrome and
/// the system prompt layer; those are not app-rendered content.
class MobileBiometricSignInView extends StatelessWidget {
  const MobileBiometricSignInView({super.key});

  static const _figmaFrameWidth = 393.0;
  static const _backgroundWidth = 392.0;
  static const _backgroundHeight = 720.0;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return ColoredBox(
      color: colors.background.window,
      child: Stack(
        fit: StackFit.expand,
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final scale = constraints.maxWidth / _figmaFrameWidth;
              return Align(
                alignment: Alignment.topRight,
                child: SizedBox(
                  width: _backgroundWidth * scale,
                  height: _backgroundHeight * scale,
                  child: Image(
                    image: _authBackgroundImage,
                    key: const ValueKey('mobile_biometric_sign_in_background'),
                    fit: BoxFit.fill,
                  ),
                ),
              );
            },
          ),
          Center(
            child: Image(
              image: _welcomeBadgeImage,
              key: const ValueKey('mobile_biometric_sign_in_badge'),
              width: 130,
              height: 130,
            ),
          ),
        ],
      ),
    );
  }
}
