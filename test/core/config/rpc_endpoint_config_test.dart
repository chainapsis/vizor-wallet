import 'dart:ui' show Locale;

import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/l10n/l10n.dart';

import '../../support/test_l10n.dart';

void main() {
  test(
    'birthday operator identity groups the fixed pool without suffix guesses',
    () {
      final candidates = automaticRpcEndpointCandidatesFor(
        defaultRpcEndpointConfig('main'),
      );
      expect(
        candidates
            .map((c) => automaticRpcEndpointOperatorForUrl(c.lightwalletdUrl))
            .toSet(),
        {'stardust', 'zec-rocks', 'zcash-labs'},
      );
      expect(
        automaticRpcEndpointOperatorForUrl('https://eu.zec.stardust.rest:443'),
        automaticRpcEndpointOperatorForUrl('https://kr.zec.stardust.rest:443'),
      );
      for (final url in [
        'https://zec.rocks.example:443',
        'https://unknown.zec.rocks:443',
        'https://custom.example:443',
      ]) {
        expect(automaticRpcEndpointOperatorForUrl(url), isNull);
      }
    },
  );

  test(
    'verification regions are explicit and global aliases remain unknown',
    () {
      final candidates = automaticRpcEndpointCandidatesFor(
        defaultRpcEndpointConfig('main'),
      );
      final regionalCounts = <String, Set<RpcEndpointVerificationRegion>>{};
      for (final candidate in candidates) {
        final url = candidate.normalizedLightwalletdUrl;
        final operator = automaticRpcEndpointOperatorForUrl(url)!;
        final region = rpcEndpointVerificationRegionForUrl(url);
        if (region != null) (regionalCounts[operator] ??= {}).add(region);
      }
      expect(regionalCounts['stardust'], hasLength(3));
      expect(regionalCounts['zec-rocks'], hasLength(4));
      expect(regionalCounts['zcash-labs'], hasLength(4));
      for (final url in [
        'https://zec.rocks:443',
        'https://rpc.fastz.cash:443',
        'https://eu.zec.rocks.example:443',
        'https://unknown.fastz.cash:443',
      ]) {
        expect(rpcEndpointVerificationRegionForUrl(url), isNull);
      }
      expect(
        rpcEndpointVerificationRegionForUrl('https://na.zec.rocks:443'),
        isNot(rpcEndpointVerificationRegionForUrl('https://sa.zec.rocks:443')),
      );
    },
  );

  group('normalizeRpcEndpointUrl', () {
    test('normalizes host and explicit port with an https scheme', () {
      expect(normalizeRpcEndpointUrl('zec.rocks:443'), 'https://zec.rocks:443');
      expect(
        normalizeRpcEndpointUrl('https://zec.rocks:443'),
        'https://zec.rocks:443',
      );
    });

    test('rejects missing ports unless default ports are allowed', () {
      expect(
        () => normalizeRpcEndpointUrl('zec.rocks'),
        throwsA(isA<FormatException>()),
      );
      expect(
        normalizeRpcEndpointUrl('zec.rocks', allowDefaultPort: true),
        'https://zec.rocks:443',
      );
    });

    test('rejects invalid ports and spaces', () {
      expect(
        () => normalizeRpcEndpointUrl('zec.rocks:70000'),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => normalizeRpcEndpointUrl('zec.rocks:abc'),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => normalizeRpcEndpointUrl('zec.rocks :443'),
        throwsA(isA<FormatException>()),
      );
    });

    test('rejects non-local http endpoints', () {
      expect(
        () => normalizeRpcEndpointUrl('http://zec.rocks:443'),
        throwsA(isA<FormatException>()),
      );
      expect(
        normalizeRpcEndpointUrl('http://127.0.0.1:9067'),
        'http://127.0.0.1:9067',
      );
    });

    test('allows Android emulator host as local http in debug mode', () {
      expect(
        normalizeRpcEndpointUrl('http://10.0.2.2:9067'),
        'http://10.0.2.2:9067',
      );
    });

    test('preserves bracketed IPv6 host formatting', () {
      expect(
        normalizeRpcEndpointUrl('https://[::1]:9067'),
        'https://[::1]:9067',
      );
    });
  });

  group('preset lookup', () {
    test('mainnet presets include the regional endpoint list', () {
      final urls = kMainnetRpcEndpointPresets
          .map((preset) => preset.url)
          .map((url) => normalizeRpcEndpointUrl(url, allowDefaultPort: true))
          .toSet();

      expect(urls, {
        'https://us.zec.stardust.rest:443',
        'https://eu.zec.stardust.rest:443',
        'https://zec.rocks:443',
        'https://na.zec.rocks:443',
        'https://sa.zec.rocks:443',
        'https://eu.zec.rocks:443',
        'https://kr.zec.stardust.rest:443',
        'https://ap.zec.rocks:443',
        'https://rpc.fastz.cash:443',
        'https://na.fastz.cash:443',
        'https://sa.fastz.cash:443',
        'https://eu.fastz.cash:443',
        'https://ap.fastz.cash:443',
        'https://z3.deepikaw.xyz:443',
        'https://zprivacy.online:443',
        'https://lwd.zcashexplorer.app:9067',
        'https://zero.zec.rocks:443',
        'https://shield.fastz.cash:443',
      });
      expect(urls, isNot(contains('https://eu2.zec.stardust.rest:443')));
      expect(urls, isNot(contains('https://jp.zec.stardust.rest:443')));
    });

    test('mainnet presets expose expected regions for endpoint selection', () {
      expect(
        findRpcEndpointPresetByUrl(
          'us.zec.stardust.rest:443',
          networkName: 'main',
        )?.region,
        RpcEndpointRegion.americas,
      );
      expect(
        findRpcEndpointPresetByUrl(
          'eu.zec.stardust.rest:443',
          networkName: 'main',
        )?.region,
        RpcEndpointRegion.europe,
      );
      expect(
        findRpcEndpointPresetByUrl(
          'kr.zec.stardust.rest:443',
          networkName: 'main',
        )?.region,
        RpcEndpointRegion.asiaPacific,
      );
      expect(
        findRpcEndpointPresetByUrl(
          'ap.zec.rocks:443',
          networkName: 'main',
        )?.region,
        RpcEndpointRegion.asiaPacific,
      );
      expect(
        findRpcEndpointPresetByUrl(
          'eu2.zec.stardust.rest:443',
          networkName: 'main',
        ),
        isNull,
      );
      expect(
        findRpcEndpointPresetByUrl(
          'jp.zec.stardust.rest:443',
          networkName: 'main',
        ),
        isNull,
      );
    });

    test('testnet presets use FastZ and its US East fallback', () {
      expect(
        ZcashNetwork.testnet.lightwalletdUrl,
        'https://testnet.fastz.cash:443',
      );
      final urls = kTestnetRpcEndpointPresets
          .map((preset) => preset.url)
          .map((url) => normalizeRpcEndpointUrl(url, allowDefaultPort: true))
          .toSet();

      expect(urls, {
        'https://testnet.fastz.cash:443',
        'https://use.testnet.fastz.cash:443',
      });
      expect(
        findRpcEndpointPresetByUrl(
          'use.testnet.fastz.cash:443',
          networkName: 'test',
        )?.id,
        'fastz-use-testnet',
      );
      expect(
        findRpcEndpointPresetById('test', 'mysideoftheweb-testnet'),
        isNull,
      );
    });

    test('matches normalized URLs within the requested network', () {
      final preset = findRpcEndpointPresetByUrl(
        'us.zec.stardust.rest',
        networkName: 'main',
      );

      expect(preset?.id, kManualUsRpcEndpointPresetId);
    });

    test('keeps the previous zec.rocks default as a selectable fallback', () {
      final preset = findRpcEndpointPresetByUrl(
        'zec.rocks',
        networkName: 'main',
      );

      expect(preset?.id, 'zec-rocks');
    });

    test('does not cross-match testnet URLs when mainnet is requested', () {
      final preset = findRpcEndpointPresetByUrl(
        'testnet.fastz.cash:443',
        networkName: 'main',
      );

      expect(preset, isNull);
    });

    test('includes a local regtest default preset', () {
      final defaultEndpoint = defaultRpcEndpointConfig('regtest');

      expect(defaultEndpoint.networkName, 'regtest');
      expect(defaultEndpoint.lightwalletdUrl, 'http://127.0.0.1:9067');
      expect(defaultEndpoint.presetId, 'default-regtest');
      expect(
        findRpcEndpointPresetByUrl(
          'http://127.0.0.1:9067',
          networkName: 'regtest',
        )?.id,
        'default-regtest',
      );
    });

    test('keeps a compatibility URL for the automatic mainnet default', () {
      final defaultEndpoint = defaultRpcEndpointConfig('main');

      expect(defaultEndpoint.networkName, 'main');
      expect(
        defaultEndpoint.lightwalletdUrl,
        'https://us.zec.stardust.rest:443',
      );
      expect(defaultEndpoint.presetId, kDefaultRpcEndpointPresetId);
    });

    test('resolves stored default preset to the current default URL', () {
      final config = resolveStoredRpcEndpointConfig(
        networkName: 'main',
        storedUrl: 'https://zec.rocks:443',
        storedPresetId: kDefaultRpcEndpointPresetId,
      );

      expect(config.lightwalletdUrl, 'https://us.zec.stardust.rest:443');
      expect(config.presetId, kDefaultRpcEndpointPresetId);
    });

    test('resolves stored non-default presets by preset id', () {
      final config = resolveStoredRpcEndpointConfig(
        networkName: 'main',
        storedUrl: 'https://us.zec.stardust.rest:443',
        storedPresetId: 'zec-rocks',
      );

      expect(config.lightwalletdUrl, 'https://zec.rocks:443');
      expect(config.presetId, 'zec-rocks');
    });

    test('moves previous Testnet preset selections to the NU8 endpoint', () {
      for (final (preset, url) in [
        ('default-testnet', 'https://testnet.zec.rocks:443'),
        ('mysideoftheweb-testnet', 'https://zcash.mysideoftheweb.com:19067'),
      ]) {
        final config = resolveStoredRpcEndpointConfig(
          networkName: 'test',
          storedUrl: url,
          storedPresetId: preset,
        );

        expect(config.lightwalletdUrl, 'https://testnet.fastz.cash:443');
        expect(config.presetId, 'default-testnet');
      }
    });

    test('preserves explicitly saved Custom Testnet URLs', () {
      for (final url in [
        'https://testnet.zec.rocks:443',
        'https://zcash.mysideoftheweb.com:19067',
        'https://custom.example:443',
      ]) {
        final config = resolveStoredRpcEndpointConfig(
          networkName: 'test',
          storedUrl: url,
          storedPresetId: kCustomRpcEndpointPresetId,
        );

        expect(config.lightwalletdUrl, url);
        expect(config.presetId, kCustomRpcEndpointPresetId);
        expect(fallbackRpcEndpointCandidatesFor(config), isEmpty);
      }
    });

    test('keeps stored custom endpoint URLs literal', () {
      final config = resolveStoredRpcEndpointConfig(
        networkName: 'main',
        storedUrl: 'https://example.com:443',
        storedPresetId: kCustomRpcEndpointPresetId,
      );

      expect(config.lightwalletdUrl, 'https://example.com:443');
      expect(config.presetId, kCustomRpcEndpointPresetId);
    });

    test('treats stored preset URLs without preset id as custom', () {
      final config = resolveStoredRpcEndpointConfig(
        networkName: 'main',
        storedUrl: defaultRpcEndpointConfig('main').lightwalletdUrl,
        storedPresetId: null,
      );

      expect(
        config.normalizedLightwalletdUrl,
        'https://us.zec.stardust.rest:443',
      );
      expect(config.presetId, kCustomRpcEndpointPresetId);
    });

    test(
      'resolves a removed built-in preset to the active network default',
      () {
        final mainnet = resolveStoredRpcEndpointConfig(
          networkName: 'main',
          storedUrl: 'https://eu2.zec.stardust.rest:443',
          storedPresetId: 'eu2-zec-stardust',
        );
        expect(mainnet.networkName, 'main');
        expect(mainnet.lightwalletdUrl, 'https://us.zec.stardust.rest:443');
        expect(mainnet.presetId, kDefaultRpcEndpointPresetId);
        expect(fallbackRpcEndpointCandidatesFor(mainnet), isNotEmpty);

        final japan = resolveStoredRpcEndpointConfig(
          networkName: 'main',
          storedUrl: 'jp.zec.stardust.rest:443',
          storedPresetId: 'jp-zec-stardust',
        );
        expect(japan.lightwalletdUrl, 'https://us.zec.stardust.rest:443');
        expect(japan.presetId, kDefaultRpcEndpointPresetId);

        final testnet = resolveStoredRpcEndpointConfig(
          networkName: 'test',
          storedUrl: 'https://jp.zec.stardust.rest:443',
          storedPresetId: 'jp-zec-stardust',
        );
        expect(testnet.networkName, 'test');
        expect(testnet.presetId, 'default-testnet');
        expect(testnet.lightwalletdUrl, 'https://testnet.fastz.cash:443');

        final presetIdWinsOverUrl = resolveStoredRpcEndpointConfig(
          networkName: 'main',
          storedUrl: 'https://example.com:443',
          storedPresetId: 'eu2-zec-stardust',
        );
        expect(presetIdWinsOverUrl.presetId, kDefaultRpcEndpointPresetId);
        expect(
          presetIdWinsOverUrl.lightwalletdUrl,
          'https://us.zec.stardust.rest:443',
        );
      },
    );

    test('keeps an unrecognized preset id with a live URL as custom', () {
      final config = resolveStoredRpcEndpointConfig(
        networkName: 'main',
        storedUrl: 'https://example.com:443',
        storedPresetId: 'not-a-built-in-preset',
      );

      expect(config.presetId, kCustomRpcEndpointPresetId);
      expect(config.lightwalletdUrl, 'https://example.com:443');
    });

    test(
      'resolves a removed host saved as a custom endpoint to the default',
      () {
        final config = resolveStoredRpcEndpointConfig(
          networkName: 'main',
          storedUrl: 'https://EU2.zec.stardust.rest:443',
          storedPresetId: kCustomRpcEndpointPresetId,
        );

        expect(config.lightwalletdUrl, 'https://us.zec.stardust.rest:443');
        expect(config.presetId, kDefaultRpcEndpointPresetId);
        expect(config.effectivePresetId, kDefaultRpcEndpointPresetId);
      },
    );

    test(
      'resolves a removed host stored without a preset id to the default',
      () {
        final config = resolveStoredRpcEndpointConfig(
          networkName: 'main',
          storedUrl: 'https://jp.zec.stardust.rest',
          storedPresetId: null,
        );

        expect(config.presetId, kDefaultRpcEndpointPresetId);
        expect(config.lightwalletdUrl, 'https://us.zec.stardust.rest:443');
      },
    );
  });

  group('RpcEndpointConfig', () {
    test('preserves custom intent even when the URL matches a preset', () {
      final defaultEndpoint = defaultRpcEndpointConfig('main');
      final config = RpcEndpointConfig(
        networkName: 'main',
        lightwalletdUrl: defaultEndpoint.lightwalletdUrl,
        presetId: kCustomRpcEndpointPresetId,
      );

      expect(config.effectivePresetId, kCustomRpcEndpointPresetId);
    });

    test('uses explicit preset ids as the effective preset', () {
      final config = const RpcEndpointConfig(
        networkName: 'main',
        lightwalletdUrl: 'https://zec.rocks:443',
        presetId: 'zec-rocks',
      );

      expect(config.effectivePresetId, 'zec-rocks');
    });
  });

  group('automatic selection intent', () {
    test('default ID enables automatic mainnet selection', () {
      final endpoint = defaultRpcEndpointConfig('main');
      expect(isAutomaticRpcEndpointConfig(endpoint), isTrue);
      expect(explicitRpcEndpointPresetFor(endpoint)?.label, 'Automatic');
      for (final network in ['test', 'regtest']) {
        expect(
          isAutomaticRpcEndpointConfig(defaultRpcEndpointConfig(network)),
          isFalse,
        );
      }
    });

    test('custom and manual US retain intent even at the default URL', () {
      final endpoint = defaultRpcEndpointConfig('main');
      for (final id in [
        kCustomRpcEndpointPresetId,
        kManualUsRpcEndpointPresetId,
      ]) {
        expect(
          isAutomaticRpcEndpointConfig(endpoint.copyWith(presetId: id)),
          isFalse,
        );
        expect(
          automaticRpcEndpointCandidatesFor(endpoint.copyWith(presetId: id)),
          isEmpty,
        );
      }
    });

    test('automatic pool contains distinct concrete reviewed servers', () {
      final candidates = automaticRpcEndpointCandidatesFor(
        defaultRpcEndpointConfig('main'),
      );
      expect(
        candidates.map((entry) => entry.presetId),
        contains(kManualUsRpcEndpointPresetId),
      );
      expect(candidates.any(isAutomaticRpcEndpointConfig), isFalse);
      expect(
        candidates
            .map((entry) => entry.normalizedLightwalletdUrl)
            .toSet()
            .length,
        candidates.length,
      );
      expect(
        candidates.every(
          (entry) =>
              explicitRpcEndpointPresetFor(entry)?.region !=
              RpcEndpointRegion.community,
        ),
        isTrue,
      );
      expect(
        candidates
            .map((entry) => explicitRpcEndpointPresetFor(entry)?.region)
            .toSet(),
        containsAll([
          RpcEndpointRegion.americas,
          RpcEndpointRegion.europe,
          RpcEndpointRegion.asiaPacific,
        ]),
      );
    });

    test('restores saved default intent without using its stored URL', () {
      final config = resolveStoredRpcEndpointConfig(
        networkName: 'main',
        storedUrl: 'https://obsolete.example:443',
        storedPresetId: kDefaultRpcEndpointPresetId,
      );
      expect(isAutomaticRpcEndpointConfig(config), isTrue);
    });
  });

  group('fallbackRpcEndpointCandidatesFor', () {
    test('Testnet only falls back to the verified FastZ US East preset', () {
      final candidates = fallbackRpcEndpointCandidatesFor(
        defaultRpcEndpointConfig('test'),
      );

      expect(candidates.map((candidate) => candidate.lightwalletdUrl), [
        'https://use.testnet.fastz.cash:443',
      ]);
      expect(candidates.single.presetId, 'fastz-use-testnet');
    });

    test(
      'Automatic fallbacks contain exactly its public pool including the compatibility host',
      () {
        final primary = defaultRpcEndpointConfig('main');
        final candidates = fallbackRpcEndpointCandidatesFor(primary);
        expect(
          candidates.map((c) => c.presetId),
          automaticRpcEndpointCandidatesFor(primary).map((c) => c.presetId),
        );
        expect(candidates, hasLength(13));
        expect(candidates.any(isAutomaticRpcEndpointConfig), isFalse);
        expect(
          candidates.map((c) => c.normalizedLightwalletdUrl).toSet(),
          hasLength(13),
        );
        expect(
          candidates.any(
            (c) =>
                findRpcEndpointPresetById('main', c.presetId!)!.region ==
                RpcEndpointRegion.community,
          ),
          isFalse,
        );
        expect(
          candidates.map((c) => c.presetId),
          contains(kManualUsRpcEndpointPresetId),
        );
      },
    );

    test(
      'orders Stardust Korea after Zec Rocks global, Americas, and Europe',
      () {
        final presetIds = fallbackRpcEndpointCandidatesFor(
          defaultRpcEndpointConfig(
            'main',
          ).copyWith(presetId: kManualUsRpcEndpointPresetId),
        ).map((candidate) => candidate.presetId).toList();

        expect(presetIds.sublist(0, 7), [
          'eu-zec-stardust',
          'zec-rocks',
          'na-zec-rocks',
          'sa-zec-rocks',
          'eu-zec-rocks',
          'kr-zec-stardust',
          'ap-zec-rocks',
        ]);
      },
    );

    test('does not fallback from a custom mainnet endpoint', () {
      final candidates = fallbackRpcEndpointCandidatesFor(
        const RpcEndpointConfig(
          networkName: 'main',
          lightwalletdUrl: 'https://custom.example:443',
          presetId: kCustomRpcEndpointPresetId,
        ),
      );

      expect(candidates, isEmpty);
      expect(
        fallbackRpcEndpointConfigFor(
          const RpcEndpointConfig(
            networkName: 'main',
            lightwalletdUrl: 'https://custom.example:443',
            presetId: kCustomRpcEndpointPresetId,
          ),
        ),
        isNull,
      );
    });

    test('does not fallback from a custom regtest endpoint', () {
      final candidates = fallbackRpcEndpointCandidatesFor(
        const RpcEndpointConfig(
          networkName: 'regtest',
          lightwalletdUrl: 'http://127.0.0.1:19067',
          presetId: kCustomRpcEndpointPresetId,
        ),
      );

      expect(candidates, isEmpty);
    });

    test('respects custom intent even when the URL matches a preset', () {
      final candidates = fallbackRpcEndpointCandidatesFor(
        RpcEndpointConfig(
          networkName: 'main',
          lightwalletdUrl: defaultRpcEndpointConfig('main').lightwalletdUrl,
          presetId: kCustomRpcEndpointPresetId,
        ),
      );

      expect(candidates, isEmpty);
    });

    test(
      'does not infer fallback intent from a preset URL without preset id',
      () {
        final candidates = fallbackRpcEndpointCandidatesFor(
          RpcEndpointConfig(
            networkName: 'main',
            lightwalletdUrl: defaultRpcEndpointConfig('main').lightwalletdUrl,
          ),
        );

        expect(candidates, isEmpty);
      },
    );

    test('removes the selected preset and starts from the order beginning', () {
      final candidates = fallbackRpcEndpointCandidatesFor(
        const RpcEndpointConfig(
          networkName: 'main',
          lightwalletdUrl: 'https://eu.zec.rocks:443',
          presetId: 'eu-zec-rocks',
        ),
      );

      expect(candidates.take(4).map((candidate) => candidate.presetId), [
        kManualUsRpcEndpointPresetId,
        'eu-zec-stardust',
        'zec-rocks',
        'na-zec-rocks',
      ]);
      expect(
        candidates.map((candidate) => candidate.lightwalletdUrl),
        isNot(contains('https://eu2.zec.stardust.rest:443')),
      );
      expect(
        candidates.map((candidate) => candidate.lightwalletdUrl),
        isNot(contains('https://jp.zec.stardust.rest:443')),
      );
      expect(
        candidates.map((candidate) => candidate.presetId),
        isNot(contains('eu-zec-rocks')),
      );
    });

    test('uses local regtest default for the unavailable regtest preset', () {
      final candidates = fallbackRpcEndpointCandidatesFor(
        const RpcEndpointConfig(
          networkName: 'regtest',
          lightwalletdUrl: 'http://127.0.0.1:19067',
          presetId: kRegtestUnavailableRpcEndpointPresetId,
        ),
      );

      expect(candidates.first.presetId, 'default-regtest');
      expect(candidates.first.lightwalletdUrl, 'http://127.0.0.1:9067');
    });

    test('uses local regtest default for the slow regtest preset', () {
      final candidates = fallbackRpcEndpointCandidatesFor(
        const RpcEndpointConfig(
          networkName: 'regtest',
          lightwalletdUrl: 'http://127.0.0.1:19068',
          presetId: kRegtestSlowRpcEndpointPresetId,
        ),
      );

      expect(candidates.first.presetId, 'default-regtest');
      expect(candidates.first.lightwalletdUrl, 'http://127.0.0.1:9067');
    });
  });

  group('rpcEndpointHostPort', () {
    test('keeps IPv6 brackets so custom endpoint fields can round-trip', () {
      expect(rpcEndpointHostPort('https://[::1]:9067'), '[::1]:9067');
    });
  });

  group('rpcEndpointInputText', () {
    test('preserves local http schemes for custom endpoint editing', () {
      expect(
        rpcEndpointInputText('http://127.0.0.1:9067'),
        'http://127.0.0.1:9067',
      );
    });

    test('keeps https endpoints compact for custom endpoint editing', () {
      expect(rpcEndpointInputText('https://zec.rocks:443'), 'zec.rocks:443');
    });
  });

  group('error text', () {
    test('English matches the text the exceptions carry', () {
      for (final issue in RpcEndpointIssue.values) {
        final error = RpcEndpointFormatException(issue);
        expect(rpcEndpointErrorText(testL10n, error), error.message);
      }
      final mismatch = RpcEndpointNetworkMismatch(
        endpointNetwork: 'test',
        walletNetwork: 'main',
      );
      expect(rpcEndpointErrorText(testL10n, mismatch), mismatch.message);
    });

    test('Korean screens get Korean text, not the English message', () {
      final ko = lookupAppLocalizations(const Locale('ko'));
      try {
        normalizeRpcEndpointUrl('http://zec.rocks:443', allowLocalHttp: false);
        fail('expected a refused endpoint');
      } on FormatException catch (error) {
        expect(error.message, 'Use an https:// endpoint.');
        expect(rpcEndpointErrorText(ko, error), ko.endpointErrorHttps);
        expect(rpcEndpointErrorText(ko, error), isNot(error.message));
      }
    });
  });
}
