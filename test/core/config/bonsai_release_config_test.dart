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
      normalizeRpcEndpointUrl(kBonsaiReleaseEndpoint, allowLocalHttp: false),
      'http://68.183.126.12:9067',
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
      'http://68.183.126.12:9067',
    );
    expect(ZcashNetwork.mainnet.lightwalletdUrl, startsWith('https://'));
    expect(ZcashNetwork.testnet.lightwalletdUrl, startsWith('https://'));
  });
}
