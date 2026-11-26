import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/navigation/app_route_predicates.dart';
import '../../../core/navigation/external_action_guard_provider.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/app_security_provider.dart';
import '../../../providers/router_refresh_provider.dart';
import '../../../providers/sync_provider.dart';
import '../../../providers/wallet_mutation_guard.dart';
import 'mobile_import_birthday_screen.dart';
import 'mobile_onboarding_progress.dart';
import 'mobile_onboarding_progress_scope.dart';
import 'mobile_passcode_screen.dart';

class MobileKeychainRecoveryScreen extends ConsumerStatefulWidget {
  const MobileKeychainRecoveryScreen({super.key});

  static const path = '/onboarding/keychain-recovery';

  @override
  ConsumerState<MobileKeychainRecoveryScreen> createState() =>
      _MobileKeychainRecoveryScreenState();
}

class _MobileKeychainRecoveryScreenState
    extends ConsumerState<MobileKeychainRecoveryScreen> {
  String? _verifiedPasscode;
  int? _birthdayHeight;
  int _attempt = 0;
  bool _restoring = false;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onHide: _expireVerification);
  }

  @override
  void dispose() {
    _verifiedPasscode = null;
    _lifecycle.dispose();
    super.dispose();
  }

  void _expireVerification() {
    setState(() {
      _attempt++;
      _verifiedPasscode = null;
      _birthdayHeight = null;
    });
    if (_restoring) ref.read(appSecurityProvider.notifier).lock();
  }

  Future<bool> _verifyPasscode(String passcode) async {
    final attempt = _attempt;
    final valid = await ref
        .read(appSecurityProvider.notifier)
        .confirmPassword(passcode);
    if (!mounted || attempt != _attempt || !valid) return false;
    setState(() => _verifiedPasscode = passcode);
    return true;
  }

  Future<void> _restore(String newPasscode) async {
    final passcode = _verifiedPasscode;
    final height = _birthdayHeight;
    if (passcode == null || height == null || _restoring) return;
    final lease = ref.read(externalActionGuardProvider.notifier).tryProtect();
    if (lease == null) return;

    setState(() => _restoring = true);
    final attempt = _attempt;
    final sync = ref.read(syncProvider.notifier);
    final router = GoRouter.of(context);
    final refresh = ref.read(routerRefreshProvider);
    try {
      await refresh.pauseWhile(() async {
        final restored = await runWithSyncPausedForAccountMutation(
          ref,
          () => ref
              .read(accountProvider.notifier)
              .recoverIosKeychainWallet(
                passcode: passcode,
                newPasscode: newPasscode,
                birthdayHeight: height,
                isCurrentRequest: () => mounted && _attempt == attempt,
                onDatabaseChanged: sync.clearCachedWalletDbPath,
              ),
        );
        if (!mounted) return;
        if (!restored) {
          _expireVerification();
          return;
        }
        final unlocked = ref.read(appSecurityProvider).isUnlocked;
        router.go(unlocked ? kMobileBiometricsPath : '/unlock');
      });
    } finally {
      lease.release();
      if (mounted) setState(() => _restoring = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final progress = MobileOnboardingProgressScope.of(context);
    if (_birthdayHeight != null || _restoring) {
      return MobilePasscodeScreen.confirmNew(
        key: const ValueKey('ios-recovery-new-passcode'),
        onConfirmed: _restore,
        onBack: () => setState(() => _birthdayHeight = null),
        position: progress.at(
          OnboardingFlow.keychainRecovery,
          OnboardingStage.passcode,
        ),
      );
    }
    if (_verifiedPasscode == null && !_restoring) {
      return MobilePasscodeScreen.verifyExisting(
        key: ValueKey(_attempt),
        verifyExisting: _verifyPasscode,
        position: progress.at(
          OnboardingFlow.keychainRecovery,
          OnboardingStage.verifyExistingPasscode,
        ),
      );
    }

    return PopScope<void>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_restoring) _expireVerification();
      },
      child: MobileImportBirthdayScreen.confirmHeight(
        onHeightConfirmed: (height) async {
          setState(() => _birthdayHeight = height);
        },
        onBack: _expireVerification,
        subtitle: context.l10n.onboardingKeychainBirthdaySubtitle,
        position: progress.at(
          OnboardingFlow.keychainRecovery,
          OnboardingStage.birthday,
        ),
      ),
    );
  }
}
