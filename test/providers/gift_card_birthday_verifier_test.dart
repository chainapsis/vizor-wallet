import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/providers/automatic_rpc_endpoint_selection.dart';
import 'package:zcash_wallet/src/providers/gift_card_birthday_verifier.dart';

const stardust = 'https://us.zec.stardust.rest:443';
const stardustEu = 'https://eu.zec.stardust.rest:443';
const rocks = 'https://eu.zec.rocks:443';
const fastz = 'https://rpc.fastz.cash:443';
final activation = BigInt.from(3428143);

void main() {
  test('ignores 908431 and uses two independent normal tips', () async {
    final h = Harness();
    h.heights[stardust] = 908431;
    final proof = await h.verify();
    expect(proof.tip, BigInt.from(3620254));
    expect(proof.birthday(activation), BigInt.from(3620244));
  });

  test('same-operator regional responses cannot form a quorum', () async {
    final h = Harness()..urls = [stardust, stardustEu];
    await expectLater(h.verify(), throwsStateError);
    expect(h.requests, isEmpty);
  });

  test('a singleton and unavailable peers never become success', () async {
    final h = Harness();
    h.failures.addAll([rocks, fastz]);
    await expectLater(h.verify(), throwsStateError);
  });

  test(
    'disagreeing operators never fall back to the selected server',
    () async {
      final h = Harness();
      h.heights.addAll({rocks: 3500000, fastz: 3600000});
      await expectLater(h.verify(), throwsStateError);
    },
  );

  test('two good peers need not agree with the first server', () async {
    final h = Harness();
    h.heights[stardust] = 3500000;
    expect((await h.verify()).tip, BigInt.from(3620254));
  });

  test(
    'accepts normal two-block skew but rejects a three-block skew',
    () async {
      final h = Harness()..urls = [stardust, rocks];
      h.heights[rocks] = 3620256;
      expect((await h.verify()).tip, BigInt.from(3620254));
      h.heights[rocks] = 3620257;
      await expectLater(h.verify(), throwsStateError);
    },
  );

  test('lookback never precedes Ironwood activation', () async {
    final h = Harness();
    h.heights.updateAll((_, _) => activation.toInt() + 3);
    expect((await h.verify()).birthday(activation), activation);
  });

  test('wallet scan floor excludes a consistent but obsolete pair', () async {
    final h = Harness();
    await expectLater(
      h.verify(minimum: BigInt.from(3621000)),
      throwsStateError,
    );
  });

  test('fresh independent proof is reused without requests', () async {
    final h = Harness();
    final proof = await h.verify(
      observations: [h.sample(stardust), h.sample(rocks)],
    );
    expect(proof.tip, BigInt.from(3620254));
    expect(h.requests, isEmpty);
  });

  for (final offset in [-6, 1]) {
    test('old/future receipts ($offset seconds) cannot be reused', () async {
      final h = Harness();
      h.failures.addAll(h.urls);
      await expectLater(
        h.verify(
          observations: [
            h.sample(stardust, at: h.now.add(Duration(seconds: offset))),
            h.sample(rocks, at: h.now.add(Duration(seconds: offset))),
          ],
        ),
        throwsStateError,
      );
    });
  }

  test('cannot count duplicate or unexpected response URLs', () async {
    final h = Harness();
    h.respond = (_) async => [h.sample(stardust), h.sample(stardust)];
    await expectLater(h.verify(), throwsStateError);
  });

  test(
    'waits beyond 250ms and returns without waiting for a slow third',
    () async {
      final h = Harness();
      final slow = Completer<List<RpcEndpointCandidateSample>>();
      h.respond = (url) async {
        if (url == fastz) return slow.future;
        if (url == rocks) {
          await Future<void>.delayed(const Duration(milliseconds: 300));
        }
        return [h.sample(url)];
      };
      await h.verify();
      expect(slow.isCompleted, isFalse);
      expect(h.cancelled, containsAll(h.ids));
      slow.complete([]);
    },
  );

  test('bounds missing peer responses by the overall deadline', () async {
    final h = Harness();
    final gates = <Completer<List<RpcEndpointCandidateSample>>>[];
    h.respond = (url) {
      if (url == stardust) return Future.value([h.sample(url)]);
      final gate = Completer<List<RpcEndpointCandidateSample>>();
      gates.add(gate);
      return gate.future;
    };
    await expectLater(
      h.verify(budget: const Duration(milliseconds: 30)),
      throwsA(anything),
    );
    expect(h.cancelled, containsAll(h.ids));
    for (final gate in gates) {
      gate.complete([]);
    }
  });

  test(
    'Tor bounds concurrency to two and can reach a third operator',
    () async {
      final h = Harness();
      h.failures.add(stardust);
      await h.verify(tor: true);
      expect(h.maxActive, lessThanOrEqualTo(2));
      expect(h.requests, contains(fastz));
    },
  );

  test(
    'failed host gets a regional retry without double-counting the operator',
    () async {
      final h = Harness()..urls = [stardust, stardustEu, rocks];
      h.failures.add(stardust);
      await h.verify();
      expect(h.requests, contains(stardustEu));
    },
  );

  test('cancellation revokes outstanding probes', () async {
    final h = Harness();
    final gates = <Completer<List<RpcEndpointCandidateSample>>>[];
    h.respond = (_) {
      final gate = Completer<List<RpcEndpointCandidateSample>>();
      gates.add(gate);
      return gate.future;
    };
    final result = h.verify();
    final checked = expectLater(result, throwsStateError);
    h.stop.complete();
    await checked;
    expect(h.cancelled, containsAll(h.ids));
    for (final gate in gates) {
      gate.complete([]);
    }
  });

  test('isolated custom endpoint performs no public requests', () async {
    final h = Harness()..urls = ['https://private.example:443'];
    await expectLater(h.verify(), throwsStateError);
    expect(h.requests, isEmpty);
  });
}

class Harness {
  DateTime now = DateTime.utc(2026, 11, 30);
  List<String> urls = [stardust, rocks, fastz];
  final heights = {
    stardust: 3620254,
    stardustEu: 3620254,
    rocks: 3620255,
    fastz: 3620254,
  };
  final failures = <String>{};
  final requests = <String>[];
  final ids = <String>[];
  final cancelled = <String>[];
  final stop = Completer<void>();
  int active = 0;
  int maxActive = 0;
  Future<List<RpcEndpointCandidateSample>> Function(String)? respond;
  RpcEndpointCandidateSample sample(String url, {DateTime? at}) =>
      RpcEndpointCandidateSample(
        url: url,
        height: BigInt.from(heights[url]!),
        latency: Duration.zero,
        observedAt: at ?? now,
      );

  Future<GiftCardBirthdayProof> verify({
    List<RpcEndpointCandidateSample> observations = const [],
    BigInt? minimum,
    bool tor = false,
    Duration budget = const Duration(seconds: 1),
  }) => verifyGiftCardBirthday(
    candidates: [
      for (final url in urls)
        RpcEndpointConfig(networkName: 'main', lightwalletdUrl: url),
    ],
    observations: observations,
    minimumTip: minimum ?? activation,
    network: 'main',
    tor: tor,
    budget: budget,
    probeTimeout: budget,
    maxAge: const Duration(seconds: 5),
    now: () => now,
    probe:
        ({
          required urls,
          required network,
          required selectionId,
          required probeTimeout,
          required totalTimeout,
          required maxConcurrency,
        }) async {
          expect(network, 'main');
          expect(maxConcurrency, 1);
          requests.add(urls.single);
          ids.add(selectionId);
          active++;
          if (active > maxActive) maxActive = active;
          try {
            if (failures.contains(urls.single)) throw StateError('unavailable');
            return await (respond?.call(urls.single) ??
                Future.value([sample(urls.single)]));
          } finally {
            active--;
          }
        },
    cancelProbe: cancelled.add,
    cancelled: stop.future,
    requireCurrent: () {
      if (stop.isCompleted) throw StateError('cancelled');
    },
    selectionPrefix: 'test',
  );
}
