import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';

void main() {
  final primary = defaultRpcEndpointConfig('main');
  test('private or manual settings never add upgrade peers', () {
    const custom = RpcEndpointConfig(
      networkName: 'main',
      lightwalletdUrl: 'https://example.org:9067',
      presetId: kCustomRpcEndpointPresetId,
    );
    expect(upgradeVerificationPeers(custom, custom), isEmpty);
    expect(upgradeVerificationPeers(primary, custom), isEmpty);
    final manual = automaticRpcEndpointCandidatesFor(primary).first;
    expect(upgradeVerificationPeers(manual, manual), isEmpty);
  });

  test('automatic selection uses distinct operators', () {
    final selected = automaticRpcEndpointCandidatesFor(primary).first;
    final peers = upgradeVerificationPeers(primary, selected);
    expect(peers, hasLength(2));
    final operators = [selected.normalizedLightwalletdUrl, ...peers]
        .map(automaticRpcEndpointOperatorForUrl)
        .toSet();
    expect(operators, hasLength(3));
    expect(operators, isNot(contains(null)));
  });
}
