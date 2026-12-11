import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/config/app_version_config.dart';
import 'package:zcash_wallet/src/core/config/bonsai_regtest.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';

void main() {
  test(
    'Bonsai is enabled for Testnet and explicitly configured Regtest only',
    () {
      expect(bonsaiTestnetConfigured, kZcashDefaultNetworkName == 'test');
      expect(
        bonsaiConfigured,
        kZcashDefaultNetworkName == 'test' || bonsaiRegtestConfigured,
      );
      if (kZcashDefaultNetworkName == 'main') {
        expect(bonsaiConfigured, isFalse);
      }
      if (kZcashDefaultNetworkName == 'regtest' && kBonsaiNu71Height < 0) {
        expect(bonsaiConfigured, isFalse);
      }
    },
  );

  test('Bonsai preview resolves its configured network endpoint', () {
    if (kVizorReleaseFlavor != 'bonsai') {
      expect(ZcashNetwork.regtest.lightwalletdUrl, 'http://127.0.0.1:9067');
      expect(
        defaultRpcEndpointConfig('test').lightwalletdUrl,
        'https://testnet.fastz.cash:443',
      );
      expect(validateBonsaiReleaseConfiguration, returnsNormally);
      return;
    }
    if (kBonsaiReleaseEndpoint.isEmpty ||
        !bonsaiConfigured ||
        (bonsaiTestnetConfigured && kTestnetBonsaiActivationHeight <= 0) ||
        Uri.tryParse(kBonsaiReleaseEndpoint)?.scheme != 'https') {
      expect(validateBonsaiReleaseConfiguration, throwsStateError);
      return;
    }
    expect(validateBonsaiReleaseConfiguration, returnsNormally);
    expect(kVizorUpdateCheckEnabled, isFalse);
    final network = zcashNetworkFromName(kZcashDefaultNetworkName);
    expect(network.isBonsaiReleaseNetwork, isTrue);
    expect(network.lightwalletdUrl, kBonsaiReleaseEndpoint);
    expect(
      defaultRpcEndpointConfig(network.name).normalizedLightwalletdUrl,
      kBonsaiReleaseEndpoint,
    );
    final restoredDefault = resolveStoredRpcEndpointConfig(
      networkName: network.name,
      storedUrl: 'https://old-default.example:443',
      storedPresetId: defaultRpcEndpointConfig(network.name).presetId,
    );
    expect(restoredDefault.lightwalletdUrl, kBonsaiReleaseEndpoint);
    final custom = resolveStoredRpcEndpointConfig(
      networkName: network.name,
      storedUrl: 'https://custom.example:443',
      storedPresetId: kCustomRpcEndpointPresetId,
    );
    expect(custom.lightwalletdUrl, 'https://custom.example:443');
    expect(ZcashNetwork.mainnet.isBonsaiReleaseNetwork, isFalse);
    expect(
      ZcashNetwork.mainnet.lightwalletdUrl,
      'https://us.zec.stardust.rest:443',
    );

    if (network == ZcashNetwork.testnet) {
      expect(bonsaiTestnetConfigured, isTrue);
      expect(bonsaiRegtestConfigured, isFalse);
      expect(kTestnetBonsaiActivationHeight, greaterThan(0));
      expect(ZcashNetwork.regtest.isBonsaiReleaseNetwork, isFalse);
      expect(ZcashNetwork.regtest.lightwalletdUrl, 'http://127.0.0.1:9067');
      expect(kTestnetRpcEndpointPresets.first.label, 'Bonsai Testnet');
      expect(kTestnetRpcEndpointPresets, hasLength(1));
      expect(
        fallbackRpcEndpointCandidatesFor(defaultRpcEndpointConfig('test')),
        isEmpty,
      );
    } else {
      expect(bonsaiRegtestConfigured, isTrue);
      expect(rpcEndpointPresetsForNetwork('regtest'), hasLength(1));
      expect(
        fallbackRpcEndpointCandidatesFor(defaultRpcEndpointConfig('regtest')),
        isEmpty,
      );
      final migrated = resolveStoredRpcEndpointConfig(
        networkName: 'regtest',
        storedUrl: 'http://68.183.126.12:9067',
        storedPresetId: kCustomRpcEndpointPresetId,
      );
      expect(migrated.lightwalletdUrl, kBonsaiReleaseEndpoint);
    }
    expect(
      () => normalizeRpcEndpointUrl(
        'http://68.183.126.12:9067',
        allowLocalHttp: false,
      ),
      throwsFormatException,
    );
  });
}
