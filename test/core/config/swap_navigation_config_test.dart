import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/config/swap_feature_config.dart';
import 'package:zcash_wallet/src/core/config/swap_navigation_config.dart';
import 'package:zcash_wallet/src/core/layout/app_form_factor.dart';

void main() {
  test('allows exactly the requested 37 alpha-3 storefronts', () {
    final expected =
        ('USA BRA ARG PER BMU CYM VGB '
                'AUT BEL BGR HRV CYP CZE DNK EST FIN FRA DEU GRC IRL ITA LVA LTU '
                'LUX MLT NLD POL PRT ROU SVK SVN ESP SWE CHE GEO MNG NZL')
            .split(' ')
            .toSet();
    expect(expected, hasLength(37));
    expect(kIosSwapAllowedStorefronts, expected);
    for (final code in [
      'HUN',
      'GBR',
      'CAN',
      'JPN',
      'KOR',
      'SGP',
      'AUS',
      'HKG',
      'US',
      'usa',
      '',
      null,
    ]) {
      expect(
        kIosSwapAllowedStorefronts.contains(code),
        isFalse,
        reason: '$code',
      );
    }
  });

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

  test('unrestricted builds do not subscribe to StoreKit', () {
    final container = ProviderContainer(
      overrides: [
        swapFeatureEnabledProvider.overrideWithValue(true),
        iosSwapStorefrontRestrictionProvider.overrideWithValue(false),
        iosStorefrontCountryCodeProvider.overrideWith((ref) {
          fail('An unrestricted build must not query the storefront');
        }),
      ],
    );
    addTearDown(container.dispose);
    expect(container.read(swapNavigationVisibleProvider), isTrue);
  });

  test('network disable takes precedence without querying StoreKit', () {
    final container = ProviderContainer(
      overrides: [
        swapFeatureEnabledProvider.overrideWithValue(false),
        iosSwapStorefrontRestrictionProvider.overrideWithValue(true),
        iosStorefrontCountryCodeProvider.overrideWith((ref) {
          fail('A disabled network must not query the storefront');
        }),
      ],
    );
    addTearDown(container.dispose);
    expect(container.read(swapNavigationVisibleProvider), isFalse);
  });

  test(
    'loading, unknown and errors hide navigation; changes are live',
    () async {
      final countries = StreamController<String?>();
      final container = ProviderContainer(
        overrides: [
          swapFeatureEnabledProvider.overrideWithValue(true),
          iosSwapStorefrontRestrictionProvider.overrideWithValue(true),
          iosStorefrontCountryCodeProvider.overrideWith(
            (ref) => countries.stream,
          ),
        ],
      );
      final subscription = container.listen(
        swapNavigationVisibleProvider,
        (_, _) {},
      );
      addTearDown(() async {
        subscription.close();
        container.dispose();
        await countries.close();
      });
      expect(subscription.read(), isFalse);
      for (final code in kIosSwapAllowedStorefronts) {
        countries.add(code);
        await _flush();
        expect(subscription.read(), isTrue, reason: code);
      }
      for (final code in ['HUN', 'KOR', 'USA ', 'US', '', null]) {
        countries.add(code);
        await _flush();
        expect(subscription.read(), isFalse, reason: '$code');
      }
      countries.add('USA');
      await _flush();
      expect(subscription.read(), isTrue);
      countries.addError(StateError('Storefront unavailable'));
      await _flush();
      expect(subscription.read(), isFalse);
      // The country policy does not disable Pay, receipts or expired-swap retry.
      expect(container.read(swapFeatureEnabledProvider), isTrue);
      countries.add('NZL');
      await _flush();
      expect(subscription.read(), isTrue);
    },
  );

  test('a new lookup does not reuse the previous allowed country', () async {
    var requests = 0;
    final pending = StreamController<String?>();
    final container = ProviderContainer(
      overrides: [
        swapFeatureEnabledProvider.overrideWithValue(true),
        iosSwapStorefrontRestrictionProvider.overrideWithValue(true),
        iosStorefrontCountryCodeProvider.overrideWith((ref) {
          return requests++ == 0 ? Stream.value('USA') : pending.stream;
        }),
      ],
    );
    final subscription = container.listen(
      swapNavigationVisibleProvider,
      (_, _) {},
    );
    addTearDown(() async {
      subscription.close();
      container.dispose();
      await pending.close();
    });
    await _flush();
    expect(subscription.read(), isTrue);
    container.invalidate(iosStorefrontCountryCodeProvider);
    expect(subscription.read(), isFalse);
    pending.add(null);
    await _flush();
    expect(subscription.read(), isFalse);
  });
}

Future<void> _flush() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}
