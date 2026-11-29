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
import 'package:zcash_wallet/src/services/voting/voting_http.dart';

import 'support/proxy_registry_fakes.dart';
import 'support/proxy_rust_fake.dart';

/// A round id in canonical form.
const _roundId =
    '0101010101010101010101010101010101010101010101010101010101010101';

/// The device time.
final _now = DateTime.fromMillisecondsSinceEpoch(1790259200 * 1000);

/// The two wallet list mirrors the build names.
const _listA = 'https://lists-a.example/prod/wallets/vizor/list.json';
const _listB = 'https://lists-b.example/prod/wallets/vizor/list.json';

/// Registry mirrors answering from a URL map, recording each request.
class _Mirrors implements VotingHttpClient {
  /// The answer per URL: bytes, a status code, or an error to throw.
  final answers = <String, Object>{};

  /// Every request, in order.
  final requests = <String>[];

  @override
  Future<VotingHttpResponse> get(
    Uri uri, {
    Map<String, String>? headers,
    Duration? timeout,
    Future<void>? cancelSignal,
    int? maxBodyBytes,
  }) async {
    requests.add(uri.toString());
    final answer = answers[uri.toString()];
    if (answer is Uint8List) {
      return VotingHttpResponse(statusCode: 200, bodyBytes: answer);
    }
    if (answer is int) {
      return VotingHttpResponse(statusCode: answer, bodyBytes: Uint8List(0));
    }
    throw answer ?? const SocketException('no route to mirror');
  }

  @override
  Future<VotingHttpResponse> postJson(
    Uri uri,
    Map<String, dynamic> body, {
    Map<String, String>? headers,
    Duration? timeout,
    int? maxBodyBytes,
  }) => throw UnsupportedError('Registry mirrors are only read');
}

void main() {
  useProxyRustFake();
  late Directory root;
  late VotingFileCache cache;
  late FakeProxyRegistryRust bridge;
  late VotingShareTrackingRegistry drain;
  late _Mirrors mirrors;
  late FakeRegistryEvidence evidence;
  late VotingChainAnswer registryAnswer;
  late List<String> chainPaths;
  late DateTime now;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('proxy-registry-client-');
    cache = VotingFileCache(directory: () async => root);
    bridge = proxyRust.registry = FakeProxyRegistryRust()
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
    mirrors = _Mirrors()
      ..answers.addAll({
        _listA: fakeWalletList(2, rows: [17, 18], signed: false),
        _listB: fakeWalletList(1, rows: [17, 18]),
      });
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

  /// The client under test on [network].
  ProxyRegistryClient client({
    String network = 'main',
    List<String> walletListUrls = const [_listA, _listB],
    ({String keyId, String publicKey})? regtestKey,
  }) => ProxyRegistryClient(
    network: network,
    cache: cache,
    http: mirrors,
    participation: evidence,
    chainGet: (path) async {
      chainPaths.add(path);
      return registryAnswer;
    },
    beginWork: drain.beginBackgroundWork,
    walletListUrls: walletListUrls,
    regtestWalletListKey: regtestKey,
    clock: () => now,
  );

  group('browse', () {
    test('downloads the whole registry in one answer, keeps the newest '
        'signed list, and shows its rows in list order', () async {
      final browse = await client().browse();

      expect(chainPaths, ['$kProxyChainPath/delegates?limit=$kProxyListLimit']);
      expect(browse.listed.map((entry) => entry.index), [17, 18]);
      expect(browse.listUnavailable, isFalse);
      expect(mirrors.requests, [
        _listA,
        _listB,
      ], reason: 'an unsigned list is passed over like a down mirror');
      expect(
        base64Decode((await stored('wallet-list.json'))!),
        mirrors.answers[_listB],
      );
      expect(jsonDecode((await stored('registry-cache.json'))!)['entries'], [
        17,
        18,
        19,
        21,
      ]);
    });

    test('a later browse within the max ages fetches nothing, and a lower '
        'version never replaces the stored list', () async {
      final registry = client();
      await registry.browse();
      mirrors.requests.clear();
      chainPaths.clear();
      await registry.browse();
      expect(mirrors.requests, isEmpty);
      expect(chainPaths, isEmpty);

      now = now.add(const Duration(hours: 2));
      mirrors.answers[_listA] = fakeWalletList(3, rows: [18]);
      final newer = await registry.browse();
      expect(newer.listed.map((entry) => entry.index), [18]);
      expect(chainPaths, isNotEmpty, reason: 'the cache was stale too');

      now = now.add(const Duration(hours: 2));
      mirrors.answers[_listA] = fakeWalletList(2, rows: [17]);
      mirrors.answers[_listB] = fakeWalletList(2, rows: [17]);
      final kept = await registry.browse();
      expect(kept.listed.map((entry) => entry.index), [18]);
    });

    test('an unchanged or older first mirror passes over to a newer '
        'second one', () async {
      final registry = client();
      mirrors.answers[_listA] = fakeWalletList(3, rows: [17]);
      await registry.browse();
      // The stored list is version 3, then 4.
      for (final (stale, first, second) in [
        ('unchanged', 3, 4),
        ('older', 2, 5),
      ]) {
        now = now.add(const Duration(hours: 2));
        mirrors.answers[_listA] = fakeWalletList(first, rows: [17]);
        mirrors.answers[_listB] = fakeWalletList(second, rows: [18]);
        mirrors.requests.clear();
        final browse = await registry.browse();
        expect(mirrors.requests, [_listA, _listB], reason: stale);
        expect(browse.listed.map((entry) => entry.index), [18], reason: stale);
      }
    });

    test('a failed download keeps the stored cache, and without one browse '
        'fails', () async {
      final registry = client();
      await registry.browse();
      now = now.add(const Duration(hours: 2));
      registryAnswer = VotingChainAnswer(503, Uint8List(0));
      final browse = await registry.browse();
      expect(browse.listed.map((entry) => entry.index), [17, 18]);

      await cache.removeFolder(kProxyRegistryCacheFolder);
      await expectLater(
        client().browse(),
        throwsA(isA<ProxyDelegationError>()),
      );
    });

    test('a regtest client hands the harness key to Rust once', () async {
      final registry = client(
        network: 'regtest',
        regtestKey: (keyId: 'vizor-regtest', publicKey: 'AAAA'),
      );
      for (var i = 0; i < 2; i++) {
        await registry.browse();
        now = now.add(const Duration(hours: 2));
      }
      expect(bridge.regtestKeys, ['vizor-regtest:AAAA']);
      await client(
        regtestKey: (keyId: 'k', publicKey: 'p'),
      ).browse();
      expect(bridge.regtestKeys, hasLength(1), reason: 'mainnet ignores it');
    });
  });

  test('a wallet list mirror must be HTTPS, without credentials', () async {
    final public = Uri.parse(_listA);
    await client(
      walletListUrls: [
        public.replace(scheme: 'http').toString(),
        public.replace(userInfo: 'user:secret').toString(),
        'not a url',
      ],
    ).browse();
    expect(mirrors.requests, isEmpty);
  });

  group('paste or scan', () {
    test('finds the address in a pasted post in the cache without a '
        'proof', () async {
      final found = await client().lookup('Delegate to me: sv1fake19 thanks');
      expect(found.kind, DelegateLookupKind.found);
      expect((found.listing!.index, found.listing!.handle), (19, 'carol'));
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

    test('proves every chosen entry in one evidence answer and returns the '
        'proven delegates', () async {
      final confirmed = await client().check(_roundId, [
        alice,
        carol,
      ]);

      expect(evidence.read.single, ['key17', 'key19']);
      expect(
        [for (final delegate in confirmed) delegate.check],
        [DelegateCheck.ok, DelegateCheck.ok],
      );
      expect(confirmed.first.listing?.reviewed, isTrue);
      final check = bridge.checked.single;
      expect(jsonDecode(check.evidence)['queries'], ['key17', 'key19']);
      expect(
        [
          for (final choice in check.request.choices)
            (choice.delegateIndex, choice.handle, choice.address),
        ],
        [(17, 'alice', 'sv1fake17'), (19, 'carol', 'sv1fake19')],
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
    await expectLater(
      client().browse(),
      throwsA(isA<ProxyDelegationError>()),
    );
    await draining;
    expect(mirrors.requests, isEmpty);
    expect(chainPaths, isEmpty);
    expect(await stored('registry-cache.json'), isNull);
    drain.resume(accountUuid: 'account-1');
  });
}
