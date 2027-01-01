// Read-only smoke test with the launcher's Dart defines and the compiled wallet.
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/config/network_config.dart';
import 'package:zcash_wallet/src/providers/voting/voting_state.dart';
import 'package:zcash_wallet/src/rust/api/simple.dart' as simple;
import 'package:zcash_wallet/src/rust/api/voting.dart' as voting;
import 'package:zcash_wallet/src/rust/frb_generated.dart';
import 'package:zcash_wallet/src/services/voting/pir_snapshot_resolver.dart';
import 'package:zcash_wallet/src/services/voting/resolved_voting_config_extensions.dart';
import 'package:zcash_wallet/src/services/voting/voting_api_client.dart';
import 'package:zcash_wallet/src/services/voting/voting_config_loader.dart';
import 'package:zcash_wallet/src/services/voting/voting_endpoint_mapper.dart';
import 'package:zcash_wallet/src/services/voting/voting_http.dart';

void main() {
  final library = Platform.environment['VIZOR_WALLET_FFI'];
  test(
    'NU9 gateway authenticates a live round and serves its PIR snapshot',
    () async {
      final mapper = VotingEndpointMapper.forBuild();
      expect(mapper.isEnabled, isTrue);
      expect(
        secureStoreServiceForNetwork('test'),
        'com.keplr.vizor.nu9.receivers.secure_store',
      );
      await RustLib.init(externalLibrary: ExternalLibrary.open(library!));
      addTearDown(RustLib.dispose);
      final client = DartIoVotingHttpClient();
      addTearDown(() => client.close(force: true));
      final http = MappedVotingHttpClient(client, mapper);
      final config = (await VotingConfigLoader(httpClient: http).load()).config;
      final api = VotingApiClient(baseUrl: config.apiBaseUrl, httpClient: http);
      final rounds = await api.listRounds();
      final round = rounds.singleWhere(
        (r) => config.isRoundAuthenticated(r.roundId),
      );
      final pir = await PirSnapshotResolver(mapper: mapper).resolve(
        endpoints: config.pirEndpointUrls,
        expectedSnapshotHeight: int.parse(
          round.rawJson['snapshot_height'].toString(),
        ),
      );
      expect(pir.endpoint, config.pirEndpointUrls.single);

      final fixtures = Platform.environment['VIZOR_NU9_SIMULATOR_DIR'];
      if (fixtures == null) return;
      await simple.configureTestnetNu9ActivationHeight(height: 4795153);
      final details = VotingRoundDetails.fromStatus(
        await api.getRoundStatus(round.roundId),
      );
      final params = await voting.trustedVotingRoundParamsFromConfig(
        resolvedConfig: config,
        roundId: details.roundId,
        snapshotHeight: BigInt.from(details.snapshotHeight),
        ncRoot: details.ncRoot,
        nullifierImtRoot: details.nullifierImtRoot,
      );
      for (final device in ['keystone', 'ledger']) {
        final tmp = await Directory.systemTemp.createTemp('nu9-preview');
        addTearDown(() async {
          await tmp.delete(recursive: true);
        });
        final db = await File(
          '$fixtures/$device/wallet.db',
        ).copy('${tmp.path}/wallet.db');
        final account = await File('$fixtures/$device/account').readAsString();
        final preview = await voting.checkVotingEligibility(
          ctx: voting.ApiVotingRoundContext(
            dbPath: db.path,
            lightwalletdUrl: 'https://nu9-devnet.valargroup.dev:443',
            network: 'test',
            roundParams: params,
            roundName: details.title,
            sessionJson: details.sessionJson,
            accountUuid: account.trim(),
            pirLayout: config.pirLayout,
          ),
        );
        expect(preview.isEligible, isTrue, reason: device);
        expect(preview.distinctNoteCount, 2, reason: device);
        expect(
          preview.eligibleWeightZatoshi,
          BigInt.from(475000000),
          reason: device,
        );
      }
    },
    timeout: const Timeout(Duration(minutes: 3)),
    skip: !kNu9Voting || library == null,
  );
}
