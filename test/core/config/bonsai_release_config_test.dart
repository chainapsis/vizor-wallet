import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/config/app_version_config.dart';
import 'package:zcash_wallet/src/core/config/bonsai_regtest.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';

void main() {
  test('Bonsai preview resolves a release-capable Regtest endpoint', () {
    if (kVizorReleaseFlavor != 'bonsai') {
      expect(ZcashNetwork.regtest.lightwalletdUrl, 'http://127.0.0.1:9067');
      expect(validateBonsaiReleaseConfiguration, returnsNormally);
      return;
    }
    if (kBonsaiReleaseEndpoint.isEmpty) {
      expect(validateBonsaiReleaseConfiguration, throwsStateError);
      return;
    }
    expect(kZcashDefaultNetworkName, 'regtest');
    expect(validateBonsaiReleaseConfiguration, returnsNormally);
    expect(bonsaiRegtestConfigured, isTrue);
    expect(kVizorUpdateCheckEnabled, isFalse);
    expect(
      fallbackRpcEndpointCandidatesFor(defaultRpcEndpointConfig('regtest')),
      isEmpty,
    );
    expect(rpcEndpointPresetsForNetwork('regtest'), hasLength(1));
    expect(
      normalizeRpcEndpointUrl(kBonsaiReleaseEndpoint, allowLocalHttp: false),
      'https://bonsai-regtest.vizor.cash:443',
    );
    expect(
      () => normalizeRpcEndpointUrl(
        'http://68.183.126.12:9067',
        allowLocalHttp: false,
      ),
      throwsFormatException,
    );
    expect(
      () => normalizeRpcEndpointUrl('http://68.183.126.13:9067'),
      throwsFormatException,
    );
    expect(
      () => normalizeRpcEndpointUrl('http://68.183.126.12:18232'),
      throwsFormatException,
    );
    expect(
      defaultRpcEndpointConfig('regtest').normalizedLightwalletdUrl,
      'https://bonsai-regtest.vizor.cash:443',
    );
    final migrated = resolveStoredRpcEndpointConfig(
      networkName: 'regtest',
      storedUrl: 'http://68.183.126.12:9067',
      storedPresetId: kCustomRpcEndpointPresetId,
    );
    expect(
      migrated.normalizedLightwalletdUrl,
      'https://bonsai-regtest.vizor.cash:443',
    );
    final custom = resolveStoredRpcEndpointConfig(
      networkName: 'regtest',
      storedUrl: 'https://another-regtest.example:443',
      storedPresetId: kCustomRpcEndpointPresetId,
    );
    expect(
      custom.normalizedLightwalletdUrl,
      'https://another-regtest.example:443',
    );
    expect(ZcashNetwork.mainnet.lightwalletdUrl, startsWith('https://'));
    expect(ZcashNetwork.testnet.lightwalletdUrl, startsWith('https://'));
  });
}
