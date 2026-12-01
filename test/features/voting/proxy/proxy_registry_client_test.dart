import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/features/voting/proxy/proxy_delegation_models.dart';
import 'package:zcash_wallet/src/features/voting/proxy/proxy_registry_client.dart';
import 'package:zcash_wallet/src/providers/voting/voting_share_tracking_registry_provider.dart';
import 'package:zcash_wallet/src/rust/third_party/zcash_voting/wire.dart'
    as rust_wire;
import 'package:zcash_wallet/src/services/voting/voting_api_client.dart';
import 'package:zcash_wallet/src/services/voting/voting_file_cache.dart';

import 'support/proxy_registry_fakes.dart';
import 'support/proxy_rust_fake.dart';

/// A round id in canonical form.
const _roundId =
    '0101010101010101010101010101010101010101010101010101010101010101';

/// The device time.
final _now = DateTime.fromMillisecondsSinceEpoch(1790259200 * 1000);

void main() {
  useProxyRustFake();
  late Directory root;
  late VotingFileCache cache;
  late ProxyRustFake bridge;
  late VotingShareTrackingRegistry drain;
  late FakeRegistryEvidence evidence;
  late VotingChainAnswer registryAnswer;
  late List<String> chainPaths;
  late DateTime now;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('proxy-registry-client-');
    cache = VotingFileCache(directory: () async => root);
    bridge = proxyRust
      ..listings.addAll({
        17: FakeListing(17, 'alice', name: 'Alice'),
        18: FakeListing(18, 'bob'),
        19: FakeListing(19, 'carol'),
        21: FakeListing(
          21,
          'dave',
          status: rust_wire.DelegateEntryStatus.retired,
        ),
      });
    drain = VotingShareTrackingRegistry();
    evidence = FakeRegistryEvidence();
    registryAnswer = VotingChainAnswer(
      200,
      fakeRegistryAnswer([17, 18, 19, 21]),
    );
    chainPaths = [];
    now = _now;
  });
  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  /// What the client stored as [name] on mainnet.
  Future<String?> stored(String name) =>
      cache.read('$kProxyRegistryCacheFolder/main/$name');

  /// The client under test on mainnet, featuring delegates 17 and 18.
  ProxyRegistryClient client() => ProxyRegistryClient(
    network: 'main',
    featured: [bridge.listings[17]!.row, bridge.listings[18]!.row],
    cache: cache,
    participation: evidence,
    chainGet: (path, query) async {
      chainPaths.add(
        Uri(pathSegments: path, queryParameters: query).toString(),
      );
      return registryAnswer;
    },
    beginWork: drain.beginBackgroundWork,
    clock: () => now,
  );

  group('browse', () {
    test('downloads the whole registry in one answer and shows the '
        'featured rows', () async {
      final browse = await client().browse();

      expect(chainPaths, ['delegates?limit=$kProxyListLimit']);
      expect(browse.map((entry) => (entry.index, entry.reviewed)), [
        (17, true),
        (18, true),
      ]);
      expect(jsonDecode((await stored('registry-cache.json'))!)['entries'], [
        17,
        18,
        19,
        21,
      ]);
    });

    test('a later browse within the max age downloads nothing', () async {
      final registry = client();
      await registry.browse();
      chainPaths.clear();
      await registry.browse();
      expect(chainPaths, isEmpty);

      now = now.add(const Duration(hours: 2));
      await registry.browse();
      expect(chainPaths, isNotEmpty);
    });

    test('a failed download keeps the stored cache, and without one browse '
        'fails', () async {
      final registry = client();
      await registry.browse();
      now = now.add(const Duration(hours: 2));
      registryAnswer = VotingChainAnswer(503, Uint8List(0));
      final browse = await registry.browse();
      expect(browse.map((entry) => entry.index), [17, 18]);

      await cache.removeFolder(kProxyRegistryCacheFolder);
      await expectLater(
        client().browse(),
        throwsA(isA<ProxyDelegationError>()),
      );
    });
  });

  group('paste or scan', () {
    test('finds the address in a pasted post in the cache without a '
        'proof', () async {
      final found = await client().find('Delegate to me: sv1fake19 thanks');
      expect(found!.map((entry) => (entry.index, entry.handle)), [
        (19, 'carol'),
      ]);
      expect(evidence.read, isEmpty);
    });
  });

  group('confirm', () {
    const alice = ProxyDelegateChoice(
      delegateIndex: 17,
      percentBps: 5000,
      handle: 'alice',
      address: 'sv1fake17',
    );
    const carol = ProxyDelegateChoice(
      delegateIndex: 19,
      percentBps: 2500,
      handle: 'carol',
      address: 'sv1fake19',
    );

    test('proves every chosen entry once in one evidence answer and returns '
        'the proven delegates', () async {
      final confirmed = await client().check(_roundId, [alice, carol, alice]);

      expect(evidence.read.single, ['1a0100000011', '1a0100000013']);
      expect(
        [for (final delegate in confirmed) delegate.check],
        [DelegateCheck.ok, DelegateCheck.ok, DelegateCheck.ok],
      );
      expect(confirmed.first.listing?.reviewed, isTrue);
      final check = bridge.checked.single;
      expect(jsonDecode(check.evidence)['queries'], [
        '1a0100000011',
        '1a0100000013',
      ]);
      expect(
        [
          for (final choice in check.request.choices)
            (choice.delegateIndex, choice.handle, choice.address),
        ],
        [
          (17, 'alice', 'sv1fake17'),
          (19, 'carol', 'sv1fake19'),
          (17, 'alice', 'sv1fake17'),
        ],
      );
    });

    test('a proof that does not verify means it cannot verify', () async {
      evidence.rejects = true;
      await expectLater(
        client().check(_roundId, [alice, carol]),
        throwsA(
          isA<ProxyDelegationError>().having(
            (error) => error.kind,
            'kind',
            ProxyDelegationErrorKind.cannotVerify,
          ),
        ),
      );
      expect(bridge.checked, isEmpty);
    });
  });

  test('nothing is fetched or written while deletion holds the voting '
      'data', () async {
    final draining = drain.quiesceAndDrain(accountUuid: 'account-1');
    await expectLater(client().browse(), throwsA(isA<ProxyDelegationError>()));
    await draining;
    expect(chainPaths, isEmpty);
    expect(await stored('registry-cache.json'), isNull);
    drain.resume(accountUuid: 'account-1');
  });
}
