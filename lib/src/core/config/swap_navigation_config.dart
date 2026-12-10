import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kDebugMode, visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/ios_storefront.dart';
import '../layout/app_form_factor.dart';
import 'swap_feature_config.dart';

const kVizorForceDisableIosMobileSwapEnvKey =
    'VIZOR_FORCE_DISABLE_IOS_MOBILE_SWAP';
const kVizorForceDisableIosMobileSwap = bool.fromEnvironment(
  kVizorForceDisableIosMobileSwapEnvKey,
  defaultValue: false,
);

/// StoreKit uses ISO 3166-1 alpha-3 codes. Hungary is deliberately excluded.
const kIosSwapAllowedStorefronts = <String>{
  'USA',
  'BRA',
  'ARG',
  'PER',
  'BMU',
  'CYM',
  'VGB',
  'AUT',
  'BEL',
  'BGR',
  'HRV',
  'CYP',
  'CZE',
  'DNK',
  'EST',
  'FIN',
  'FRA',
  'DEU',
  'GRC',
  'IRL',
  'ITA',
  'LVA',
  'LTU',
  'LUX',
  'MLT',
  'NLD',
  'POL',
  'PRT',
  'ROU',
  'SVK',
  'SVN',
  'ESP',
  'SWE',
  'CHE',
  'GEO',
  'MNG',
  'NZL',
};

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

final iosSwapStorefrontRestrictionProvider = Provider<bool>((ref) {
  return shouldRestrictIosSwapNavigation(
    forceDisableDefine: kVizorForceDisableIosMobileSwap,
    isDebug: kDebugMode,
    isIOS: Platform.isIOS,
    formFactor: kAppFormFactor,
  );
});

final iosStorefrontCountryCodeProvider = StreamProvider.autoDispose<String?>(
  (ref) => IosStorefront.changes,
);

/// Only controls the ordinary Swap navigation entries. Pay, activity receipts
/// and restarting an expired swap retain the existing network-only policy.
final swapNavigationVisibleProvider = Provider<bool>((ref) {
  if (!ref.watch(swapFeatureEnabledProvider)) return false;
  if (!ref.watch(iosSwapStorefrontRestrictionProvider)) return true;
  final storefront = ref.watch(iosStorefrontCountryCodeProvider);
  // Inspect the current state, without reusing previous data during a refresh.
  if (storefront.isLoading || storefront.hasError) return false;
  return kIosSwapAllowedStorefronts.contains(storefront.value);
});
