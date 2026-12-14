import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/config/swap_feature_config.dart';
import 'package:zcash_wallet/src/core/config/swap_navigation_config.dart';
import 'package:zcash_wallet/src/core/layout/app_form_factor.dart';

void main() {
  test('only restricts explicitly opted-in non-debug iOS mobile builds', () {
    final cases = [
      (
        name: 'store release',
        force: true,
        debug: false,
        ios: true,
        mode: AppFormFactor.mobile,
        restricted: true,
      ),
      (
        name: 'debug despite force flag',
        force: true,
        debug: true,
        ios: true,
        mode: AppFormFactor.mobile,
        restricted: false,
      ),
      (
        name: 'internal release with flag off',
        force: false,
        debug: false,
        ios: true,
        mode: AppFormFactor.mobile,
        restricted: false,
      ),
      (
        name: 'Android',
        force: true,
        debug: false,
        ios: false,
        mode: AppFormFactor.mobile,
        restricted: false,
      ),
      (
        name: 'desktop',
        force: true,
        debug: false,
        ios: true,
        mode: AppFormFactor.desktop,
        restricted: false,
      ),
    ];
    for (final build in cases) {
      expect(
        shouldRestrictIosSwapNavigation(
          forceDisableDefine: build.force,
          isDebug: build.debug,
          isIOS: build.ios,
          formFactor: build.mode,
        ),
        build.restricted,
        reason: build.name,
      );
    }
  });

  for (final enabled in [false, true]) {
    for (final restricted in [false, true]) {
      test(
        'Swap navigation with network enabled=$enabled and iOS restriction=$restricted',
        () {
          final container = ProviderContainer(
            overrides: [
              swapFeatureEnabledProvider.overrideWithValue(enabled),
              iosSwapNavigationRestrictedProvider.overrideWithValue(restricted),
            ],
          );
          addTearDown(container.dispose);

          expect(
            container.read(swapNavigationVisibleProvider),
            enabled && !restricted,
          );
          expect(container.read(swapFeatureEnabledProvider), enabled);
        },
      );
    }
  }
}
