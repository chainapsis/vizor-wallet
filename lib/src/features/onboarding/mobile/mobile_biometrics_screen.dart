import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/l10n/l10n.dart';
import 'mobile_onboarding_progress.dart';
import '../../../../main.dart' show log;
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/biometric_icon.dart';
import '../../../core/widgets/app_toast.dart';
import '../../../providers/app_security_provider.dart';
import '../../../providers/biometric_unlock_provider.dart';
import '../../../services/biometric_unlock.dart';
import 'mobile_onboarding_scaffold.dart';
import '../../payment_links/providers/gift_claim_flow_provider.dart';

/// Biometric unlock opt-in — Figma `Biometrics FaceID` /
/// `Biometrics` (4394:83068 / 4394:83378). Enabling writes
/// the passcode escrow behind the device's biometric set; the passcode
/// remains the credential either way. Devices without biometric
/// hardware skip straight home; an un-enrolled set keeps the screen
/// and enabling explains itself.
class MobileBiometricsScreen extends ConsumerStatefulWidget {
  const MobileBiometricsScreen({super.key});

  @override
  ConsumerState<MobileBiometricsScreen> createState() =>
      _MobileBiometricsScreenState();
}

class _MobileBiometricsScreenState
    extends ConsumerState<MobileBiometricsScreen> {
  var _enabling = false;
  var _skipped = false;

  @override
  void initState() {
    super.initState();
    // No biometric hardware at all → the opt-in question cannot be
    // answered on this device; continue straight home. (Enrollment
    // missing is different: the screen stays, since the user can
    // enroll in the device settings.)
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_skipWithoutHardware());
    });
  }

  Future<void> _skipWithoutHardware() async {
    final state = await ref.read(biometricUnlockProvider.future);
    if (!mounted || _skipped || state.availability.supported) return;
    _skipped = true;
    await _skip();
  }

  Future<void> _finish() async {
    await ref.read(appSecurityProvider.notifier).finishIosRecoveryBiometrics();
    if (!mounted) return;
    context.go(giftClaimSetupCompletionLocation(ref, otherwise: '/home'));
  }

  Future<void> _skip() async {
    if (_enabling) return;
    setState(() => _enabling = true);
    try {
      if (ref.read(appSecurityProvider).iosRecoveryBiometricsPending) {
        final biometric = await ref.read(biometricUnlockProvider.future);
        if (!mounted) return;
        if (biometric.enabled) {
          await ref.read(biometricUnlockProvider.notifier).disable();
        }
      }
      if (!mounted) return;
      await _finish();
    } catch (e, st) {
      log('MobileBiometrics._skip: ERROR: $e\n$st');
      if (!mounted) return;
      setState(() => _enabling = false);
      showAppToast(context, context.l10n.onboardingResumeSetupFailed);
    }
  }

  Future<void> _enable() async {
    if (_enabling) return;
    setState(() => _enabling = true);
    final l10n = context.l10n;
    var method = BiometricKind.none.inlineLabel(l10n);
    try {
      final state = await ref.read(biometricUnlockProvider.future);
      method = state.availability.kind.inlineLabel(l10n);
      if (!state.availability.usable) {
        if (!mounted) return;
        setState(() => _enabling = false);
        showAppToast(context, l10n.onboardingBiometricSetUpFirst(method));
        return;
      }
      final passcode = ref
          .read(appSecurityProvider.notifier)
          .requireSessionPasswordForNativeSecretUse();
      await ref.read(biometricUnlockProvider.notifier).enable(passcode);
      if (!mounted) return;
      await _finish();
    } catch (e, st) {
      log('MobileBiometrics._enable: ERROR: $e\n$st');
      if (!mounted) return;
      setState(() => _enabling = false);
      showAppToast(
        context,
        context.l10n.onboardingBiometricEnableFailed(method),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final biometric = ref.watch(biometricUnlockProvider).value;
    final kind = biometric?.availability.kind ?? BiometricKind.none;

    return MobileOnboardingStepScaffold(
      progress: OnboardingProgressPosition.accountReady.value,
      showBackButton: false,
      aboveTitle: _BiometricHero(kind: kind),
      // Line breaks match the Figma title/subtitle wraps.
      title: context.l10n.onboardingBiometricTitle(
        kind.onboardingTitleSuffix(context.l10n),
      ),
      subtitle: context.l10n.onboardingBiometricSubtitle,
      bottomArea: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppButton(
            key: const ValueKey('mobile_biometrics_enable'),
            expand: true,
            onPressed: _enabling || biometric == null
                ? null
                : () => unawaited(_enable()),
            leading: BiometricIcon(kind: kind),
            child: Text(kind.enableLabel(context.l10n)),
          ),
          const SizedBox(height: AppSpacing.s),
          AppButton(
            key: const ValueKey('mobile_biometrics_not_now'),
            variant: AppButtonVariant.ghost,
            expand: true,
            onPressed: _enabling ? null : () => unawaited(_skip()),
            child: Text(
              context.l10n.onboardingNotNow,
              style: AppTypography.labelLarge.copyWith(
                color: colors.text.primary,
              ),
            ),
          ),
        ],
      ),
      child: const SizedBox.shrink(),
    );
  }
}

class _BiometricHero extends StatelessWidget {
  const _BiometricHero({required this.kind});

  final BiometricKind kind;

  static const _frameHeight = 321.0;

  @override
  Widget build(BuildContext context) {
    if (kind == BiometricKind.none) {
      return const SizedBox(height: _frameHeight);
    }
    final isFingerprint =
        kind == BiometricKind.fingerprint || kind == BiometricKind.touchId;
    final assetName = isFingerprint
        ? 'assets/illustrations/biometrics_fingerprint_knight.webp'
        : 'assets/illustrations/biometrics_faceid_knight.webp';
    final imageHeight = isFingerprint ? 262.0 : 300.0;
    return SizedBox(
      height: _frameHeight,
      child: Center(
        child: Image.asset(assetName, height: imageHeight, fit: BoxFit.contain),
      ),
    );
  }
}
