import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:zcash_wallet/src/core/config/network_config.dart';
import 'package:zcash_wallet/src/providers/voting/voting_participation_provider.dart';
import 'package:zcash_wallet/src/rust/api/voting.dart' as voting_rust;
import 'package:zcash_wallet/src/services/voting/voting_config_loader.dart';
import 'package:zcash_wallet/src/services/voting/voting_http.dart';
import 'package:zcash_wallet/src/services/voting/voting_participation_client.dart';
import 'package:zcash_wallet/src/providers/voting/voting_home_cache_provider.dart';

import 'voting_discovery_regtest.dart';

/// The loopback gateway of `scripts/e2e/flutter-macos-regtest-proxy-delegation.sh`.
const proxyRegtestGatewayUrl = String.fromEnvironment(
  'ZCASH_E2E_VOTING_GATEWAY_URL',
);

/// Prepares a regtest process for the proxy delegation stack by pinning the
/// vote chain's anchor for the participation reader. Call it after the Rust
/// runtime is up and before the app is built.
///
/// The configs, the signed test wallet list and the proof hosts are the
/// gateway's logical hosts, which the regtest endpoint mapper routes to it.
/// The list's URL and signing key reach the app as the
/// `VIZOR_PROXY_WALLET_LIST_URL` and `VIZOR_PROXY_WALLET_LIST_KEY` defines.
Future<void> prepareProxyDelegationRegtest() async {
  if (kZcashDefaultNetworkName != ZcashNetwork.regtest.name) {
    throw StateError('The proxy delegation stack is regtest only.');
  }
  await voting_rust.configureRegtestVotingParticipation(
    chainId: const String.fromEnvironment('ZCASH_E2E_VOTE_CHAIN_ID'),
    validatorHash: const String.fromEnvironment(
      'ZCASH_E2E_VOTE_VALIDATOR_HASH',
    ),
  );
}

/// Provider overrides that route the regtest source's discovery and
/// participation reads to the gateway, as the voting regtest tests do.
List<Override> proxyDelegationRegtestOverrides() => [
  ...votingDiscoveryRegtestOverrides(),
  votingParticipationSourceSupportedProvider.overrideWithValue(
    (network, source) =>
        network == 'regtest' && source == kE2eStaticVotingConfigSource,
  ),
  votingParticipationClientProvider.overrideWith((ref) {
    final http = DartIoVotingHttpClient();
    ref.onDispose(() => http.close(force: true));
    return VotingParticipationClient(
      http,
      const VotingParticipationBridge(),
      cache: ref.read(votingFileCacheProvider),
      regtestEndpoint: Uri.parse(proxyRegtestGatewayUrl),
    );
  }),
];
