import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show ValueListenable, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../features/onboarding/mobile/mobile_passcode_screen.dart';
import '../../../features/onboarding/mobile/passcode_widgets.dart';
import '../../../features/onboarding/mobile/adaptive_passcode_layout.dart';
import '../../../features/onboarding/shared/onboarding_welcome_art.dart';
import '../../../providers/app_security_provider.dart';
import '../../../providers/hide_balance_on_unlock_provider.dart';
import '../../../providers/biometric_unlock_provider.dart';
import '../../../providers/sync_display_progress_provider.dart';
import '../../../providers/sync_keep_awake_provider.dart';
import '../../../providers/sync_scan_slowdown_provider.dart';
import '../../../services/biometric_unlock.dart';
import '../../feedback/app_haptics.dart';
import '../../l10n/l10n.dart';
import '../../formatting/sync_status_label.dart';
import '../../layout/app_form_factor.dart';
import '../../layout/mobile/mobile_top_nav.dart';
import '../../platform/device_power.dart';
import '../../theme/app_theme.dart';
import '../app_button.dart';
import '../app_icon.dart';
import '../biometric_icon.dart';

class SyncKeepAwakePrivacyLockHost extends ConsumerStatefulWidget {
  const SyncKeepAwakePrivacyLockHost({
    required this.child,
    this.idleTimeout = kSyncKeepAwakePrivacyIdleTimeout,
    super.key,
  });

  final Widget child;
  final Duration idleTimeout;

  @override
  ConsumerState<SyncKeepAwakePrivacyLockHost> createState() =>
      _SyncKeepAwakePrivacyLockHostState();
}

class _SyncKeepAwakePrivacyLockHostState
    extends ConsumerState<SyncKeepAwakePrivacyLockHost> {
  Timer? _idleTimer;
  AppLifecycleListener? _lifecycleListener;
  bool _isInForeground = true;
  bool _clearScheduled = false;

  @override
  void initState() {
    super.initState();
    if (kAppFormFactor != AppFormFactor.mobile) return;

    final lifecycleState = WidgetsBinding.instance.lifecycleState;
    _isInForeground =
        lifecycleState == null || lifecycleState == AppLifecycleState.resumed;
    _lifecycleListener = AppLifecycleListener(
      onResume: _handleLifecycleResume,
      onInactive: _handleLifecycleBackground,
      onHide: _handleLifecycleBackground,
      onPause: _handleLifecycleBackground,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (kAppFormFactor != AppFormFactor.mobile) return widget.child;

    final active = ref.watch(syncKeepAwakeActiveProvider);
    final interaction = ref.watch(syncKeepAwakeInteractionProvider);
    final mode = ref.watch(syncKeepAwakePrivacyLockModeProvider);
    final visible = mode != SyncKeepAwakePrivacyLockMode.hidden;
    _syncIdleTimer(active: active, interaction: interaction, visible: visible);

    // The lock covers the app without replacing its route, so the app stays
    // mounted underneath. While the lock shows, screen readers, keyboard
    // focus and pointers must not reach it: a screen reader would otherwise
    // keep its focus on the covered screen and read or activate it.
    return Stack(
      fit: StackFit.expand,
      children: [
        ExcludeSemantics(
          excluding: visible,
          child: ExcludeFocus(
            excluding: visible,
            child: IgnorePointer(ignoring: visible, child: widget.child),
          ),
        ),
        if (visible)
          Positioned.fill(child: SyncKeepAwakePrivacyLockScreen(mode: mode)),
      ],
    );
  }

  @override
  void dispose() {
    _lifecycleListener?.dispose();
    _idleTimer?.cancel();
    super.dispose();
  }

  void _handleLifecycleBackground() {
    if (!_isInForeground) return;
    _isInForeground = false;
    _idleTimer?.cancel();
    _idleTimer = null;
  }

  void _handleLifecycleResume() {
    if (_isInForeground) return;
    _isInForeground = true;
    // Returning to the app is an explicit user interaction. Reset the idle
    // window before the provider rebuild rearms the timer so time spent while
    // the app was not visible never causes an immediate privacy lock.
    ref.read(syncKeepAwakeInteractionProvider.notifier).markInteraction();
  }

  void _syncIdleTimer({
    required bool active,
    required SyncKeepAwakeInteractionState interaction,
    required bool visible,
  }) {
    if (!_isInForeground || !active) {
      _idleTimer?.cancel();
      _idleTimer = null;
      if (visible) return;
      _clearAfterFrameIfInactive();
      return;
    }

    if (visible) {
      _idleTimer?.cancel();
      _idleTimer = null;
      return;
    }

    final remaining =
        widget.idleTimeout - interaction.idleDuration(DateTime.now());
    _idleTimer?.cancel();
    _idleTimer = Timer(
      remaining <= Duration.zero ? Duration.zero : remaining,
      () => _lockIfStillIdle(interaction.revision),
    );
  }

  void _lockIfStillIdle(int expectedRevision) {
    if (!mounted) return;
    if (!_isInForeground) return;
    if (!ref.read(syncKeepAwakeActiveProvider)) return;
    if (ref.read(syncKeepAwakePrivacyLockProvider).isLocked) return;

    final interaction = ref.read(syncKeepAwakeInteractionProvider);
    if (interaction.revision != expectedRevision) {
      _syncIdleTimer(active: true, interaction: interaction, visible: false);
      return;
    }

    // The privacy overlay does not replace the underlying route. Dismiss its
    // input connection and native keyboard controls before covering the content.
    FocusManager.instance.primaryFocus?.unfocus();
    ref.read(syncKeepAwakePrivacyLockProvider.notifier).lock();
  }

  void _clearAfterFrameIfInactive() {
    if (_clearScheduled ||
        !ref.read(syncKeepAwakePrivacyLockProvider).isLocked) {
      return;
    }
    _clearScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _clearScheduled = false;
      if (!mounted || ref.read(syncKeepAwakeActiveProvider)) return;
      ref.read(syncKeepAwakePrivacyLockProvider.notifier).clear();
    });
  }
}

class SyncKeepAwakePrivacyLockScreen extends ConsumerStatefulWidget {
  const SyncKeepAwakePrivacyLockScreen({
    this.mode = SyncKeepAwakePrivacyLockMode.syncing,
    super.key,
  });

  final SyncKeepAwakePrivacyLockMode mode;

  static const _figmaReferenceHeight = 852.0;
  static const _shortScreenOuterMargin = 32.0;
  static const _logoTopGap = 110.0;
  static const _logoWidth = 106.0;
  static const _logoHeight = 40.0;
  static const _logoToRingGap = 81.0;
  static const _minimumLogoToRingGap = 48.0;
  static const _ringSize = 303.0;
  static const _ringToButtonGap = 129.0;
  static const _minimumRingToButtonGap = 48.0;
  static const _logoToDoneStatusGap = 156.0;
  static const _minimumLogoToDoneStatusGap = 48.0;
  static const _doneStatusHeight = 200.0;
  static const _doneStatusToButtonGap = 147.0;
  static const _minimumDoneStatusToButtonGap = 48.0;
  // Wide enough to keep "Vizor is syncing" on one line up to about 1.5x
  // text scale. The text is centered, so at 1.0x it sits where the 130px
  // Figma box puts it.
  static const _bodyWidth = 180.0;
  static const _slowdownWidth = 180.0;
  static const _doneBodyWidth = 200.0;

  @override
  ConsumerState<SyncKeepAwakePrivacyLockScreen> createState() =>
      _SyncKeepAwakePrivacyLockScreenState();
}

class _SyncKeepAwakePrivacyLockScreenState
    extends ConsumerState<SyncKeepAwakePrivacyLockScreen> {
  var _showPasscode = false;
  var _passcodeEntry = '';
  var _submittingPasscode = false;
  var _unlockAttemptInFlight = false;
  String Function(AppLocalizations)? _passcodeError;
  late final VoidCallback _detachBackHandler;

  @override
  void initState() {
    super.initState();
    _detachBackHandler = ref
        .read(syncKeepAwakePrivacyLockBackProvider)
        .attach(_handleSystemBack);
  }

  void _handleSystemBack() {
    if (_submittingPasscode || _unlockAttemptInFlight || !_showPasscode) return;
    _returnToStatusScreen();
  }

  @override
  void dispose() {
    _detachBackHandler();
    super.dispose();
  }

  @override
  void didUpdateWidget(SyncKeepAwakePrivacyLockScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.mode == SyncKeepAwakePrivacyLockMode.hidden && _showPasscode) {
      _resetPasscodePrompt();
    }
  }

  void _openPasscodePrompt({String? error}) {
    setState(() {
      _showPasscode = true;
      _passcodeEntry = '';
      _passcodeError = error == null ? null : (_) => error;
      _submittingPasscode = false;
      _unlockAttemptInFlight = false;
    });
  }

  void _returnToStatusScreen() {
    if (_submittingPasscode) return;
    setState(_resetPasscodePrompt);
  }

  void _resetPasscodePrompt() {
    _showPasscode = false;
    _passcodeEntry = '';
    _passcodeError = null;
    _submittingPasscode = false;
    _unlockAttemptInFlight = false;
  }

  void _onPasscodeDigit(int digit) {
    if (_submittingPasscode || _passcodeEntry.length >= kMobilePasscodeLength) {
      return;
    }
    setState(() {
      _passcodeEntry += '$digit';
      _passcodeError = null;
    });
    if (_passcodeEntry.length == kMobilePasscodeLength) {
      unawaited(_submitPasscode());
    }
  }

  void _onPasscodeBackspace() {
    if (_submittingPasscode || _passcodeEntry.isEmpty) return;
    setState(() {
      _passcodeEntry = _passcodeEntry.substring(0, _passcodeEntry.length - 1);
      _passcodeError = null;
    });
  }

  Future<void> _submitPasscode() async {
    if (_submittingPasscode) return;
    await _confirmPasscode(_passcodeEntry);
  }

  Future<void> _unlockOrPromptPasscode() async {
    if (_submittingPasscode || _unlockAttemptInFlight) return;

    setState(() {
      _unlockAttemptInFlight = true;
      _passcodeError = null;
    });

    final BiometricUnlockState biometric;
    try {
      biometric = await ref.read(biometricUnlockProvider.future);
    } catch (_) {
      if (mounted) _openPasscodePrompt();
      return;
    }
    if (!mounted) return;

    if (!biometric.usable) {
      _openPasscodePrompt();
      return;
    }

    final wasEnabled = biometric.enabled;
    final passcode = await ref
        .read(biometricUnlockProvider.notifier)
        .readPasscode(reason: context.l10n.commonUnlockVizor);
    if (!mounted) return;

    if (passcode == null) {
      final now = ref.read(biometricUnlockProvider).value;
      final error = wasEnabled && now != null && !now.enabled
          ? biometric.availability.kind.changedMessage(context.l10n)
          : null;
      _openPasscodePrompt(error: error);
      return;
    }

    await _confirmPasscode(passcode);
  }

  Future<void> _confirmPasscode(String passcode) async {
    setState(() {
      _submittingPasscode = true;
      _passcodeError = null;
    });

    var confirmed = false;
    try {
      confirmed = await ref
          .read(appSecurityProvider.notifier)
          .confirmPassword(passcode);
    } catch (_) {
      confirmed = false;
    }
    if (!mounted) return;

    if (confirmed) {
      final authenticatedSession = ref.read(appSecurityProvider);
      await ref.read(hideBalanceOnUnlockActionProvider)();
      if (!mounted) return;
      if (!authenticatedSession.isUnlocked ||
          !identical(authenticatedSession, ref.read(appSecurityProvider))) {
        setState(() {
          _submittingPasscode = false;
          _unlockAttemptInFlight = false;
          _passcodeEntry = '';
        });
        return;
      }
      ref.read(syncKeepAwakePrivacyLockProvider.notifier).unlock();
      unawaited(AppHaptics.accessGranted());
      return;
    }

    unawaited(AppHaptics.error());
    setState(() {
      _submittingPasscode = false;
      _unlockAttemptInFlight = false;
      _showPasscode = true;
      _passcodeEntry = '';
      _passcodeError = (l10n) => l10n.passcodeIncorrect;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_showPasscode) {
      return _SyncKeepAwakePasscodeConfirmScreen(
        mode: widget.mode,
        entryLength: _passcodeEntry.length,
        error: _passcodeError?.call(context.l10n),
        submitting: _submittingPasscode,
        onBack: _returnToStatusScreen,
        onDigit: _onPasscodeDigit,
        onBackspace: _onPasscodeBackspace,
      );
    }

    return _SyncKeepAwakeStatusScreen(
      mode: widget.mode,
      onUnlockPressed: _unlockAttemptInFlight || _submittingPasscode
          ? null
          : () => unawaited(_unlockOrPromptPasscode()),
    );
  }
}

class _SyncKeepAwakeStatusScreen extends ConsumerWidget {
  const _SyncKeepAwakeStatusScreen({
    required this.mode,
    required this.onUnlockPressed,
  });

  final SyncKeepAwakePrivacyLockMode mode;
  final VoidCallback? onUnlockPressed;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.colors;
    final biometric =
        ref.watch(biometricUnlockProvider).value ??
        BiometricUnlockState.initial;
    final l10n = context.l10n;
    final main = switch (mode) {
      SyncKeepAwakePrivacyLockMode.done => const _SyncKeepAwakeDoneLockup(),
      SyncKeepAwakePrivacyLockMode.partial => _SyncKeepAwakeStatusLockup(
        iconName: AppIcons.warning,
        iconKey: const ValueKey('sync_keep_awake_privacy_partial'),
        title: l10n.syncPartiallySynced,
        body: l10n.syncPaymentWarning,
        success: false,
      ),
      SyncKeepAwakePrivacyLockMode.checking =>
        const _SyncKeepAwakeDisplayProgressLockup(checking: true),
      SyncKeepAwakePrivacyLockMode.interrupted => _SyncKeepAwakeStatusLockup(
        iconName: AppIcons.warning,
        iconKey: const ValueKey('sync_keep_awake_privacy_interrupted_warning'),
        title: l10n.lockSyncPausedTitle,
        body: l10n.lockUnlockToContinuePausedBody,
        success: false,
      ),
      SyncKeepAwakePrivacyLockMode.hidden ||
      SyncKeepAwakePrivacyLockMode.syncing =>
        const _SyncKeepAwakeDisplayProgressLockup(),
    };
    final semanticsLabel = switch (mode) {
      SyncKeepAwakePrivacyLockMode.done => l10n.syncVizorSynced,
      SyncKeepAwakePrivacyLockMode.partial => l10n.syncPartiallySynced,
      SyncKeepAwakePrivacyLockMode.checking => l10n.syncCheckingBalance,
      SyncKeepAwakePrivacyLockMode.interrupted => l10n.lockSyncPausedSemantics,
      SyncKeepAwakePrivacyLockMode.hidden ||
      SyncKeepAwakePrivacyLockMode.syncing => l10n.lockSyncingMessage,
    };

    return Material(
      color: colors.background.window,
      child: Semantics(
        scopesRoute: true,
        namesRoute: true,
        explicitChildNodes: true,
        label: semanticsLabel,
        child: SafeArea(
          bottom: false,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final layout = _resolveVerticalLayout(
                availableHeight: constraints.maxHeight,
                screenHeight: MediaQuery.sizeOf(context).height,
                mode: mode,
              );
              return Column(
                children: [
                  SizedBox(height: layout.topGap),
                  const VizorWordmark(
                    key: ValueKey('sync_keep_awake_privacy_logo'),
                    width: SyncKeepAwakePrivacyLockScreen._logoWidth,
                    height: SyncKeepAwakePrivacyLockScreen._logoHeight,
                  ),
                  SizedBox(height: layout.logoToMainGap),
                  main,
                  SizedBox(height: layout.mainToButtonGap),
                  AppButton(
                    key: const ValueKey(
                      'sync_keep_awake_privacy_unlock_button',
                    ),
                    onPressed: onUnlockPressed,
                    leading: _SyncKeepAwakeUnlockIcon(biometric: biometric),
                    minWidth: 165,
                    child: Text(l10n.commonUnlockVizor),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  _SyncKeepAwakeVerticalLayout _resolveVerticalLayout({
    required double availableHeight,
    required double screenHeight,
    required SyncKeepAwakePrivacyLockMode mode,
  }) {
    final spec = _SyncKeepAwakeLayoutSpec.forMode(mode);
    if (screenHeight >= SyncKeepAwakePrivacyLockScreen._figmaReferenceHeight) {
      return _SyncKeepAwakeVerticalLayout(
        topGap: SyncKeepAwakePrivacyLockScreen._logoTopGap,
        logoToMainGap: spec.logoToMainGap,
        mainToButtonGap: spec.mainToButtonGap,
      );
    }

    var logoToMainGap = spec.logoToMainGap;
    var mainToButtonGap = spec.mainToButtonGap;
    final targetStackHeight = math.max(
      spec.minimumStackHeight,
      availableHeight -
          (SyncKeepAwakePrivacyLockScreen._shortScreenOuterMargin * 2),
    );
    final reduction = math.min(
      spec.stackHeight - targetStackHeight,
      (spec.logoToMainGap - spec.minimumLogoToMainGap) +
          (spec.mainToButtonGap - spec.minimumMainToButtonGap),
    );

    if (reduction > 0) {
      final logoReducible = spec.logoToMainGap - spec.minimumLogoToMainGap;
      final buttonReducible =
          spec.mainToButtonGap - spec.minimumMainToButtonGap;
      final totalReducible = logoReducible + buttonReducible;
      logoToMainGap -= reduction * logoReducible / totalReducible;
      mainToButtonGap -= reduction * buttonReducible / totalReducible;
    }

    final stackHeight =
        SyncKeepAwakePrivacyLockScreen._logoHeight +
        logoToMainGap +
        spec.mainHeight +
        mainToButtonGap +
        AppButtonSizingMobile.largeHeight;

    return _SyncKeepAwakeVerticalLayout(
      topGap: math.max(0, (availableHeight - stackHeight) / 2),
      logoToMainGap: logoToMainGap,
      mainToButtonGap: mainToButtonGap,
    );
  }
}

class _SyncKeepAwakeLayoutSpec {
  const _SyncKeepAwakeLayoutSpec({
    required this.logoToMainGap,
    required this.minimumLogoToMainGap,
    required this.mainHeight,
    required this.mainToButtonGap,
    required this.minimumMainToButtonGap,
  });

  final double logoToMainGap;
  final double minimumLogoToMainGap;
  final double mainHeight;
  final double mainToButtonGap;
  final double minimumMainToButtonGap;

  double get stackHeight =>
      SyncKeepAwakePrivacyLockScreen._logoHeight +
      logoToMainGap +
      mainHeight +
      mainToButtonGap +
      AppButtonSizingMobile.largeHeight;

  double get minimumStackHeight =>
      SyncKeepAwakePrivacyLockScreen._logoHeight +
      minimumLogoToMainGap +
      mainHeight +
      minimumMainToButtonGap +
      AppButtonSizingMobile.largeHeight;

  factory _SyncKeepAwakeLayoutSpec.forMode(SyncKeepAwakePrivacyLockMode mode) {
    if (mode == SyncKeepAwakePrivacyLockMode.done ||
        mode == SyncKeepAwakePrivacyLockMode.partial ||
        mode == SyncKeepAwakePrivacyLockMode.interrupted) {
      return const _SyncKeepAwakeLayoutSpec(
        logoToMainGap: SyncKeepAwakePrivacyLockScreen._logoToDoneStatusGap,
        minimumLogoToMainGap:
            SyncKeepAwakePrivacyLockScreen._minimumLogoToDoneStatusGap,
        mainHeight: SyncKeepAwakePrivacyLockScreen._doneStatusHeight,
        mainToButtonGap: SyncKeepAwakePrivacyLockScreen._doneStatusToButtonGap,
        minimumMainToButtonGap:
            SyncKeepAwakePrivacyLockScreen._minimumDoneStatusToButtonGap,
      );
    }
    return const _SyncKeepAwakeLayoutSpec(
      logoToMainGap: SyncKeepAwakePrivacyLockScreen._logoToRingGap,
      minimumLogoToMainGap:
          SyncKeepAwakePrivacyLockScreen._minimumLogoToRingGap,
      mainHeight: SyncKeepAwakePrivacyLockScreen._ringSize,
      mainToButtonGap: SyncKeepAwakePrivacyLockScreen._ringToButtonGap,
      minimumMainToButtonGap:
          SyncKeepAwakePrivacyLockScreen._minimumRingToButtonGap,
    );
  }
}

class _SyncKeepAwakeUnlockIcon extends StatelessWidget {
  const _SyncKeepAwakeUnlockIcon({required this.biometric});

  final BiometricUnlockState biometric;

  @override
  Widget build(BuildContext context) {
    if (!biometric.usable) return const AppIcon(AppIcons.unlock);

    return BiometricIcon(kind: biometric.availability.kind);
  }
}

class _SyncKeepAwakeVerticalLayout {
  const _SyncKeepAwakeVerticalLayout({
    required this.topGap,
    required this.logoToMainGap,
    required this.mainToButtonGap,
  });

  final double topGap;
  final double logoToMainGap;
  final double mainToButtonGap;
}

class _SyncKeepAwakePasscodeConfirmScreen extends StatelessWidget {
  const _SyncKeepAwakePasscodeConfirmScreen({
    required this.mode,
    required this.entryLength,
    required this.submitting,
    required this.onBack,
    required this.onDigit,
    required this.onBackspace,
    this.error,
  });

  final SyncKeepAwakePrivacyLockMode mode;
  final int entryLength;
  final bool submitting;
  final VoidCallback onBack;
  final ValueChanged<int> onDigit;
  final VoidCallback onBackspace;
  final String? error;

  static const _topNavHeight = 74.0;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Material(
      key: const ValueKey('sync_keep_awake_privacy_passcode_screen'),
      color: colors.background.window,
      child: Semantics(
        scopesRoute: true,
        namesRoute: true,
        explicitChildNodes: true,
        label: context.l10n.lockConfirmPasscodeSemantics,
        child: SafeArea(
          child: Column(
            children: [
              Consumer(
                builder: (context, ref, _) {
                  final (title, titleSemanticsLabel) = _titleForMode(
                    context.l10n,
                    mode == SyncKeepAwakePrivacyLockMode.syncing ||
                            mode == SyncKeepAwakePrivacyLockMode.hidden
                        ? ref.watch(syncDisplayWholePercentageProvider)
                        : 0,
                  );
                  return MobileTopNav.back(
                    title: title,
                    titleSemanticsLabel: titleSemanticsLabel,
                    titleStyle: withTabularFigures(
                      AppTypography.bodyMediumStrong,
                    ).copyWith(color: colors.text.accent),
                    height: _topNavHeight,
                    onBack: submitting ? null : onBack,
                  );
                },
              ),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final compact = constraints.maxHeight < 640;
                    final verticalPadding = compact
                        ? AppSpacing.s
                        : AppSpacing.md;
                    final topGap = compact ? 0.0 : AppSpacing.md;
                    final sectionGap = compact ? AppSpacing.xs : AppSpacing.md;

                    return AdaptivePasscodeLayout(
                      title: context.l10n.commonWelcomeBack,
                      subtitle: _bodyForMode(context.l10n),
                      prompt: PasscodePromptField(
                        length: kMobilePasscodeLength,
                        filled: entryLength,
                        error: error,
                        minGap: 0,
                      ),
                      keypad: PasscodeNumpad(
                        onDigit: onDigit,
                        onBackspace: onBackspace,
                        canDelete: entryLength > 0,
                        enabled: !submitting,
                      ),
                      legacyPadding: EdgeInsets.symmetric(
                        horizontal: kMobilePageMargin,
                        vertical: verticalPadding,
                      ),
                      legacySpacing: topGap + AppSpacing.s + sectionGap * 2,
                      legacyCentersPrompt: false,
                      legacyKeypadGap: sectionGap,
                      legacy: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: kMobilePageMargin,
                          vertical: verticalPadding,
                        ),
                        child: Column(
                          children: [
                            SizedBox(height: topGap),
                            Text(
                              context.l10n.commonWelcomeBack,
                              textAlign: TextAlign.center,
                              style: AppTypography.displayLarge.copyWith(
                                color: colors.text.accent,
                              ),
                            ),
                            const SizedBox(height: AppSpacing.s),
                            Text(
                              _bodyForMode(context.l10n),
                              textAlign: TextAlign.center,
                              style: AppTypography.bodyMediumStrong.copyWith(
                                color: colors.text.primary,
                              ),
                            ),
                            SizedBox(height: sectionGap),
                            SizedBox(
                              height: kPasscodePromptDigitsHeight,
                              child: PasscodePromptField(
                                length: kMobilePasscodeLength,
                                filled: entryLength,
                                error: error,
                                minGap: 0,
                              ),
                            ),
                            SizedBox(height: sectionGap),
                            PasscodeNumpad(
                              onDigit: onDigit,
                              onBackspace: onBackspace,
                              canDelete: entryLength > 0,
                              enabled: !submitting,
                            ),
                            const Spacer(),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// The title and what a screen reader announces for it.
  (String, String?) _titleForMode(
    AppLocalizations l10n,
    int displayWholePercentage,
  ) {
    return switch (mode) {
      SyncKeepAwakePrivacyLockMode.done => (l10n.syncSynced, null),
      SyncKeepAwakePrivacyLockMode.partial => (l10n.syncPartiallySynced, null),
      SyncKeepAwakePrivacyLockMode.checking => (l10n.syncCheckingBalance, null),
      SyncKeepAwakePrivacyLockMode.interrupted => (
        l10n.lockSyncPausedTitle,
        null,
      ),
      SyncKeepAwakePrivacyLockMode.hidden ||
      SyncKeepAwakePrivacyLockMode.syncing => (
        formatSyncProgressLabel(
          l10n,
          displayWholePercentage,
          isChecking: false,
        ),
        formatSyncProgressSemanticsLabel(
          l10n,
          displayWholePercentage,
          isChecking: false,
        ),
      ),
    };
  }

  String _bodyForMode(AppLocalizations l10n) {
    if (submitting) return l10n.lockCheckingPasscode;
    return switch (mode) {
      SyncKeepAwakePrivacyLockMode.done => l10n.lockBodySynced,
      SyncKeepAwakePrivacyLockMode.partial => l10n.syncPaymentWarning,
      SyncKeepAwakePrivacyLockMode.checking => l10n.lockUnlockToContinue,
      SyncKeepAwakePrivacyLockMode.interrupted => l10n.lockBodyPaused,
      SyncKeepAwakePrivacyLockMode.hidden ||
      SyncKeepAwakePrivacyLockMode.syncing => l10n.lockUnlockToContinue,
    };
  }
}

/// "Sync Complete". While a catch-up runs beneath it (a short catch-up, or
/// one held past the short limits), the subtitle says new blocks are
/// syncing, in the same slot.
class _SyncKeepAwakeDoneLockup extends ConsumerWidget {
  const _SyncKeepAwakeDoneLockup();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final catchingUp = ref.watch(syncKeepAwakeCompleteThroughCatchUpProvider);
    final l10n = context.l10n;
    return _SyncKeepAwakeStatusLockup(
      iconName: AppIcons.checkCircle,
      iconKey: const ValueKey('sync_keep_awake_privacy_done_check'),
      title: l10n.lockSyncCompleteTitle,
      body: catchingUp
          ? l10n.lockSyncingNewBlocks
          : l10n.lockUnlockToContinueBody,
      bodySemanticsLabel: catchingUp
          ? l10n.lockSyncingNewBlocksSemantics
          : null,
      success: true,
    );
  }
}

class _SyncKeepAwakeStatusLockup extends StatelessWidget {
  const _SyncKeepAwakeStatusLockup({
    required this.iconName,
    required this.iconKey,
    required this.title,
    required this.body,
    required this.success,
    this.bodySemanticsLabel,
  });

  final String iconName;
  final Key iconKey;
  final String title;
  final String body;

  /// What a screen reader announces for [body]; the body itself when null.
  final String? bodySemanticsLabel;
  final bool success;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return SizedBox(
      height: SyncKeepAwakePrivacyLockScreen._doneStatusHeight,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: Center(
              child: AppIcon(
                iconName,
                key: iconKey,
                size: 40,
                color: success ? colors.sync.lightSuccess : colors.icon.warning,
              ),
            ),
          ),
          Positioned(
            top: 100,
            left: 0,
            right: 0,
            child: Text(
              title,
              textAlign: TextAlign.center,
              style: AppTypography.displayLarge.copyWith(
                color: colors.text.accent,
              ),
            ),
          ),
          Positioned(
            top: 150,
            left: 0,
            right: 0,
            child: Center(
              child: SizedBox(
                width: SyncKeepAwakePrivacyLockScreen._doneBodyWidth,
                child: Text(
                  body,
                  key: const ValueKey('sync_keep_awake_privacy_status_body'),
                  semanticsLabel: bodySemanticsLabel,
                  textAlign: TextAlign.center,
                  style: AppTypography.bodyMediumStrong.copyWith(
                    color: colors.text.primary,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SyncKeepAwakeDisplayProgressLockup extends ConsumerStatefulWidget {
  const _SyncKeepAwakeDisplayProgressLockup({this.checking = false});

  final bool checking;

  @override
  ConsumerState<_SyncKeepAwakeDisplayProgressLockup> createState() =>
      _SyncKeepAwakeDisplayProgressLockupState();
}

const _progressAnimationDuration = Duration(milliseconds: 420);

class _SyncKeepAwakeDisplayProgressLockupState
    extends ConsumerState<_SyncKeepAwakeDisplayProgressLockup> {
  // The scan may end mid-tween. Hand off the last displayed frame, not the
  // provider's next target (which may already be 100%).
  _SyncKeepAwakeProgressLabel? _lastScan;

  @override
  Widget build(BuildContext context) {
    if (widget.checking) return _SyncKeepAwakeBalanceCheck(from: _lastScan);

    final colors = context.colors;
    final target = ref.watch(syncDisplayPercentageProvider).clamp(0.0, 1.0);
    final slowdown = ref.watch(syncScanSlowdownProvider);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return SizedBox.square(
      dimension: SyncKeepAwakePrivacyLockScreen._ringSize,
      child: TweenAnimationBuilder<double>(
        tween: Tween<double>(begin: target, end: target),
        duration: reduceMotion ? Duration.zero : _progressAnimationDuration,
        curve: Curves.easeOutCubic,
        builder: (context, progress, _) {
          final label = _SyncKeepAwakeProgressLabel(
            progress: progress,
            slowdown: slowdown,
          );
          _lastScan = label;
          return CustomPaint(
            painter: _SyncKeepAwakeSegmentedRingPainter(
              progress: progress,
              trackColor: colors.background.raised,
              progressColor: colors.sync.lightSuccess,
            ),
            child: label,
          );
        },
      ),
    );
  }
}

class _SyncKeepAwakeBalanceCheck extends StatefulWidget {
  const _SyncKeepAwakeBalanceCheck({required this.from});

  // Null when the lock opens directly on a balance check.
  final _SyncKeepAwakeProgressLabel? from;

  @override
  State<_SyncKeepAwakeBalanceCheck> createState() =>
      _SyncKeepAwakeBalanceCheckState();
}

class _SyncKeepAwakeBalanceCheckState extends State<_SyncKeepAwakeBalanceCheck>
    with SingleTickerProviderStateMixin {
  // Only the painter listens to the ongoing sweep. Keep elapsed time across
  // turns so the trail grows once, and across Reduce Motion changes.
  final _elapsed = ValueNotifier(Duration.zero);
  Duration _offset = Duration.zero;
  bool _skipHandoff = false;
  late final _ticker = createTicker(_tick);

  void _tick(Duration time) {
    final fading = _fadingLabel;
    _elapsed.value = _offset + time;
    // After the text transition only the ring needs repainting.
    if (fading) setState(() {});
  }

  bool get _fadingLabel =>
      widget.from != null &&
      !_skipHandoff &&
      _elapsed.value < const Duration(milliseconds: 272);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _ticker.stop();
      // Skip the outgoing percentage permanently. A lock opened with
      // Reduce Motion already enabled shows a static, fully grown trail.
      _skipHandoff = true;
      if (_elapsed.value == Duration.zero) {
        _elapsed.value = const Duration(seconds: 1);
      }
    } else if (!_ticker.isActive) {
      _offset = _elapsed.value;
      _ticker.start();
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    _elapsed.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final from = widget.from;
    final ms = _elapsed.value.inMicroseconds / 1000;
    final label = SizedBox(
      width: 206,
      height: 108,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          context.l10n.lockCheckingBalance('\n'),
          semanticsLabel: context.l10n.syncCheckingBalance,
          softWrap: false,
          textAlign: TextAlign.center,
          style: AppTypography.displayLarge.copyWith(color: colors.text.accent),
        ),
      ),
    );
    return SizedBox.square(
      dimension: SyncKeepAwakePrivacyLockScreen._ringSize,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(
            child: RepaintBoundary(
              child: CustomPaint(
                key: const ValueKey('sync_keep_awake_privacy_checking'),
                painter: _SyncKeepAwakeSegmentedRingPainter(
                  progress: from?.progress,
                  checkingElapsed: _elapsed,
                  skipHandoff: _skipHandoff,
                  trackColor: colors.background.raised,
                  progressColor: colors.sync.lightSuccess,
                ),
              ),
            ),
          ),
          if (_fadingLabel && ms < 108)
            Positioned.fill(
              child: ExcludeSemantics(
                child: Opacity(
                  opacity: 1 - Curves.easeInOut.transform(ms / 108),
                  child: from,
                ),
              ),
            ),
          if (_fadingLabel)
            Opacity(
              opacity: Curves.easeOutCubic.transform(
                ((ms - 92) / 180).clamp(0.0, 1.0),
              ),
              alwaysIncludeSemantics: true,
              child: label,
            )
          else
            label,
        ],
      ),
    );
  }
}

class _SyncKeepAwakeProgressLabel extends StatelessWidget {
  const _SyncKeepAwakeProgressLabel({required this.progress, this.slowdown});

  /// Where the number's line starts inside the ring (Figma).
  static const _numberTop = 118.0;

  /// Where the default layout's two-line slowdown note ends. A larger text
  /// scale raises the text instead of taking it lower, into the ring's ticks.
  static const _textBottom = 240.0;
  static const _numberToBodyGap = 12.0;
  static const _bodyToSlowdownGap = 4.0;

  final double progress;
  final SyncScanSlowdown? slowdown;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final slowdown = this.slowdown;
    return CustomSingleChildLayout(
      delegate: const _SyncKeepAwakeLockupTextLayout(),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '${formatSyncStatusPercentage(progress)}%',
            key: const ValueKey('sync_keep_awake_privacy_number'),
            textAlign: TextAlign.center,
            maxLines: 1,
            softWrap: false,
            style: withTabularFigures(
              AppTypography.displayLarge,
            ).copyWith(color: colors.text.accent),
          ),
          const SizedBox(height: _numberToBodyGap),
          SizedBox(
            width: SyncKeepAwakePrivacyLockScreen._bodyWidth,
            child: Text(
              context.l10n.lockSyncingMessage,
              textAlign: TextAlign.center,
              style: AppTypography.bodyMediumStrong.copyWith(
                color: colors.text.primary,
              ),
            ),
          ),
          if (slowdown != null) ...[
            const SizedBox(height: _bodyToSlowdownGap),
            SizedBox(
              width: SyncKeepAwakePrivacyLockScreen._slowdownWidth,
              child: Text(
                _slowdownMessage(context.l10n, slowdown),
                key: const ValueKey('sync_keep_awake_privacy_slowdown'),
                textAlign: TextAlign.center,
                style: AppTypography.bodySmall.copyWith(
                  color: colors.text.secondary,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Places the lockup's text at its Figma position, raised as far as a larger
/// text scale would take it below [_SyncKeepAwakeProgressLabel._textBottom].
class _SyncKeepAwakeLockupTextLayout extends SingleChildLayoutDelegate {
  const _SyncKeepAwakeLockupTextLayout();

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.tightFor(width: constraints.maxWidth);

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final top = math.min(
      _SyncKeepAwakeProgressLabel._numberTop,
      _SyncKeepAwakeProgressLabel._textBottom - childSize.height,
    );
    return Offset(0, math.max(0, top));
  }

  @override
  bool shouldRelayout(_SyncKeepAwakeLockupTextLayout oldDelegate) => false;
}

/// Why sync is slower. Power saving says how to speed up again, naming Low
/// Power Mode on iOS and power saving in general on Android, whose setting
/// name varies by maker (Battery Saver, Power saving).
String _slowdownMessage(AppLocalizations l10n, SyncScanSlowdown slowdown) =>
    switch (slowdown) {
      SyncScanSlowdown.heat => l10n.lockSyncSlowedHeat,
      SyncScanSlowdown.powerSaving =>
        defaultTargetPlatform == TargetPlatform.iOS
            ? l10n.lockSyncSlowedLowPowerMode
            : l10n.lockSyncSlowedPowerSaving,
    };

/// Tick distances are measured along the fixed ring, clockwise from 12 o'clock.
class _BalanceSweep {
  _BalanceSweep(double? start, Duration elapsed, {required bool skipHandoff}) {
    final ms = elapsed.inMicroseconds / 1000;
    // Let the scan label start fading, then accelerate for 200 ms to one
    // turn per 2.1 seconds. Integrate velocity so the head never jumps.
    final t = math.max(0.0, ms - 72);
    final travel = (t < 200 ? t * t / 400 : t - 100) * _segmentCount / 2100;
    final origin = start == null ? 0 : math.max(0, start.floor() - 1);
    head = origin + travel;
    // Include the starting tick. No trail behind it until the first lap.
    length = math.min(33.0, travel + 1);
    mix = start == null || skipHandoff
        ? 1
        : Curves.easeOutCubic.transform(
            (ms / _progressAnimationDuration.inMilliseconds).clamp(0.0, 1.0),
          );
  }

  late final double head;
  late final double length;
  late final double mix;

  double fill(int index, double previous) {
    // Five ticks ahead of the crest ease in. Ticks behind it fade out.
    final distance = (head - index + 5) % _segmentCount - 5;
    final brightness = distance < 0
        ? Curves.easeInOut.transform((distance + 5) / 5)
        : distance >= length
        ? 0.0
        : math.pow(1 - distance / length, 1.25).toDouble();
    return previous + (brightness - previous) * mix;
  }
}

const _segmentCount = 96;

class _SyncKeepAwakeSegmentedRingPainter extends CustomPainter {
  _SyncKeepAwakeSegmentedRingPainter({
    this.checkingElapsed,
    this.skipHandoff = false,
    required this.progress,
    required this.trackColor,
    required this.progressColor,
  }) : super(repaint: checkingElapsed);

  final ValueListenable<Duration>? checkingElapsed;
  final bool skipHandoff;
  final double? progress;
  final Color trackColor;
  final Color progressColor;

  @override
  void paint(Canvas canvas, Size size) {
    const progressTickLength = 28.0;
    const trackTickLength = 16.0;
    const strokeWidth = 2.5;
    final center = Offset(size.width / 2, size.height / 2);
    final tickCenterRadius =
        (size.shortestSide / 2) - (progressTickLength / 2) - 1;
    final scaledProgress = progress == null ? null : _segmentCount * progress!;
    final elapsed = checkingElapsed?.value;
    final sweep = elapsed == null
        ? null
        : _BalanceSweep(scaledProgress, elapsed, skipHandoff: skipHandoff);
    final trackPaint = Paint()
      ..color = trackColor
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;

    for (var index = 0; index < _segmentCount; index++) {
      final angle = (-math.pi / 2) + (math.pi * 2 * index / _segmentCount);
      final direction = Offset(math.cos(angle), math.sin(angle));
      final scanned = ((scaledProgress ?? 0.0) - index).clamp(0.0, 1.0);
      final segmentFill = sweep?.fill(index, scanned) ?? scanned;
      final tickLength =
          trackTickLength +
          ((progressTickLength - trackTickLength) * segmentFill);
      final tickCenter = center + direction * tickCenterRadius;
      final inner = tickCenter - (direction * tickLength / 2);
      final outer = tickCenter + (direction * tickLength / 2);
      final paint = trackPaint
        ..color = Color.lerp(trackColor, progressColor, segmentFill)!;

      canvas.drawLine(inner, outer, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _SyncKeepAwakeSegmentedRingPainter oldDelegate) {
    return oldDelegate.checkingElapsed != checkingElapsed ||
        oldDelegate.skipHandoff != skipHandoff ||
        oldDelegate.progress != progress ||
        oldDelegate.trackColor != trackColor ||
        oldDelegate.progressColor != progressColor;
  }
}
