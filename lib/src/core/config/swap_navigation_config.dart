import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kDebugMode, visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../layout/app_form_factor.dart';
import 'swap_feature_config.dart';

const kVizorForceDisableIosMobileSwapEnvKey =
    'VIZOR_FORCE_DISABLE_IOS_MOBILE_SWAP';
const kVizorForceDisableIosMobileSwap = bool.fromEnvironment(
  kVizorForceDisableIosMobileSwapEnvKey,
  defaultValue: false,
);

@visibleForTesting
bool shouldRestrictIosSwapNavigation({
  required bool forceDisableDefine,
  required bool isDebug,
  required bool isIOS,
  required AppFormFactor formFactor,
}) =>
    forceDisableDefine &&
    !isDebug &&
    isIOS &&
    formFactor == AppFormFactor.mobile;

final iosSwapNavigationRestrictedProvider = Provider<bool>((ref) {
  return shouldRestrictIosSwapNavigation(
    forceDisableDefine: kVizorForceDisableIosMobileSwap,
    isDebug: kDebugMode,
    isIOS: Platform.isIOS,
    formFactor: kAppFormFactor,
  );
});

/// Only controls the ordinary Swap navigation entries. Pay, activity receipts
/// and restarting an expired swap retain the existing network-only policy.
final swapNavigationVisibleProvider = Provider<bool>(
  (ref) =>
      ref.watch(swapFeatureEnabledProvider) &&
      !ref.watch(iosSwapNavigationRestrictedProvider),
);
