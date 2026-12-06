import 'dart:io';
import 'package:zcash_wallet/src/services/voting/voting_file_cache.dart';
import 'package:zcash_wallet/src/rust/third_party/zcash_voting/wire.dart'
    as wire;
import 'dart:convert';
import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/rust/api/voting.dart' as rust;
import 'package:zcash_wallet/src/services/voting/voting_participation_client.dart';
import 'fake_voting_http.dart';

class _Params implements wire.VotingRoundParams {
  @override
  String get voteRoundId => 'a' * 64;
  @override
  BigInt get snapshotHeight => BigInt.from(123);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Context implements rust.ApiVotingRoundContext {
  _Context(this.network);
  @override
  final String network;
  @override
  String get accountUuid => 'account';
  @override
  wire.VotingRoundParams get roundParams => _Params();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Bridge extends VotingParticipationBridge {
  List<String> keys = ['01', '02'];
  List<String> confirmed = [];
  Completer<void>? prepareGate;
  bool used = true;
  int evaluations = 0;
  String? evidence;
  bool reject = false;
  @override
  Future<String> prepare(rust.ApiVotingRoundContext context) async {
    await prepareGate?.future;
    return jsonEncode({
      'keys': keys,
      'fingerprint': 'notes',
      'confirmed': confirmed,
    });
  }

  @override
  Future<String> evaluate(
    rust.ApiVotingRoundContext context,
    String fingerprint,
    String evidence,
    DateTime now,
  ) async {
    evaluations++;
    this.evidence = evidence;
    if (reject) throw StateError('invalid proof');
    final input = jsonDecode(evidence) as Map;
    final observations = <String, dynamic>{
      ...input['cached'] as Map<String, dynamic>,
      for (final key in input['queryKeys'] as List)
        key as String: {'used': used, 'height': 100},
    };
    return jsonEncode({
      'complete': keys.every(observations.containsKey),
      'observations': observations,
      'fingerprint': fingerprint,
      'usedCount': keys.length,
      'noteCount': keys.length,
      'remainingEligible': false,
      'localState': false,
    });
  }

}

void main() {
  final now = DateTime.utc(2026, 9, 10);
  FakeVotingHttpClient http() => FakeVotingHttpClient(
    responses: {
      '/commit': {
        'result': {
          'signed_header': {
            'header': {'height': '101'},
          },
        },
      },
      '/validators': {
        'result': {'validators': []},
      },
      '/abci_query': {
        'result': {'response': {}},
      },
    },
  );
  test(
    'local reconciliation promotes only SDK-confirmed notes without RPC',
    () async {
      final directory = await Directory.systemTemp.createTemp('voting-local-');
      addTearDown(() => directory.delete(recursive: true));
      final cache = VotingFileCache(directory: () async => directory);
      final keys = ['0100${'a' * 128}', '0100${'b' * 128}'];
      final bridge = _Bridge()
        ..keys = keys
        ..confirmed = [keys.first];
      final transport = http();
      final client = VotingParticipationClient(transport, bridge, cache: cache);
      final context = _Context('main');
      await cache.writeNotes(context.accountUuid, client.scopeFor(context), {
        for (final key in keys) key: {'used': false, 'height': 10},
      });
      await client.refreshLocal(context);
      final notes = await cache.readNotes(
        context.accountUuid,
        client.scopeFor(context),
      );
      expect(notes[keys.first]['used'], true);
      expect(notes[keys.last]['used'], false);
      expect(transport.requests, isEmpty);
      bridge.confirmed = [];
      await client.refreshLocal(context);
      expect(
        (await cache.readNotes(
          context.accountUuid,
          client.scopeFor(context),
        ))[keys.first]['used'],
        true,
      );
    },
  );

  test(
    'local reconciliation stops after a stale asynchronous prepare',
    () async {
      final directory = await Directory.systemTemp.createTemp('voting-local-');
      addTearDown(() => directory.delete(recursive: true));
      final cache = VotingFileCache(directory: () async => directory);
      final bridge = _Bridge()
        ..confirmed = ['0100${'a' * 128}']
        ..prepareGate = Completer<void>();
      final client = VotingParticipationClient(http(), bridge, cache: cache);
      var current = true;
      final work = client.refreshLocal(
        _Context('main'),
        isCurrent: () => current,
      );
      final expectation = expectLater(work, throwsStateError);
      current = false;
      bridge.prepareGate!.complete();
      await expectation;
      expect(await directory.list(recursive: true).toList(), isEmpty);
    },
  );

  test(
    'restart reuses used and unused notes; only additions use RPC',
    () async {
      final directory = await Directory.systemTemp.createTemp('voting-client-');
      addTearDown(() => directory.delete(recursive: true));
      VotingFileCache cache() =>
          VotingFileCache(directory: () async => directory);
      final bridge = _Bridge()
        ..keys = ['0100${'a' * 128}']
        ..used = false;
      final first = http();
      await VotingParticipationClient(
        first,
        bridge,
        cache: cache(),
      ).check(_Context('main'), () => now, () => true);
      expect(first.requests, hasLength(3));
      final reopened = http();
      final client = VotingParticipationClient(
        reopened,
        bridge,
        cache: cache(),
      );
      await client.check(_Context('main'), () => now, () => true);
      expect(reopened.requests, isEmpty);
      bridge.keys = [...bridge.keys, '0100${'b' * 128}'];
      bridge.used = true;
      await client.check(_Context('main'), () => now, () => true);
      expect(reopened.requests, hasLength(3));
      expect(
        reopened.requests.last.uri.queryParameters['data'],
        '0x${bridge.keys.last}',
      );
      bridge.confirmed = [bridge.keys.first];
      await client.refreshLocal(_Context('main'));
      final records = await cache().readNotes(
        'account',
        client.scopeFor(_Context('main')),
      );
      expect(records.values.every((v) => v['used'] == true), true);
      reopened.requests.clear();
      await VotingParticipationClient(
        reopened,
        bridge,
        cache: cache(),
      ).check(_Context('main'), () => now, () => true);
      expect(reopened.requests, isEmpty);
    },
  );

  test('a fresh check reads cached unspent notes again and reuses cached '
      'spends', () async {
    final directory = await Directory.systemTemp.createTemp('voting-client-');
    addTearDown(() => directory.delete(recursive: true));
    final cache = VotingFileCache(directory: () async => directory);
    final unspent = '0100${'a' * 128}';
    final spent = '0100${'b' * 128}';
    final bridge = _Bridge()..keys = [unspent, spent];
    final context = _Context('main');
    final transport = http();
    final client = VotingParticipationClient(transport, bridge, cache: cache);
    await cache.writeNotes(context.accountUuid, client.scopeFor(context), {
      unspent: {'used': false, 'height': 10},
      spent: {'used': true, 'height': 10},
    });

    await client.check(context, () => now, () => true);
    expect(transport.requests, isEmpty, reason: 'a check reuses the cache');

    // The same seed voted on another device since the note was cached.
    await client.check(context, () => now, () => true, requeryUnspent: true);
    expect(
      [
        for (final request in transport.requests)
          if (request.uri.path == '/abci_query')
            request.uri.queryParameters['data'],
      ],
      ['0x$unspent'],
    );
    final input = jsonDecode(bridge.evidence!) as Map;
    expect((input['cached'] as Map).keys, [spent]);
    expect(
      (await cache.readNotes(
        context.accountUuid,
        client.scopeFor(context),
      ))[unspent]['used'],
      true,
    );
  });

  test(
    'partial transport failure persists successes and retries only unknown notes',
    () async {
      final transport = http();
      final bridge = _Bridge();
      final failing =
          Uri.parse(
            'https://vote-rpc-primary.valargroup.org/abci_query',
          ).replace(
            queryParameters: {
              'path': '"/store/vote/key"',
              'data': '0x02',
              'height': '100',
              'prove': 'true',
            },
          );
      transport.responses[failing.toString()] = jsonResponse(
        {},
        statusCode: 400,
      );
      final client = VotingParticipationClient(transport, bridge);
      expect(
        (await client.check(_Context('main'), () => now, () => true)).complete,
        false,
      );
      transport.responses.remove(failing.toString());
      transport.requests.clear();
      expect(
        (await client.check(_Context('main'), () => now, () => true)).complete,
        true,
      );
      expect(transport.requests, hasLength(3));
      expect(transport.requests.last.uri.queryParameters['data'], '0x02');
    },
  );

  test(
    'both networks pin proofs to height before signed header and require Rust verification',
    () async {
      for (final net in ['main', 'test']) {
        final transport = http();
        final bridge = _Bridge();
        final result = await VotingParticipationClient(
          transport,
          bridge,
        ).check(_Context(net), () => now, () => true);
        expect(result.unavailable, true);
        expect(transport.requests, hasLength(4));
        expect(
          transport.requests.first.uri.host,
          net == 'main'
              ? 'vote-rpc-primary.valargroup.org'
              : 'stage.vote-rpc-primary.valargroup.org',
        );
        for (final request in transport.requests.skip(2)) {
          expect(request.method, 'GET');
          expect(request.uri.queryParameters['prove'], 'true');
          expect(request.uri.queryParameters['height'], '100');
          expect(request.timeout, const Duration(seconds: 10));
        }
        expect(bridge.evaluations, 1);
        expect((jsonDecode(bridge.evidence!)['queries'] as List), hasLength(2));
      }
    },
  );
  test('registry evidence reads the participation host for each key in '
      'order', () async {
    final transport = http();
    final client = VotingParticipationClient(transport, _Bridge());
    final evidence = jsonDecode(
      await client.registryEvidence('main', [
        '1a0100000011',
        '1a0100000004',
      ], clock: () => now),
    );
    expect(transport.requests.map((request) => request.uri.host).toSet(), {
      'vote-rpc-primary.valargroup.org',
    });
    expect(
      [
        for (final request in transport.requests.skip(2))
          request.uri.queryParameters['data'],
      ],
      ['0x1a0100000011', '0x1a0100000004'],
    );
    expect(evidence['queries'], hasLength(2));
  });
  test('invalid proof never yields an unavailable result', () async {
    final bridge = _Bridge()..reject = true;
    await expectLater(
      VotingParticipationClient(
        http(),
        bridge,
      ).check(_Context('main'), () => now, () => true),
      throwsStateError,
    );
  });
  test('cancelled work never reaches transport or evaluation', () async {
    final transport = http();
    final bridge = _Bridge();
    await expectLater(
      VotingParticipationClient(
        transport,
        bridge,
      ).check(_Context('test'), () => now, () => false),
      throwsStateError,
    );
    expect(transport.requests, isEmpty);
    expect(bridge.evaluations, 0);
  });
  test(
    'regtest needs loopback transport and cannot redirect public networks',
    () async {
      final local = http();
      await VotingParticipationClient(
        local,
        _Bridge(),
        regtestEndpoint: Uri.parse('http://127.0.0.1:18080'),
      ).check(_Context('regtest'), () => now, () => true);
      expect(local.requests.every((r) => r.uri.host == '127.0.0.1'), isTrue);
      final public = http();
      await VotingParticipationClient(
        public,
        _Bridge(),
        regtestEndpoint: Uri.parse('http://127.0.0.1:18080'),
      ).check(_Context('main'), () => now, () => true);
      expect(
        public.requests.every(
          (r) => r.uri.host == 'vote-rpc-primary.valargroup.org',
        ),
        isTrue,
      );
      await expectLater(
        VotingParticipationClient(
          http(),
          _Bridge(),
          regtestEndpoint: Uri.parse('http://example.com'),
        ).check(_Context('regtest'), () => now, () => true),
        throwsStateError,
      );
    },
  );
  test(
    'empty candidates skip transport but still require Rust evaluation',
    () async {
      final transport = http();
      final bridge = _Bridge()..keys = [];
      final result = await VotingParticipationClient(
        transport,
        bridge,
      ).check(_Context('main'), () => now, () => true);
      expect(transport.requests, isEmpty);
      expect(bridge.evaluations, 1);
      expect(jsonDecode(bridge.evidence!), {'queryKeys': [], 'cached': {}});
      expect(result.unavailable, isFalse);
      bridge.reject = true;
      await expectLater(
        VotingParticipationClient(
          transport,
          bridge,
        ).check(_Context('main'), () => now, () => true),
        throwsStateError,
      );
      expect(transport.requests, isEmpty);
    },
  );

  test('retries only the failed note request at the same height', () async {
    final transport = http();
    final failingUri = Uri.parse('https://vote-rpc-primary.valargroup.org')
        .replace(
          path: '/abci_query',
          queryParameters: {
            'path': '"/store/vote/key"',
            'data': '0x02',
            'height': '100',
            'prove': 'true',
          },
        );
    transport.responses[failingUri.toString()] = SequentialVotingHttpResponses([
      jsonResponse({}, statusCode: 503),
      {
        'result': {'response': {}},
      },
    ]);
    var waits = 0;
    final bridge = _Bridge();
    await VotingParticipationClient(
      transport,
      bridge,
      delay: (_) async {
        waits++;
      },
    ).check(_Context('main'), () => now, () => true);
    expect(waits, 1);
    expect(transport.requests.where((r) => r.uri.path == '/commit').length, 1);
    expect(
      transport.requests.where((r) => r.uri.path == '/validators').length,
      1,
    );
    expect(
      transport.requests
          .where((r) => r.uri.queryParameters['data'] == '0x01')
          .length,
      1,
    );
    expect(transport.requests.where((r) => r.uri == failingUri).length, 2);
    expect((jsonDecode(bridge.evidence!)['queries'] as List).length, 2);
  });

  test(
    'transient reads retry once; permanent and malformed responses do not',
    () async {
      for (final (response, transient) in <(Object, bool)>[
        (TimeoutException('timeout'), true),
        (jsonResponse({}, statusCode: 503), true),
        (jsonResponse({}, statusCode: 400), false),
        (textResponse('bad json'), false),
      ]) {
        final transport = http();
        transport.responses['/commit'] = response;
        var waits = 0;
        await expectLater(
          VotingParticipationClient(
            transport,
            _Bridge(),
            delay: (_) async {
              waits++;
            },
          ).check(_Context('main'), () => now, () => true),
          throwsA(isA<Object>()),
        );
        expect(transport.requests.length, transient ? 2 : 1);
        expect(waits, transient ? 1 : 0);
      }
    },
  );

  test(
    'cancellation or deadline during retry delay prevents another request',
    () async {
      for (final expire in [false, true]) {
        var current = true;
        var time = now;
        final transport = http();
        transport.responses['/commit'] = jsonResponse({}, statusCode: 503);
        await expectLater(
          VotingParticipationClient(
            transport,
            _Bridge(),
            delay: (_) async {
              if (expire) {
                time = time.add(const Duration(minutes: 4));
              } else {
                current = false;
              }
            },
          ).check(_Context('main'), () => time, () => current),
          throwsA(isA<Object>()),
        );
        expect(transport.requests.length, 1);
      }
    },
  );

  test('unsupported network never reaches transport', () async {
    final transport = http();
    await expectLater(
      VotingParticipationClient(
        transport,
        _Bridge(),
      ).check(_Context('regtest'), () => now, () => true),
      throwsStateError,
    );
    expect(transport.requests, isEmpty);
  });
}
